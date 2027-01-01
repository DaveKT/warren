import Foundation
import ImageIO
import Network
import UniformTypeIdentifiers
@testable import Warren

/// A Gopher server on this Mac for one test. What it does depends on the
/// selector:
/// - `/hang`: never answers.
/// - `/trickle`: sends 1 MB, then keeps the connection open.
/// - `/big/<MB>`: sends that many copies of `chunk`.
/// - `/image.gif`: an animated GIF.
/// - anything else: a one-line text page naming the selector.
final class TestServer: @unchecked Sendable {
    static let chunk = Data((0..<(1 << 20)).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 8) })

    /// Two frames, so saving only the first would show.
    static let gif: Data = {
        let data = NSMutableData()
        let file = CGImageDestinationCreateWithData(data, UTType.gif.identifier as CFString, 2, nil)!
        for gray in [0.2, 0.8] {
            let context = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpaceCreateDeviceGray(),
                                    bitmapInfo: CGImageAlphaInfo.none.rawValue)!
            context.setFillColor(gray: gray, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
            CGImageDestinationAddImage(file, context.makeImage()!, nil)
        }
        CGImageDestinationFinalize(file)
        return data as Data
    }()

    private let listener: NWListener
    private let queue = DispatchQueue(label: "test.server")
    private var requests: [String] = []
    private var closed: [String] = []

    init() async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] in self?.accept($0) }
        await withCheckedContinuation { (ready: CheckedContinuation<Void, Never>) in
            listener.stateUpdateHandler = { [listener] state in
                guard case .ready = state else { return }
                listener.stateUpdateHandler = nil
                ready.resume()
            }
            listener.start(queue: queue)
        }
    }

    func stop() { listener.cancel() }

    func address(_ selector: String, type: Character = "0") -> GopherAddress {
        GopherAddress(host: "127.0.0.1", port: listener.port!.rawValue, typeChar: type, selector: selector)
    }

    /// Selectors asked for, in order.
    var received: [String] { queue.sync { requests } }
    /// Selectors of requests whose connection the client closed early.
    var abandoned: [String] { queue.sync { closed } }

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, _, _ in
            guard let self, let data else { return connection.cancel() }
            let selector = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\r\n", with: "")
            self.requests.append(selector)
            if selector == "/hang" {
                self.watch(connection, selector)
            } else if selector == "/trickle" {
                connection.send(content: Self.chunk, completion: .idempotent)
                self.watch(connection, selector)
            } else if selector.hasPrefix("/big/"), let count = Int(selector.dropFirst(5)) {
                self.send(count, on: connection)
            } else {
                let page = selector == "/image.gif" ? Self.gif : Data("This is \(selector)".utf8)
                connection.send(content: page, contentContext: .finalMessage,
                                isComplete: true, completion: .contentProcessed { _ in connection.cancel() })
            }
        }
    }

    private func watch(_ connection: NWConnection, _ selector: String) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { [weak self] _, _, _, _ in
            self?.closed.append(selector)
            connection.cancel()
        }
    }

    private func send(_ count: Int, on connection: NWConnection) {
        guard count > 0 else {
            connection.send(content: nil, contentContext: .finalMessage, isComplete: true,
                            completion: .contentProcessed { _ in connection.cancel() })
            return
        }
        connection.send(content: Self.chunk, completion: .contentProcessed { [weak self] error in
            if error == nil { self?.send(count - 1, on: connection) } else { connection.cancel() }
        })
    }
}

/// Waits for something that happens in the background.
@MainActor
func waitUntil(timeout: TimeInterval = 5, _ condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
        if Date() > deadline { return false }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return true
}
