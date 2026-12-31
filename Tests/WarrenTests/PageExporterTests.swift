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

    // MARK: Link addresses (issue #29)

    private static let hostileMenu: [GopherItem] = [
        link("1", "Plain", "/docs"),
        link("0", "Parens", "/a)b(c"),
        link("0", "Host", "/x", host: "h.example)<b> c"),
        link("h", "Web", "URL:https://example.com/a) b<c>\\d"),
        link("h", "File", "URL:file:///Applications/My_App.app"),
        link("h", "Gopher", "URL:gopher://example.org/1/x"),
        link("h", "Ftp", "URL:ftp://example.com/x"),
        link("h", "Page", "/page.html"),
    ]

    private static func link(_ type: Character, _ display: String, _ selector: String,
                             host: String = "example.com") -> GopherItem {
        GopherItem(typeChar: type, display: display, selector: selector, host: host, port: 70)
    }

    private let menuAddress = GopherAddress(host: "example.com", selector: "/a<b>(c)")

    func testMarkdownEscapesAddresses() {
        let text = PageExporter.render(content: .menu(Self.hostileMenu), title: "Menu",
                                       address: menuAddress, format: .markdown)
        XCTAssertEqual(text, """
        # Menu

        Source: <gopher://example.com/1/a%3Cb%3E%28c%29>

        - [Plain](gopher://example.com/1/docs) *(Menu)*
        - [Parens](gopher://example.com/0/a%29b%28c) *(Text)*
        - [Host](gopher://h.example%29%3Cb%3E%20c/0/x) *(Text)*
        - [Web](https://example.com/a%29%20b%3Cc%3E%5Cd) *(HTML)*
        - File: file:///Applications/My\\_App.app *(HTML)*
        - [Gopher](gopher://example.org/1/x) *(HTML)*
        - Ftp: ftp://example.com/x *(HTML)*
        - [Page](gopher://example.com/h/page.html) *(HTML)*

        """)
    }

    /// Reads the saved page back, as a Markdown viewer would.
    func testMarkdownLinksGoWhereThePagesDo() throws {
        let web = "http://example.com&#46;evil.example/?a=1&b=2&amp;c=3"
        let page = GopherAddress(host: "example.com", typeChar: "0", selector: "/a&lt;b&c")
        let text = try XCTUnwrap(PageExporter.render(
            content: .menu([Self.link("h", "Web", "URL:" + web), Self.link("0", "Page", page.selector)]),
            title: "Menu", address: page, format: .markdown))
        let links = try AttributedString(markdown: text).runs.compactMap { $0.link?.absoluteString }
        XCTAssertEqual(links.count, 3)
        XCTAssertEqual(GopherAddress.parse(links[0]), page, "the Source line")
        XCTAssertEqual(links[1], web)
        XCTAssertEqual(GopherAddress.parse(links[2]), page)
    }

    func testPlainTextEscapesAddresses() {
        let text = PageExporter.render(content: .menu(Self.hostileMenu), title: "Menu",
                                       address: menuAddress, format: .plainText)
        let lines = text?.components(separatedBy: "\n") ?? []
        XCTAssertTrue(lines.contains("[HTML] Web  <https://example.com/a%29%20b%3Cc%3E%5Cd>"))
        XCTAssertTrue(lines.contains("[HTML] File  file:///Applications/My_App.app"))
        XCTAssertTrue(lines.contains("[Menu] Plain  <gopher://example.com/1/docs>"))
    }

    /// Encoding happens at export only; the stored form stays the same.
    func testEncodedAddressIsTheSamePlace() {
        let address = GopherAddress(host: "example.com", typeChar: "0", selector: "/a)b (c")
        XCTAssertEqual(GopherAddress.parse(PageExporter.linkDestination(address.urlString)), address)
        XCTAssertEqual(address.urlString, "gopher://example.com/0/a)b%20(c")
    }
}
