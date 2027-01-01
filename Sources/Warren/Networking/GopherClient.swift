import Foundation
import Network

enum GopherError: LocalizedError {
    case invalidAddress
    case connectionFailed(String)
    case timedOut
    case responseTooLarge

    var errorDescription: String? {
        switch self {
        case .invalidAddress: return "That doesn't look like a valid Gopher address."
        case .connectionFailed(let reason): return "Connection failed: \(reason)"
        case .timedOut: return "The server did not respond in time."
        case .responseTooLarge: return "The response was too large to load."
        }
    }
}

/// A one-shot RFC 1436 transaction: open a TCP connection, send the
/// selector (plus TAB-separated search query for type 7) terminated by
/// CRLF, then read until the server closes the connection.
enum GopherClient {
    /// Safety cap for pages and images, which are held in memory.
    static let maxResponseSize = 64 * 1024 * 1024
    static let idleTimeout: TimeInterval = 30

    static func fetch(_ address: GopherAddress) async throws -> Data {
        final class Buffer: @unchecked Sendable { var data = Data() }
        let buffer = Buffer()
        try await receive(address) { data in
            buffer.data.append(data)
            if buffer.data.count > maxResponseSize { throw GopherError.responseTooLarge }
        }
        return buffer.data
    }

    /// Saves a file of any size, writing it to disk as it arrives. It only
    /// appears at `destination`, replacing any file there, once it's all
    /// here; a download that fails or is cancelled leaves nothing behind.
    /// `progress` gets the bytes received so far, a few times a second.
    static func download(_ address: GopherAddress, to destination: URL,
                         progress: @escaping @Sendable (Int64) -> Void) async throws {
        try await place(at: destination) { partial in
            try Data().write(to: partial)
            let writer = DownloadWriter(handle: try FileHandle(forWritingTo: partial), progress: progress)
            do {
                try await receive(address) { try writer.write($0) }
                try writer.close()
            } catch {
                try? writer.close()
                throw error
            }
        }
    }

    /// Saves a file that's already been fetched, the same way.
    static func save(_ data: Data, to destination: URL) async throws {
        try await place(at: destination) { try data.write(to: $0) }
    }

    /// Has `write` make the file in a temporary folder, then moves it to
    /// `destination`. If that fails, nothing at the destination changes.
    private static func place(at destination: URL, write: (URL) async throws -> Void) async throws {
        let files = FileManager.default
        // On the destination's volume, so the finished file can be moved.
        let folder = try files.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                   appropriateFor: destination, create: true)
        defer { try? files.removeItem(at: folder) }
        let partial = folder.appendingPathComponent(destination.lastPathComponent)
        try await write(partial)
        try Task.checkCancellation()
        if files.fileExists(atPath: destination.path) {
            // The new file's own metadata: its quarantine mark, and not the
            // old file's permissions.
            _ = try files.replaceItemAt(destination, withItemAt: partial, options: .usingNewMetadataOnly)
        } else {
            try files.moveItem(at: partial, to: destination)
        }
    }

    /// Runs the transaction, handing over the response piece by piece on
    /// the connection's queue. An error thrown by `onData` ends it.
    private static func receive(_ address: GopherAddress,
                                onData: @escaping @Sendable (Data) throws -> Void) async throws {
        let session = Session(address: address, request: try request(for: address), onData: onData)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                session.start(continuation: continuation)
            }
        } onCancel: {
            session.cancel()
        }
    }

    /// The line to send for an address. Parsed addresses are already
    /// checked for line breaks; this covers ones built another way.
    static func request(for address: GopherAddress) throws -> Data {
        var line = address.selector
        guard !line.unicodeScalars.contains("\t") else { throw GopherError.invalidAddress }
        if let query = address.searchQuery, !query.isEmpty {
            line += "\t\(query)"
        }
        guard !GopherAddress.hasForbiddenCharacters(line) else { throw GopherError.invalidAddress }
        return Data((line + "\r\n").utf8)
    }
}

/// Writes a download to its file and reports how far it's got. Used from
/// one connection's queue, then closed once that's done with it.
private final class DownloadWriter: @unchecked Sendable {
    private static let progressInterval: TimeInterval = 0.25
    private let handle: FileHandle
    private let progress: @Sendable (Int64) -> Void
    private var received: Int64 = 0
    private var lastReport = Date.distantPast

    init(handle: FileHandle, progress: @escaping @Sendable (Int64) -> Void) {
        self.handle = handle
        self.progress = progress
    }

    func write(_ data: Data) throws {
        try handle.write(contentsOf: data)
        received += Int64(data.count)
        let now = Date()
        guard now.timeIntervalSince(lastReport) >= Self.progressInterval else { return }
        lastReport = now
        progress(received)
    }

    func close() throws { try handle.close() }
}

/// Owns one NWConnection for the duration of a fetch. All state is
/// confined to `queue`; the continuation is resumed exactly once.
private final class Session: @unchecked Sendable {
    private let address: GopherAddress
    private let request: Data
    private let queue = DispatchQueue(label: "warren.gopher.session")
    private var connection: NWConnection?
    private let onData: @Sendable (Data) throws -> Void
    private var continuation: CheckedContinuation<Void, Error>?
    /// Set by a cancel that came before `start` had a continuation to resume.
    private var isCancelled = false
    private var hasReceivedData = false
    private var idleTimer: DispatchSourceTimer?
    private var offlineTimer: DispatchSourceTimer?

