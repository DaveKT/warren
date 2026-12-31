import CryptoKit
import XCTest
@testable import Warren

/// Issue #25.
@MainActor
final class DownloadTests: XCTestCase {
    private var server: TestServer!
    private var folder: URL!
    private var destination: URL { folder.appendingPathComponent("file.bin") }

    override func setUp() async throws {
        server = try await TestServer()
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        server.stop()
        try? FileManager.default.removeItem(at: folder)
    }

    private func files() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path)
    }

    /// Where the download in progress is being written: the file of that
    /// name this process has open.
    private func partialFile() -> URL? {
        for descriptor in Int32(0)..<1024 {
            var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            guard fcntl(descriptor, F_GETPATH, &path) != -1 else { continue }
            let url = URL(fileURLWithPath: String(cString: path))
            if url.lastPathComponent == destination.lastPathComponent { return url }
        }
        return nil
    }

    /// The memory this process has in use, as Activity Monitor counts it.
    private nonisolated static func memoryInUse() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Int(info.phys_footprint) : 0
    }

    private final class Peak: @unchecked Sendable {
        var memory = 0
        var received: [Int64] = []
    }

    func testDownloadsMoreThanThePageLimit() async throws {
        let before = Self.memoryInUse()
        let peak = Peak()
        let sampler = Task.detached {
            while !Task.isCancelled {
                peak.memory = max(peak.memory, Self.memoryInUse())
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
        try await GopherClient.download(server.address("/big/100"), to: destination) { peak.received.append($0) }
        sampler.cancel()
        await sampler.value

        var expected = SHA256()
        for _ in 0..<100 { expected.update(data: TestServer.chunk) }
        let saved = try Data(contentsOf: destination, options: .alwaysMapped)
        XCTAssertEqual(saved.count, 100 << 20)
        XCTAssertTrue(SHA256.hash(data: saved) == expected.finalize())
        XCTAssertGreaterThan(before, 0)
        XCTAssertLessThan(peak.memory - before, 40 << 20, "held in memory")
        XCTAssertFalse(peak.received.isEmpty)
        XCTAssertEqual(peak.received, peak.received.sorted())
        XCTAssertEqual(try files(), ["file.bin"])
    }

    func testPagesStillHaveALimit() async {
        do {
            _ = try await GopherClient.fetch(server.address("/big/65"))
            XCTFail("should be too large")
        } catch {
            guard case GopherError.responseTooLarge = error else { return XCTFail("\(error)") }
        }
    }

    func testCancellingLeavesNothingBehind() async throws {
        let store = BrowserStore()
        store.startDownload(server.address("/trickle"), to: destination)
        let started = await waitUntil { (store.downloads.first?.received ?? 0) > 0 }
        XCTAssertTrue(started)
        let partial = try XCTUnwrap(partialFile())
        XCTAssertTrue(FileManager.default.fileExists(atPath: partial.path))
        XCTAssertEqual(try files(), [], "nothing at the destination yet")

        store.cancelDownload(store.downloads[0].id)
        let ended = await waitUntil { store.downloads.isEmpty }
        XCTAssertTrue(ended)
        XCTAssertEqual(store.statusMessage, "Download cancelled.")
        XCTAssertEqual(try files(), [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: partial.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: partial.deletingLastPathComponent().path))
        let closed = await waitUntil { server.abandoned == ["/trickle"] }
        XCTAssertTrue(closed)
    }

    func testAnExistingFileIsReplacedOnlyOnSuccess() async throws {
        try Data("old".utf8).write(to: destination)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: destination.path)

        let store = BrowserStore()
        store.startDownload(server.address("/trickle"), to: destination)
        let started = await waitUntil { (store.downloads.first?.received ?? 0) > 0 }
        XCTAssertTrue(started)
        store.cancelDownload(store.downloads[0].id)
        _ = await waitUntil { store.downloads.isEmpty }
        XCTAssertEqual(try Data(contentsOf: destination), Data("old".utf8))

        store.startDownload(server.address("/new"), to: destination)
        _ = await waitUntil { store.downloads.isEmpty }
        XCTAssertEqual(store.statusMessage, "Saved file.bin.")
        XCTAssertEqual(try Data(contentsOf: destination), Data("This is /new".utf8))
        let mode = try FileManager.default.attributesOfItem(atPath: destination.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode.map { $0 & 0o111 }, 0, "doesn't inherit the old file's permissions")
    }

    func testAFailedWriteIsReported() async throws {
        let store = BrowserStore()
        store.startDownload(server.address("/new"), to: folder.appendingPathComponent("missing/file.bin"))
        _ = await waitUntil { store.downloads.isEmpty }
        XCTAssertTrue(store.statusMessage.hasPrefix("Download failed: "), store.statusMessage)
    }
}
