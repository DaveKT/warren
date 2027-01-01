import XCTest
@testable import Warren

/// Issue #15.
@MainActor
final class SaveImageTests: XCTestCase {
    private var server: TestServer!
    private var store: BrowserStore!
    private var folder: URL!
    private var tab: BrowserTab { store.selectedTab! }

    override func setUp() async throws {
        server = try await TestServer()
        store = BrowserStore()
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        server.stop()
        try? FileManager.default.removeItem(at: folder)
    }

    /// Opens the test image and returns the file kept with it.
    private func openImage() async throws -> Data {
        store.showImage(server.address("/image.gif", type: "g"), title: "A picture")
        var file: Data?
        _ = await waitUntil {
            if case .loaded(_, let data) = tab.lightbox?.state { file = data }
            return file != nil
        }
        return try XCTUnwrap(file)
    }

    func testSavesTheFileTheServerSent() async throws {
        let data = try await openImage()
        let destination = folder.appendingPathComponent("image.gif")
        await store.save(data, to: destination)

        XCTAssertEqual(try Data(contentsOf: destination), TestServer.gif)
        XCTAssertEqual(store.statusMessage, "Saved image.gif.")
        XCTAssertEqual(server.received, ["/image.gif"], "not fetched again")
        XCTAssertNotNil(tab.lightbox, "the image stays open")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["image.gif"])
    }

    func testReplacesAnExistingFile() async throws {
        let destination = folder.appendingPathComponent("image.gif")
        try Data("old".utf8).write(to: destination)
        await store.save(TestServer.gif, to: destination)
        XCTAssertEqual(try Data(contentsOf: destination), TestServer.gif)
    }

    func testAFailedSaveIsReported() async {
        await store.save(TestServer.gif, to: folder.appendingPathComponent("missing/image.gif"))
        XCTAssertTrue(store.statusMessage.hasPrefix("Couldn't save image.gif: "), store.statusMessage)
    }
}