    /// How long to wait for the network to come up (the Mac just woke,
    /// Wi-Fi or a VPN is still joining) before giving up.
    private static let offlineGrace: TimeInterval = 3

    init(address: GopherAddress, request: Data, onData: @escaping @Sendable (Data) throws -> Void) {
        self.address = address
        self.request = request
        self.onData = onData
    }

    func start(continuation: CheckedContinuation<Void, Error>) {
        queue.async {
            guard !self.isCancelled else {
                continuation.resume(throwing: CancellationError())
                return
            }
            self.continuation = continuation

            guard let port = NWEndpoint.Port(rawValue: self.address.port) else {
                self.finish(.failure(GopherError.invalidAddress))
                return
            }
            let tcp = NWProtocolTCP.Options()
            tcp.connectionTimeout = 15
            let params = NWParameters(tls: nil, tcp: tcp)
            let connection = NWConnection(
                host: NWEndpoint.Host(self.address.host), port: port, using: params)
            self.connection = connection

            connection.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    self.offlineTimer?.cancel()
                    self.offlineTimer = nil
                    self.sendRequest()
                case .waiting(let error):
                    // Refused, unreachable or an unknown host:
                    // Network.framework would keep retrying until the idle
                    // timeout, then report a misleading "did not respond".
                    // A browser should say what went wrong right away.
                    if self.connection?.currentPath?.status == .satisfied {
                        self.finish(.failure(GopherError.connectionFailed(self.describe(error))))
                    } else {
                        // No network at the moment. It may be about to
                        // come up, and the connection retries by itself
                        // when it does.
                        self.startOfflineTimer()
                    }
                case .failed(let error):
                    self.finish(.failure(GopherError.connectionFailed(self.describe(error))))
                case .cancelled:
                    self.finish(.failure(CancellationError()))
                default:
                    break
                }
            }
            self.resetIdleTimer()
            connection.start(queue: self.queue)
        }
    }

    /// Gives up, once, if the network hasn't come up within the grace period.
    private func startOfflineTimer() {
        guard offlineTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + Self.offlineGrace)
        timer.setEventHandler { [weak self] in
            self?.finish(.failure(GopherError.connectionFailed(
                "You don't seem to be connected to the internet.")))
        }
        timer.resume()
        offlineTimer = timer
    }

    /// Plain words for the common reasons a connection can't be made.
    private func describe(_ error: NWError) -> String {
        let host = address.host
        switch error {
        case .posix(let code):
            switch code {
            case .ECONNREFUSED:
                return "\(host) refused the connection on port \(address.port)."
            case .EHOSTUNREACH, .EHOSTDOWN:
                return "\(host) can't be reached."
            case .ENETUNREACH, .ENETDOWN:
                return "You don't seem to be connected to the internet."
            case .ETIMEDOUT:
                return "\(host) took too long to answer."
            default:
                break
            }
        case .dns:
            return "Couldn't find a server named \(host)."
        default:
            break
        }
        return error.localizedDescription
    }

    func cancel() {
        queue.async {
            self.isCancelled = true
            self.finish(.failure(CancellationError()))
        }
    }

    private func sendRequest() {
        connection?.send(content: request, completion: .contentProcessed { [weak self] error in
            if let error {
                self?.finish(.failure(GopherError.connectionFailed(error.localizedDescription)))
            } else {
                self?.receiveNext()
            }
        })
    }

    private func receiveNext() {
        resetIdleTimer()
        connection?.receive(minimumIncompleteLength: 1, maximumLength: 128 * 1024) {
            [weak self] data, _, isComplete, error in
            // Nothing may be handed over once the fetch has ended.
            guard let self, self.continuation != nil else { return }
            if let data, !data.isEmpty {
                self.hasReceivedData = true
                do {
                    try self.onData(data)
                } catch {
                    self.finish(.failure(error))
                    return
                }
            }
            if isComplete {
                // Server closed the connection: transaction complete.
                self.finish(.success(()))
            } else if let error {
                // Some legacy servers slam the door instead of a clean FIN;
                // if we already have data, treat that as the response.
                if self.hasReceivedData {
                    self.finish(.success(()))
                } else {
                    self.finish(.failure(GopherError.connectionFailed(error.localizedDescription)))
                }
            } else {
                self.receiveNext()
            }
        }
    }

    private func resetIdleTimer() {
        idleTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + GopherClient.idleTimeout)
        timer.setEventHandler { [weak self] in
            self?.finish(.failure(GopherError.timedOut))
        }
        timer.resume()
        idleTimer = timer
    }

    private func finish(_ result: Result<Void, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        idleTimer?.cancel()
        idleTimer = nil
        offlineTimer?.cancel()
        offlineTimer = nil
        if let connection {
            connection.stateUpdateHandler = nil
            connection.cancel()
        }
        continuation.resume(with: result)
    }
}
