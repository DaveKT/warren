import XCTest
@testable import Warren

/// A page that fails to load still names its tab.
@MainActor
final class FailedLoadTests: XCTestCase {
    private var server: TestServer!
    private var store: BrowserStore!
    private var tab: BrowserTab { store.selectedTab! }

    override func setUp() async throws {
        server = try await TestServer()
        store = BrowserStore()
    }

    override func tearDown() async throws {
        server.stop()
    }

    /// Nothing listens on port 1, so the connection is refused.
    private let unreachable = GopherAddress(host: "127.0.0.1", port: 1, typeChar: "0", selector: "/gone.txt")

    private func open(_ address: GopherAddress, title: String? = nil) async {
        store.open(address, title: title)
        let loaded = await waitUntil { !tab.isLoading }
        XCTAssertTrue(loaded)
    }

    private var failed: Bool {
        if case .error = tab.content { return true }
        return false
    }

    func testTheTabDoesNotKeepTheLastPagesTitle() async {
        await open(server.address("/first"))
        XCTAssertEqual(tab.title, "first")
        await open(unreachable, title: "A link")
        XCTAssertTrue(failed)
        XCTAssertEqual(tab.title, "A link")

        // And the same after coming back to it.
        store.goBack()
        XCTAssertEqual(tab.title, "first")
        store.goForward()
        XCTAssertEqual(tab.title, "A link")
    }

    func testATypedAddressIsTheTitle() async {
        await open(unreachable)
        XCTAssertTrue(failed)
        XCTAssertEqual(tab.title, unreachable.displayString)
        XCTAssertEqual(tab.tooltip, unreachable.urlString)
    }

    func testAPageThatFailsToReloadKeepsItsTitle() async {
        await open(server.address("/first"), title: "A link")
        server.stop()
        store.reload()
        let loaded = await waitUntil { !tab.isLoading }
        XCTAssertTrue(loaded)
        XCTAssertTrue(failed)
        XCTAssertEqual(tab.title, "first")
    }
}
