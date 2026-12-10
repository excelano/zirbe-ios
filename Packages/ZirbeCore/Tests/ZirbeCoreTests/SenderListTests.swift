// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import XCTest
@testable import ZirbeCore

final class SenderListTests: XCTestCase {
    func testEachNonEmptyLineIsAnEntry() {
        XCTAssertEqual(SenderList.entries("news@example.com\n\nshop.example.org\r\n"), ["news@example.com", "shop.example.org"])
        XCTAssertEqual(SenderList.entries(""), [])
    }
}
