import XCTest
@testable import Warren

final class GopherAddressTests: XCTestCase {
    func testParsesBareHost() {
        XCTAssertEqual(GopherAddress.parse("gopher.floodgap.com")?.urlString, "gopher://gopher.floodgap.com/1")
    }

    // MARK: IPv6 (issue #27)

    func testAddressesSurviveARoundTrip() throws {
        let cases: [(input: String, host: String, port: UInt16, url: String)] = [
            ("gopher://[::1]/", "::1", 70, "gopher://[::1]/1"),
            ("gopher://[::1]:7070/1/x", "::1", 7070, "gopher://[::1]:7070/1/x"),
            ("gopher://[2001:db8::7]/", "2001:db8::7", 70, "gopher://[2001:db8::7]/1"),
            ("::1", "::1", 70, "gopher://[::1]/1"),
            ("example.com", "example.com", 70, "gopher://example.com/1"),
            ("example.com:7070/0/a", "example.com", 7070, "gopher://example.com:7070/0/a"),
            ("127.0.0.1:7070", "127.0.0.1", 7070, "gopher://127.0.0.1:7070/1"),
        ]
        for (input, host, port, url) in cases {
            let first = try XCTUnwrap(GopherAddress.parse(input), input)
            XCTAssertEqual(first.host, host, input)
            XCTAssertEqual(first.port, port, input)
            XCTAssertEqual(first.urlString, url, input)
            XCTAssertEqual(GopherAddress.parse(first.urlString), first, input)
        }
    }

    /// Warren 1.0 saved IPv6 addresses without their brackets.
    func testReadsAddressesSavedWithoutBrackets() {
        let address = GopherAddress.parse("gopher://2001:db8::7/0/file.txt")
        XCTAssertEqual(address, GopherAddress(host: "2001:db8::7", typeChar: "0", selector: "/file.txt"))
    }

    /// A menu can list a host with the brackets already on.
    func testDoesNotDoubleBrackets() {
        XCTAssertEqual(GopherAddress(host: "[::1]").urlString, "gopher://[::1]/1")
    }

    // MARK: Line breaks (issue #22)

    func testRefusesLineBreaksAndNUL() {
        for code in ["%0D%0A", "%0d%0a", "%0A", "%0a", "%0D", "%0d", "%00"] {
            XCTAssertNil(GopherAddress.parse("gopher://example.com/0/first\(code)second"), code)
            XCTAssertNil(GopherAddress.parse("gopher://example.com/7/search%09one\(code)two"), code)
        }
        XCTAssertNil(GopherAddress.parse("example.com/0/first\r\nsecond"))
    }

    func testStillParsesASearch() {
        let address = GopherAddress.parse("gopher://example.com/7/search%09two%20words")
        XCTAssertEqual(address?.selector, "/search")
        XCTAssertEqual(address?.searchQuery, "two words")
    }
}
