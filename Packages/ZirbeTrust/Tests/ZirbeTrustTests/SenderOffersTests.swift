// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import XCTest
@testable import ZirbeTrust

private func warnedAtVendor() -> Judgment {
    let signing = TrustConversation(
        id: "<a@x>",
        members: [],
        messages: [TrustMessage(from: TrustPerson(address: "x@vendor.example", claimed: "DocuSign"))]
    )
    let greeting = TrustConversation(
        id: "<b@x>",
        members: [],
        messages: [TrustMessage(from: TrustPerson(address: "y@vendor.example"))]
    )
    let trust = Trust(lists: TrustLists(), book: [], accounts: [TrustAccount(address: "me@example.com", name: "")])
    return trust.judge([signing, greeting])
}

final class SenderOffersTests: XCTestCase {
    func testAWarnedSenderOrDomainCannotBeAddedFromARow() {
        let judgment = warnedAtVendor()
        XCTAssertFalse(judgment.warnings(forEntry: "x@vendor.example").isEmpty)
        let warnings = { (entry: String) -> [SenderWarning]? in judgment.warnings(forEntry: entry) }
        XCTAssertEqual(
            SenderOffers.known("y@vendor.example", warnings: warnings),
            [
                KnownOffer(entry: "y@vendor.example", refusal: nil),
                KnownOffer(entry: "vendor.example", refusal: SenderOffers.warnedDomain),
            ]
        )
        XCTAssertEqual(
            SenderOffers.known("X@Vendor.example ", warnings: warnings),
            [
                KnownOffer(entry: "x@vendor.example", refusal: SenderOffers.warnedSender),
                KnownOffer(entry: "vendor.example", refusal: SenderOffers.warnedDomain),
            ]
        )
        XCTAssertEqual(
            SenderOffers.known("ana@other.example", warnings: warnings),
            [
                KnownOffer(entry: "ana@other.example", refusal: nil),
                KnownOffer(entry: "other.example", refusal: nil),
            ]
        )
    }

    func testADomainTheRulesRefuseIsNotOffered() {
        let none = { (_: String) -> [SenderWarning]? in [] }
        XCTAssertEqual(
            SenderOffers.known("ana@gmail.com", warnings: none),
            [KnownOffer(entry: "ana@gmail.com", refusal: nil)]
        )
        XCTAssertEqual(
            SenderOffers.known("ana@pages.github.io", warnings: none).map(\.entry),
            ["ana@pages.github.io", "pages.github.io"]
        )
    }

    func testASubdomainSenderIsOfferedItsRegistrableDomain() {
        let none = { (_: String) -> [SenderWarning]? in [] }
        XCTAssertEqual(
            SenderOffers.known("news@mail.example.co.uk", warnings: none).map(\.entry),
            ["news@mail.example.co.uk", "example.co.uk"]
        )
    }

    func testNothingIsOfferedForSomethingThatIsNotAnAddress() {
        XCTAssertEqual(SenderOffers.known("no-at-sign", warnings: { _ in [] }), [])
    }

    func testASenderNotJudgedYetCannotBeAdded() {
        XCTAssertEqual(
            SenderOffers.known("ana@other.example", warnings: { _ in nil }),
            [
                KnownOffer(entry: "ana@other.example", refusal: SenderOffers.notJudged),
                KnownOffer(entry: "other.example", refusal: SenderOffers.notJudged),
            ]
        )
    }

    func testAWarnedSenderCannotBeMadeAFavorite() throws {
        let judgment = warnedAtVendor()
        var lists = TrustLists()
        XCTAssertNotNil(SenderOffers.favoriteRefusal("x@vendor.example", lists: lists, warnings: judgment.warnings(forEntry: "x@vendor.example")))
        XCTAssertNil(SenderOffers.favoriteRefusal("y@vendor.example", lists: lists, warnings: judgment.warnings(forEntry: "y@vendor.example")))
        try lists.favor("other.example")
        XCTAssertEqual(
            SenderOffers.favoriteRefusal("ana@other.example", lists: lists, warnings: []),
            SenderOffers.favoredByDomain
        )
        try lists.favor("ana@other.example")
        XCTAssertNil(SenderOffers.favoriteRefusal("ana@other.example", lists: lists, warnings: []))
        XCTAssertEqual(SenderOffers.favoriteRefusal("bo@else.example", lists: lists, warnings: nil), SenderOffers.notJudged)
    }
}
