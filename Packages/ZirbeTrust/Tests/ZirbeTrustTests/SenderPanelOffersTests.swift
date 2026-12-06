// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import XCTest
@testable import ZirbeTrust

private let address = "ana@vendor.example"
private let accounts = [TrustAccount(address: "me@example.com", name: "Sam Rivera")]
private let brand = SenderWarning.brand(brand: "DocuSign", domain: "vendor.example")

private func trust(known: Bool = false, accepted: String? = nil, book: String? = nil) throws -> Trust {
    var lists = TrustLists()
    if known {
        try lists.know(address)
    }
    if let accepted {
        lists.acceptName(address: address, name: accepted)
    }
    let people = book.map { [(address: address, name: Optional($0))] } ?? []
    return Trust(lists: lists, book: people, accounts: accounts)
}

private func offers(
    _ claimed: String?,
    warnings: [SenderWarning]? = [],
    own: Bool = false,
    clears: [SenderWarning] = [],
    trust: Trust
) -> SenderPanelOffers {
    SenderPanelOffers(claimed: claimed, address: address, warnings: warnings, own: own, clears: clears, trust: trust)
}

final class SenderPanelOffersTests: XCTestCase {
    func testAnUnknownSenderWithACleanNameOffersBoth() throws {
        let found = offers("Ana Lopez", trust: try trust())
        XCTAssertTrue(found.acceptsName)
        XCTAssertTrue(found.addsToKnown)
        XCTAssertFalse(found.asksFirst)
    }

    func testAWarningOnMailFromTheAddressWithholdsAcceptNameAndAsksBeforeAdding() throws {
        let found = offers("DocuSign", warnings: [brand], clears: [brand], trust: try trust())
        XCTAssertFalse(found.acceptsName)
        XCTAssertTrue(found.addsToKnown)
        XCTAssertTrue(found.asksFirst)
        XCTAssertEqual(found.clears, [brand])
    }

    func testNoNameGivenWithholdsAcceptName() throws {
        let trust = try trust()
        for claimed in [nil, "  ", ""] {
            let found = offers(claimed, trust: trust)
            XCTAssertNil(found.name)
            XCTAssertFalse(found.acceptsName)
            XCTAssertTrue(found.addsToKnown)
        }
    }

    func testTheClaimedNameIsTrimmed() throws {
        XCTAssertEqual(offers("  Ana Lopez \n", trust: try trust()).name, "Ana Lopez")
    }

    func testAKnownSenderIsNotOfferedToKnownSenders() throws {
        let found = offers("Ana Lopez", trust: try trust(known: true))
        XCTAssertTrue(found.acceptsName)
        XCTAssertFalse(found.addsToKnown)
    }

    func testAnAddressInTheAddressBookIsNotOfferedToKnownSenders() throws {
        let found = offers("Ana Lopez", trust: try trust(book: "Ana L."))
        XCTAssertTrue(found.acceptsName)
        XCTAssertFalse(found.addsToKnown)
    }

    func testAKnownSenderIsNotOfferedANameThatIsItselfAWarning() throws {
        let known = try trust(known: true)
        let addressInName = offers("notices@glenmoor-pay.example", trust: known)
        XCTAssertFalse(addressInName.acceptsName)
        XCTAssertFalse(addressInName.addsToKnown)
        XCTAssertFalse(offers("DocuSign Billing", trust: known).acceptsName)
    }

    func testAnAddressInTheNameAtTheSendersOwnDomainCanBeAccepted() throws {
        XCTAssertTrue(offers("billing@vendor.example", trust: try trust()).acceptsName)
    }

    func testTheNameAlreadyAcceptedIsNotOfferedAgain() throws {
        XCTAssertFalse(offers(" Ana Lopez ", trust: try trust(accepted: "Ana Lopez")).acceptsName)
        XCTAssertTrue(offers(" Ana Lopez ", trust: try trust(accepted: "Ana L.")).acceptsName)
    }

    func testTheAddressBooksNameIsTheNameAlreadyShown() throws {
        XCTAssertFalse(offers("Ana Lopez", trust: try trust(book: "Ana Lopez")).acceptsName)
    }

    func testANameIsTheSameOnlyScalarForScalar() throws {
        let decomposed = offers("Jose\u{301}", trust: try trust(accepted: "Jos\u{E9}"))
        XCTAssertTrue(decomposed.acceptsName)
    }

    func testANameWithInvisibleCharactersIsNeverAcceptedEvenOnceKnown() throws {
        let unknown = offers("Ana\u{200B} Lopez", warnings: [SenderWarning.invisible], clears: [SenderWarning.invisible], trust: try trust())
        XCTAssertFalse(unknown.acceptsName)
        XCTAssertTrue(unknown.addsToKnown)
        let known = offers("Ana\u{200B} Lopez", trust: try trust(known: true))
        XCTAssertFalse(known.acceptsName)
        XCTAssertFalse(known.addsToKnown)
    }

    func testAMessageNotJudgedOffersNothingButKeepsItsName() throws {
        let found = offers("Ana Lopez", warnings: nil, trust: try trust())
        XCTAssertEqual(found.name, "Ana Lopez")
        XCTAssertFalse(found.acceptsName)
        XCTAssertFalse(found.addsToKnown)
    }

    func testTheUsersOwnMailOffersNothing() throws {
        let found = offers("Ana Lopez", own: true, trust: try trust())
        XCTAssertFalse(found.acceptsName)
        XCTAssertFalse(found.addsToKnown)
    }

    func testACleanMessageFromAWarnedAddressOffersNoNameAndAsksBeforeAdding() throws {
        var signing = TrustMessage(from: TrustPerson(address: address, name: "DocuSign"), to: [TrustPerson(address: "me@example.com")], subject: "Sign this", date: 1)
        signing.rowID = "1"
        var greeting = TrustMessage(from: TrustPerson(address: address, name: "Ana"), to: [TrustPerson(address: "me@example.com")], subject: "Hello", date: 2)
        greeting.rowID = "2"
        let trust = try trust()
        let judgment = trust.judge([
            TrustConversation(id: "<a@x>", members: [], messages: [signing]),
            TrustConversation(id: "<b@x>", members: [], messages: [greeting]),
        ])
        let judged = judgment.conversations[1].messages[0]
        XCTAssertTrue(judged.warnings.isEmpty)
        let clears = judgment.warnings(forEntry: address)
        XCTAssertEqual(clears, [brand])
        let found = offers("Ana", warnings: judged.warnings, clears: clears, trust: trust)
        XCTAssertFalse(found.acceptsName)
        XCTAssertTrue(found.addsToKnown)
        XCTAssertTrue(found.asksFirst)
        XCTAssertFalse(offers("Ana", warnings: judged.warnings, clears: [], trust: trust).asksFirst)
    }
}
