import XCTest
@testable import Warren

/// Issue #31.
@MainActor
final class LinkPolicyTests: XCTestCase {
    private func check(_ schemes: [String], _ policy: LinkPolicy, line: UInt = #line) {
        for scheme in schemes {
            XCTAssertEqual(LinkPolicy(scheme: scheme), policy, scheme, line: line)
        }
    }

    func testSortsSchemes() {
        check(["http", "https", "mailto", "HTTPS", "MailTo"], .open)
        check(["gopher", "GOPHER"], .openInWarren)
        check(["telnet", "tn3270", "ftp", "Telnet", "x-apple.systempreferences", "javascript", ""], .askFirst)
        check(["file", "smb", "afp", "nfs", "vnc", "ssh", "FILE", "sSh"], .never)
    }

    func testAlertCancelsByDefault() throws {
        let alert = LinkAlert.make(for: try XCTUnwrap(URL(string: "telnet://guest@example.com:23")))
        XCTAssertEqual(alert.informativeText, "telnet://guest@example.com:23")
        XCTAssertEqual(alert.buttons.map(\.title), ["Cancel", "Open"])
        XCTAssertTrue(alert.window.defaultButtonCell === alert.buttons[0].cell)
    }

    /// A server could otherwise push the buttons off the screen.
    func testAlertStaysSmallForAHugeAddress() throws {
        let long = "x-app://" + String(repeating: "abcdefghi/", count: 5000)
        let alert = LinkAlert.make(for: try XCTUnwrap(URL(string: long)))
        alert.layout()
        XCTAssertLessThan(alert.window.frame.height, 500)
        let scrollView = try XCTUnwrap(alert.accessoryView as? NSScrollView)
        let textView = try XCTUnwrap(scrollView.documentView as? NSTextView)
        XCTAssertEqual(textView.string, long, "all of it is there")
        XCTAssertFalse(textView.acceptsFirstResponder, "or the alert would scroll past the scheme")
    }
}
