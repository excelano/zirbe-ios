import XCTest
@testable import ZirbeCore

final class AddressParserTests: XCTestCase {
    func testNameAndAngleAddress() {
        let p = AddressParser.parseOne("Dave Anderson <dave@anderix.com>")
        XCTAssertEqual(p?.address, "dave@anderix.com")
        XCTAssertEqual(p?.displayName, "Dave Anderson")
    }

    func testBareAddressHasNoName() {
        let p = AddressParser.parseOne("dave@anderix.com")
        XCTAssertEqual(p?.address, "dave@anderix.com")
        XCTAssertNil(p?.displayName)
    }

    func testQuotedNameWithCommaStaysOneAddress() {
        let list = AddressParser.parseList("\"Anderson, Dave\" <dave@anderix.com>")
        XCTAssertEqual(list.count, 1)
        XCTAssertEqual(list.first?.displayName, "Anderson, Dave")
    }

    func testListSplitsOnTopLevelCommas() {
        let list = AddressParser.parseList("a@x.com, Bob <b@y.com>, c@z.com")
        XCTAssertEqual(list.map(\.address), ["a@x.com", "b@y.com", "c@z.com"])
    }

    func testAddressIsLowercased() {
        XCTAssertEqual(AddressParser.parseOne("DAVE@Anderix.COM")?.address, "dave@anderix.com")
    }

    func testGarbageReturnsNil() {
        XCTAssertNil(AddressParser.parseOne("not an address"))
        XCTAssertNil(AddressParser.parseOne(""))
    }

    func testANameWithACommaSurvivesTheRecipientField() {
        let people = [
            Participant(address: "ana@example.com", displayName: "Lopez, Ana"),
            Participant(address: "ben@example.com", displayName: "Ben; Sales"),
            Participant(address: "cy@example.com"),
        ]
        let field = people.map(AddressParser.written).joined(separator: ", ")
        let parsed = AddressParser.parseField(field)
        XCTAssertEqual(parsed.map(\.address), people.map(\.address))
        XCTAssertEqual(parsed.map(\.displayName), people.map(\.displayName))
        let typed = AddressParser.parseField("Ana <ana@example.com>; \"Doe, Jo\" <jo@example.com>")
        XCTAssertEqual(typed.map(\.displayName), ["Ana", "Doe, Jo"])
    }

    func testTheFragmentBeingTypedIsAfterTheLastSeparatorOutsideQuotes() {
        let field = "\"Lopez, Ana\" <ana@example.com>, be"
        XCTAssertEqual(AddressParser.fieldPieces(field).last.map(String.init), " be")
        XCTAssertEqual(AddressParser.fieldPieces("\"Lopez, An").count, 1)
    }
}
