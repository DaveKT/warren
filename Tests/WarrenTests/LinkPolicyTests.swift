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
        check(["file", "smb", "afp", "nfs", "vnc", "ssh", "cifs", "FILE", "sSh"], .never)
    }

    private func click(_ selector: String, in store: BrowserStore) {
        store.open(item: GopherItem(typeChar: "h", display: "Link", selector: selector, host: "example.com", port: 70))
    }

    /// Following them all would run out of stack.
    func testALinkToALinkIsRefused() {
        let store = BrowserStore()
        for selector in ["URL:gopher://a.example/hURL:https://example.com/",
                         String(repeating: "URL:gopher://a.example/h", count: 4000)] {
            store.statusMessage = ""
            click(selector, in: store)
            XCTAssertEqual(store.statusMessage, "Not a valid Gopher address.")
            XCTAssertTrue(store.isPristine, "nothing was opened")
        }
    }

    func testAGopherLinkOpensInTheTab() throws {
        let store = BrowserStore()
        click("URL:gopher://127.0.0.1:1/h/page.html", in: store)
        let tab = try XCTUnwrap(store.selectedTab)
        XCTAssertEqual(tab.currentAddress?.urlString, "gopher://127.0.0.1:1/h/page.html")
        store.stopLoading()
    }

    func testTelnetAddresses() {
        func url(_ host: String, _ account: String = "") -> String? {
            BrowserStore.telnetURL(for: GopherAddress(host: host, port: 23, typeChar: "8", selector: account))?.absoluteString
        }
        XCTAssertEqual(url("example.com"), "telnet://example.com:23")
        XCTAssertEqual(url("example.com", "guest"), "telnet://guest@example.com:23")
        XCTAssertEqual(url("2001:db8::7", "guest"), "telnet://guest@[2001:db8::7]:23")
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
