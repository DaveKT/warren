import XCTest
@testable import Warren

/// Issue #23.
@MainActor
final class ClearHistoryTests: XCTestCase {
    private var folder: URL!
    private var sessionFile: URL { folder.appendingPathComponent("session.json") }

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func address(_ name: String) -> GopherAddress {
        GopherAddress(host: "example.com", typeChar: "0", selector: "/" + name)
    }

    private func cleared(_ names: String...) -> ClearedHistory {
        .addresses(Set(names.map { address($0).urlString }))
    }

    /// A tab that has been to these pages, each scrolled to 100 times its
    /// position, and is on `current` (-1 for Home).
    private func tab(_ names: String, at current: Int, startedAtHome: Bool = true) -> BrowserTab {
        let tab = BrowserTab()
        tab.history = names.map { HistoryEntry(address: address(String($0)), title: String($0), content: .text(String($0))) }
        tab.historyIndex = current
        tab.startedAtHome = startedAtHome
        for index in tab.history.indices { tab.scrollOffsets[index] = CGPoint(x: 0, y: 100 * index) }
        if current >= 0 { tab.content = tab.history[current].content! }
        return tab
    }

    private func names(_ tab: BrowserTab) -> String { tab.history.map(\.title).joined() }

    // MARK: Tabs

    func testCurrentPageAtTheStart() {
        let tab = tab("abc", at: 0)
        tab.forget(cleared("a", "b"))
        XCTAssertEqual(names(tab), "ac")
        XCTAssertEqual(tab.historyIndex, 0)
        XCTAssertEqual(tab.scrollOffsets, [0: CGPoint(x: 0, y: 0), 1: CGPoint(x: 0, y: 200)])
        XCTAssertNil(tab.pendingScrollRestore, "it hasn't moved")
    }

    func testCurrentPageInTheMiddle() {
        let tab = tab("abcde", at: 2)
        tab.forget(cleared("a", "c", "d"))
        XCTAssertEqual(names(tab), "bce")
        XCTAssertEqual(tab.historyIndex, 1)
        XCTAssertEqual(tab.scrollOffsets.mapValues(\.y), [0: 100, 1: 200, 2: 400])
        XCTAssertEqual(tab.pendingScrollRestore?.y, 200)
    }

    func testCurrentPageAtTheEnd() {
        let tab = tab("abc", at: 2)
        tab.forget(.everything)
        XCTAssertEqual(names(tab), "c")
        XCTAssertEqual(tab.historyIndex, 0)
        XCTAssertFalse(tab.canGoBack)
        XCTAssertFalse(tab.canGoForward)
        guard case .text("c") = tab.content else { return XCTFail("the page stays") }
    }

    func testOnlyPage() {
        let tab = tab("a", at: 0)
        tab.forget(.everything)
        XCTAssertEqual(names(tab), "a")
        XCTAssertFalse(tab.canGoBack)
    }

    func testOnHomeWithAForwardList() {
        let tab = tab("abc", at: -1)
        tab.forget(cleared("a"))
        XCTAssertEqual(names(tab), "bc")
        XCTAssertEqual(tab.historyIndex, -1)
        XCTAssertTrue(tab.canGoForward)
        tab.forget(.everything)
        XCTAssertTrue(tab.history.isEmpty)
        XCTAssertEqual(tab.historyIndex, -1)
        XCTAssertFalse(tab.canGoForward)
    }

    /// Go → Home covers the current page, so it isn't on screen.
    func testHomeOverAPage() {
        let everything = tab("abc", at: 1)
        everything.content = .home
        everything.forget(.everything)
        XCTAssertTrue(everything.history.isEmpty)
        XCTAssertNil(everything.currentAddress)

        let first = tab("abc", at: 0, startedAtHome: false)
        first.content = .home
        first.forget(cleared("a"))
        XCTAssertEqual(names(first), "bc")
        XCTAssertEqual(first.historyIndex, -1)
        XCTAssertNotNil(first.sessionSnapshot, "still saved with the session")
    }

    func testARestoredTabKeepsThePageItHasYetToLoad() throws {
        let saved = SessionSnapshot.Tab(entries: [entry("a"), entry("b")], historyIndex: 1, showsHome: false)
        let tab = try XCTUnwrap(BrowserTab(restoring: saved))
        tab.forget(.everything)
        XCTAssertEqual(names(tab), "b")
        XCTAssertEqual(tab.historyIndex, 0)
    }

    // MARK: Closed tabs

    func testClosedTabs() {
        let store = BrowserStore()
        let undo = UndoManager()
        store.undoManager = undo
        for names in ["ab", "ca"] {
            let closing = tab(names, at: 1)
            store.tabs.append(closing)
            store.closeTab(closing)
        }
        store.forget(cleared("b")) // the first one's page
        XCTAssertTrue(store.canReopenClosedTab)
        store.reopenLastClosedTab()
        XCTAssertEqual(store.selectedTab.map(names), "ca")
        XCTAssertFalse(store.canReopenClosedTab)

        store.closeSelectedTab()
        store.forget(.everything)
        XCTAssertFalse(store.canReopenClosedTab)
    }

