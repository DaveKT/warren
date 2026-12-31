import XCTest
@testable import Warren

final class GopherAddressTests: XCTestCase {
    func testParsesBareHost() {
        XCTAssertEqual(GopherAddress.parse("gopher.floodgap.com")?.urlString, "gopher://gopher.floodgap.com/1")
    }
}
