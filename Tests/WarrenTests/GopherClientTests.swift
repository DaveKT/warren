import XCTest
@testable import Warren

final class GopherClientTests: XCTestCase {
    // MARK: Requests (issue #22)

    func testRequestIsOneLine() throws {
        let plain = GopherAddress(host: "example.com", selector: "/a b")
        XCTAssertEqual(try GopherClient.request(for: plain), Data("/a b\r\n".utf8))
        let search = GopherAddress(host: "example.com", typeChar: "7", selector: "/s", searchQuery: "x y")
        XCTAssertEqual(try GopherClient.request(for: search), Data("/s\tx y\r\n".utf8))
    }

    /// Addresses that never went through `parse`.
    func testRefusesToSendMoreThanOneLine() {
        for bad in ["a\r\nb", "a\nb", "a\rb", "a\0b"] {
            XCTAssertThrowsError(try GopherClient.request(for: GopherAddress(host: "h", selector: bad)))
            XCTAssertThrowsError(try GopherClient.request(
                for: GopherAddress(host: "h", selector: "/s", searchQuery: bad)))
        }
        XCTAssertThrowsError(try GopherClient.request(for: GopherAddress(host: "h", selector: "a\tb")))
    }

    // MARK: Cancelling (issue #24)

    /// A cancel can come before the fetch has started. It used to be lost,
    /// and the fetch went on until it timed out.
    func testCancellingAtOnce() async throws {
        let server = try await TestServer()
        defer { server.stop() }
        let address = server.address("/hang")
        let start = Date()
        for _ in 0..<200 {
            let task = Task { try await GopherClient.fetch(address) }
            task.cancel()
            do {
                _ = try await task.value
                XCTFail("should have been cancelled")
            } catch {
                XCTAssertTrue(error is CancellationError)
            }
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
    }
}