    // MARK: Saved session

    private func entry(_ name: String) -> SessionSnapshot.Entry {
        SessionSnapshot.Entry(url: address(name).urlString, title: name)
    }

    private func session(_ windows: [[(String, Int)]], selected: Int = 0) -> SessionSnapshot {
        SessionSnapshot(windows: windows.map { tabs in
            SessionSnapshot.Window(frame: nil, tabs: tabs.map { names, index in
                SessionSnapshot.Tab(entries: names.map { entry(String($0)) }, historyIndex: index,
                                    showsHome: false, startedAtHome: true)
            }, selectedTab: selected)
        })
    }

    private func names(_ session: SessionSnapshot?) -> [[String]]? {
        session?.windows.map { $0.tabs.map { $0.entries.map(\.title).joined() } }
    }

    func testSessionFilter() throws {
        let saved = session([[("abc", 2), ("a", 0), ("bd", -1)], [("aa", 1)]], selected: 2)
        let filtered = try XCTUnwrap(saved.removing(cleared("a", "c")))
        XCTAssertEqual(names(filtered), [["b", "bd"]])
        XCTAssertEqual(filtered.windows[0].tabs.map(\.historyIndex), [0, -1])
        XCTAssertEqual(filtered.windows[0].selectedTab, 1)
        XCTAssertNil(saved.removing(.everything))
        XCTAssertNil(saved.removing(cleared("a", "b", "c", "d")))
    }

    func testClearingChangesTheSavedFile() throws {
        try JSONEncoder().encode(session([[("ab", 1)]])).write(to: sessionFile)
        let store = SessionStore(folder: folder)
        store.forget(cleared("a"))
        XCTAssertTrue(store.canRestore)
        XCTAssertEqual(names(try JSONDecoder().decode(SessionSnapshot.self, from: Data(contentsOf: sessionFile))), [["b"]])
        store.forget(.everything)
        XCTAssertFalse(store.canRestore)
        XCTAssertFalse(FileManager.default.fileExists(atPath: sessionFile.path))
    }

    // MARK: What a clear removes

    /// History with a visit to each page this many hours ago, newest first.
    private func history(_ visits: [(name: String, hours: Double)]) throws -> HistoryStore {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let items = visits.map {
            HistoryItem(urlString: address($0.name).urlString, title: $0.name,
                        visitedAt: Date().addingTimeInterval(-3600 * $0.hours))
        }
        try encoder.encode(items).write(to: folder.appendingPathComponent("history.json"))
        return HistoryStore(folder: folder)
    }

    func testATimedClearNamesOnlyWhatItRemoved() throws {
        let store = try history([("a", 0.1), ("b", 0.2), ("a", 5), ("c", 6)])
        var result: ClearedHistory?
        store.onClear = { result = $0 }
        store.clear(.pastHour)
        XCTAssertEqual(store.items.map(\.title), ["a", "c"])
        let cleared = try XCTUnwrap(result)
        XCTAssertTrue(cleared.contains(address("b").urlString))
        XCTAssertFalse(cleared.contains(address("a").urlString), "still listed from an older visit")
        XCTAssertFalse(cleared.contains(address("c").urlString))
    }

    func testClearingAllCoversPagesNotListed() throws {
        let store = try history([("a", 1)])
        var result: ClearedHistory?
        store.onClear = { result = $0 }
        store.clear(.all)
        XCTAssertEqual(result?.contains(address("removed earlier").urlString), true)
    }

    /// 1.0 saved IPv6 addresses without brackets (issue #27).
    func testMatchesAddressesSavedInTheOldForm() {
        let old = HistoryItem(urlString: "gopher://::1/0/x", title: "x", visitedAt: Date())
        let cleared = ClearedHistory(removed: [old], remaining: [])
        XCTAssertTrue(cleared.contains("gopher://[::1]/0/x"))
    }

    // MARK: While a page loads

    /// The load finishes after its entry has moved to another position.
    func testClearingDuringALoad() async throws {
        let server = try await TestServer()
        defer { server.stop() }
        let store = BrowserStore()
        for name in ["/one", "/two"] {
            store.open(server.address(name))
            _ = await waitUntil { store.selectedTab?.isLoading == false }
        }
        store.open(server.address("/three"))
        store.forget(.everything)
        let tab = try XCTUnwrap(store.selectedTab)
        _ = await waitUntil { !tab.isLoading }
        XCTAssertEqual(tab.history.count, 1)
        guard case .text("This is /three") = tab.history[0].content else { return XCTFail("cached in its new place") }
        XCTAssertFalse(tab.canGoBack)
    }
}
