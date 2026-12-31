import XCTest
@testable import Warren

/// Reading the bookmarks and history files (issues #19 and #26).
@MainActor
final class StoreFileTests: XCTestCase {
    private var folder: URL!
    private let address = GopherAddress(host: "example.com", selector: "/new")

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        try? FileManager.default.removeItem(at: folder)
    }

    private func write(_ text: String, to name: String) throws {
        try Data(text.utf8).write(to: folder.appendingPathComponent(name))
    }

    private func contents(of name: String) throws -> String {
        try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
    }

    private func files() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    }

    private var starterTitles: [String] { BookmarkStore.starterBookmarks.map(\.title) }

    // MARK: Bookmarks

    func testNoBookmarksFileGivesStarters() throws {
        let store = BookmarkStore(folder: folder)
        XCTAssertEqual(store.root.map(\.title), starterTitles)
        XCTAssertNil(store.takeDamagedFile())
    }

    func testEmptyBookmarksStayEmpty() throws {
        try write(#"{"version": 2, "items": []}"#, to: "bookmarks.json")
        XCTAssertTrue(BookmarkStore(folder: folder).root.isEmpty)
    }

    func testVersion1BookmarksStillLoad() throws {
        try write(#"[{"id": "\#(UUID())", "title": "Old", "urlString": "gopher://example.com/1"}]"#,
                  to: "bookmarks.json")
        XCTAssertEqual(BookmarkStore(folder: folder).root.map(\.title), ["Old"])
        XCTAssertEqual(BookmarkStore(folder: folder).root.map(\.title), ["Old"], "after migrating")
        XCTAssertEqual(try files(), ["bookmarks.json"])
    }

    /// 1.0 saved IPv6 addresses without brackets (issue #27).
    func testRecognisesABookmarkSavedInTheOldForm() throws {
        try write(#"{"version": 2, "items": [{"id": "\#(UUID())", "title": "Old", "urlString": "gopher://::1/1"}]}"#,
                  to: "bookmarks.json")
        let store = BookmarkStore(folder: folder)
        let address = try XCTUnwrap(store.root.first?.address)
        XCTAssertTrue(store.contains(address))
        store.addBookmark(title: "Again", address: address, undo: nil)
        XCTAssertEqual(store.root.map(\.title), ["Old"])
        store.remove(address: address, undo: nil)
        XCTAssertTrue(store.root.isEmpty)
    }

    func testDamagedBookmarksAreKept() throws {
        let damaged = #"{"version": 2, "items": [{"title": "Prec"#
        try write(damaged, to: "bookmarks.json")
        let store = BookmarkStore(folder: folder)
        XCTAssertEqual(store.root.map(\.title), starterTitles)

        let kept = try XCTUnwrap(store.takeDamagedFile()?.keptAs)
        XCTAssertNotNil(kept.lastPathComponent.range(
            of: #"^bookmarks-damaged-\d{8}-\d{6}\.json$"#, options: .regularExpression))
        XCTAssertNil(store.takeDamagedFile(), "only reported once")

        store.addBookmark(title: "New", address: address, undo: nil)
        XCTAssertEqual(try contents(of: kept.lastPathComponent), damaged)
        XCTAssertEqual(BookmarkStore(folder: folder).root.map(\.title), starterTitles + ["New"])
    }

    /// The folder can't be changed, so the file can't be moved. It must
    /// survive even if the folder becomes writable again.
    func testDamagedFileThatCannotMoveIsNeverReplaced() throws {
        try write("damaged", to: "bookmarks.json")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        let store = BookmarkStore(folder: folder)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)

        let report = try XCTUnwrap(store.takeDamagedFile())
        XCTAssertNil(report.keptAs)
        store.addBookmark(title: "New", address: address, undo: nil)
        XCTAssertEqual(try contents(of: "bookmarks.json"), "damaged")
        XCTAssertEqual(try files(), ["bookmarks.json"])
    }

    func testRestoresStartersToAnEmptyList() throws {
        try write(#"{"version": 2, "items": []}"#, to: "bookmarks.json")
        let store = BookmarkStore(folder: folder)
        store.restoreStarterBookmarks(undo: nil)
        XCTAssertEqual(store.root.map(\.title), starterTitles)
        XCTAssertEqual(BookmarkStore(folder: folder).root.map(\.title), starterTitles)

        store.restoreStarterBookmarks(undo: nil)
        XCTAssertEqual(store.root.count, starterTitles.count, "only when there are none")
    }

    // MARK: History

    func testNoHistoryFileGivesEmptyHistory() {
        let store = HistoryStore(folder: folder)
        XCTAssertTrue(store.items.isEmpty)
        XCTAssertNil(store.takeDamagedFile())
    }

    func testDamagedHistoryIsKept() throws {
        try write(#"[{"title": "Prec"#, to: "history.json")
        let store = HistoryStore(folder: folder)
        XCTAssertTrue(store.items.isEmpty)
        let kept = try XCTUnwrap(store.takeDamagedFile()?.keptAs)
        XCTAssertTrue(kept.lastPathComponent.hasPrefix("history-damaged-"))

        store.record(address: address, title: "New")
        XCTAssertEqual(try contents(of: kept.lastPathComponent), #"[{"title": "Prec"#)
        XCTAssertEqual(HistoryStore(folder: folder).items.map(\.title), ["New"])
    }
}
