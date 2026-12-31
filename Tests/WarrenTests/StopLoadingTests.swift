import XCTest
@testable import Warren

/// Issue #24.
@MainActor
final class StopLoadingTests: XCTestCase {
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

    private var text: String? {
        if case .text(let text) = tab.content { return text }
        return nil
    }

    private var isStopped: Bool {
        if case .stopped = tab.content { return true }
        return false
    }

    private func openPage(_ selector: String) async {
        store.open(server.address(selector))
        let loaded = await waitUntil { !tab.isLoading }
        XCTAssertTrue(loaded)
        XCTAssertEqual(text, "This is \(selector)")
    }

    /// Opens a page that never arrives, and waits for the server to have
    /// the request.
    private func openHangingPage() async {
        let count = server.received.count
        store.open(server.address("/hang"))
        let asked = await waitUntil { server.received.count > count }
        XCTAssertTrue(asked)
        XCTAssertTrue(tab.isLoading)
    }

    func testStoppingANewPage() async {
        await openPage("/first")
        await openHangingPage()
        store.stopLoading()

        XCTAssertTrue(isStopped)
        XCTAssertFalse(tab.isLoading)
        XCTAssertEqual(store.statusMessage, "")
        XCTAssertEqual(store.addressBarText, server.address("/hang").displayString)
        XCTAssertNil(tab.history[1].content, "not cached, so it loads again")
        let closed = await waitUntil { server.abandoned == ["/hang"] }
        XCTAssertTrue(closed, "the connection is closed")

        store.goBack()
        XCTAssertEqual(text, "This is /first")
        XCTAssertTrue(tab.canGoForward)
        store.goForward()
        XCTAssertTrue(tab.isLoading)
        store.stopLoading()
    }

    func testStoppingATabsFirstPage() async {
        await openHangingPage()
        store.stopLoading()
        XCTAssertTrue(isStopped)
        XCTAssertFalse(tab.isShowingHome)
        XCTAssertTrue(tab.canGoBack)
        store.goBack()
        XCTAssertTrue(tab.isShowingHome)
        XCTAssertTrue(tab.canGoForward)
    }

    func testStoppingAReloadKeepsThePage() async {
        await openPage("/first")
        store.reload()
        XCTAssertTrue(tab.isLoading)
        store.stopLoading()
        XCTAssertFalse(tab.isLoading)
        XCTAssertEqual(text, "This is /first")
    }

    func testReloadAfterStop() async {
        await openHangingPage()
        store.stopLoading()
        store.reload()
        XCTAssertTrue(tab.isLoading)
        store.stopLoading()
        XCTAssertTrue(isStopped)
    }

    /// Only the newest load goes on; the others close their connections.
    func testAReplacedLoadIsCancelled() async {
        await openHangingPage()
        await openPage("/second")
        let closed = await waitUntil { server.abandoned == ["/hang"] }
        XCTAssertTrue(closed)
    }

    func testGoingHomeCancelsTheLoad() async {
        await openHangingPage()
        store.goHome()
        XCTAssertTrue(tab.isShowingHome)
        let closed = await waitUntil { server.abandoned == ["/hang"] }
        XCTAssertTrue(closed)
    }

    func testAStoppedPageIsNotAPage() async {
        await openHangingPage()
        store.stopLoading()
        XCTAssertFalse(PageExporter.canExport(tab.content))
        XCTAssertTrue(tab.content.findableLines.isEmpty)
        XCTAssertEqual(tab.sessionSnapshot?.showsHome, false)
    }
}
