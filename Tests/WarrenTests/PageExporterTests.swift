import XCTest
@testable import Warren

@MainActor
final class PageExporterTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: Writing (issue #28)

    func testWritesThePage() throws {
        let url = folder.appendingPathComponent("page.txt")
        try PageExporter.write("Grüße ⛏️\n", to: url)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "Grüße ⛏️\n")
    }

    func testReportsAFailedWrite() {
        let url = folder.appendingPathComponent("missing/page.txt")
        XCTAssertThrowsError(try PageExporter.write("text", to: url))
    }
}
