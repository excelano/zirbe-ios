// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import Foundation
import XCTest
@testable import ZirbeTrust

final class TrustListsTests: XCTestCase {
    private func decoded(_ json: String) throws -> TrustLists {
        try JSONDecoder().decode(TrustLists.self, from: Data(json.utf8))
    }

    private func refusal(_ change: () throws(Broad) -> Void) -> Broad? {
        do {
            try change()
            return nil
        } catch {
            return error
        }
    }

    func testAnEntryMatchesASenderOrADomainAndItsSubdomains() {
        let entries = ["news@example.com", "shop.example.org"]
        XCTAssertTrue(SenderEntries(entries).match("News@Example.com"))
        XCTAssertFalse(SenderEntries(entries).match("other@example.com"))
        XCTAssertTrue(SenderEntries(entries).match("deals@shop.example.org"))
        XCTAssertTrue(SenderEntries(entries).match(" a@mail.shop.example.org "))
        XCTAssertFalse(SenderEntries(entries).match("a@example.org"))
        XCTAssertFalse(SenderEntries(entries).match("a@badshop.example.org"))
    }

    func testALeadingAtSignNamesADomain() throws {
        var lists = TrustLists()
        try lists.favor(" @Family.example")
        XCTAssertEqual(lists.favorites, ["family.example"])
        XCTAssertTrue(lists.isFavorite("mom@family.example"))
        lists.unfavor("@family.example")
        XCTAssertTrue(lists.favorites.isEmpty)
    }

    func testAFavoriteWithALeadingAtCanBeRemoved() {
        var lists = TrustLists(favorites: ["@family.example", "family.example"])
        lists.unfavor("@family.example")
        XCTAssertEqual(lists.favorites, ["family.example"])
    }

    func testAKnownSenderWithALeadingAtCanBeRemoved() {
        var lists = TrustLists(knownSenders: [KnownSender(entry: "@vendor.example", name: nil)])
        lists.forget("@vendor.example")
        XCTAssertTrue(lists.knownSenders.isEmpty)

        lists = TrustLists(knownSenders: [
            KnownSender(entry: "@vendor.example", name: nil),
            KnownSender(entry: "vendor.example", name: nil),
        ])
        lists.forget("@vendor.example")
        XCTAssertEqual(lists.knownSenders.map(\.entry), ["vendor.example"])
    }

    func testOnlyAddressEntriesOfKnownSendersAndFavoritesNamePeople() {
        let lists = TrustLists(
            knownSenders: [
                KnownSender(entry: "Ana@Gmail.com", name: nil),
                KnownSender(entry: "example.org", name: nil),
                KnownSender(entry: "@example.net", name: nil),
            ],
            favorites: ["bob@example.org"]
        )
        XCTAssertEqual(lists.knownAddresses, ["ana@gmail.com", "bob@example.org"])
    }

    func testAFavoriteWithASpaceIsNotAdded() throws {
        var lists = TrustLists()
        try lists.favor("ana vendor.example")
        try lists.favor("   ")
        XCTAssertTrue(lists.favorites.isEmpty)
    }

    func testAnApprovedSiteIsFoundByTheHostItWasAddedAs() throws {
        var lists = TrustLists()
        try lists.approve("Example.org")
        XCTAssertTrue(lists.isApprovedEntry("https://example.org/path"))
        XCTAssertFalse(lists.isApprovedEntry("other.org"))
        XCTAssertFalse(lists.isApprovedEntry("not a site"))
    }

    func testAnEntryIsListedOnlyAsItself() throws {
        var lists = TrustLists()
        try lists.favor("family.example")
        try lists.know("Laura@Example.com")

        XCTAssertTrue(lists.isFavoriteEntry(" @Family.example "))
        XCTAssertFalse(lists.isFavoriteEntry("mom@family.example"))
        XCTAssertTrue(lists.isKnownEntry("laura@example.com"))
        XCTAssertFalse(lists.isKnownEntry("example.com"))

        lists.unfavor("FAMILY.example")
        lists.forget("laura@example.com")
        XCTAssertFalse(lists.isFavoriteEntry("family.example"))
        XCTAssertFalse(lists.isKnownEntry("laura@example.com"))
    }

    func testAKnownSenderIsKeptOnceHoweverItIsTyped() throws {
        var lists = TrustLists()
        XCTAssertNil(refusal { () throws(Broad) in try lists.know("@Amazon.com") })
        XCTAssertNil(refusal { () throws(Broad) in try lists.know(" amazon.com ") })
        XCTAssertNil(refusal { () throws(Broad) in try lists.know("Laura@Example.com") })
        XCTAssertNil(refusal { () throws(Broad) in try lists.know("not a sender") })
        try lists.know(" laura@example.com\tbob@example.com ")
        XCTAssertEqual(lists.knownSenders, [
            KnownSender(entry: "amazon.com", name: nil),
            KnownSender(entry: "laura@example.com", name: nil),
        ])
        lists.forget("@AMAZON.COM")
        XCTAssertEqual(lists.knownSenders.count, 1)
    }

    func testANameIsAcceptedForAnAddressAndNeverForADomain() throws {
        var lists = TrustLists()
        lists.acceptName(address: "Laura@Example.com", name: "  Laura Anderson ")
        lists.acceptName(address: "laura@example.com", name: "Laura A.")
        try lists.know("amazon.com")
        lists.acceptName(address: "amazon.com", name: "Amazon")
        XCTAssertEqual(lists.knownSenders, [
            KnownSender(entry: "amazon.com", name: nil),
            KnownSender(entry: "laura@example.com", name: "Laura A."),
        ])
        lists.acceptName(address: "laura@example.com", name: "   ")
        XCTAssertEqual(lists.knownSenders.map(\.name), [nil, nil])
    }

    func testASiteIsKeptAsItsHost() throws {
        var lists = TrustLists()
        try lists.approve("https://www.Amazon.com/gp/orders?x=1")
        for site in ["Example.org/path", "example.org.", "not a site", "", "https://"] {
            XCTAssertNil(refusal { () throws(Broad) in try lists.approve(site) }, site)
        }
        XCTAssertEqual(lists.approvedSites, ["example.org", "www.amazon.com"])
        lists.disapprove("WWW.amazon.com")
        XCTAssertEqual(lists.approvedSites, ["example.org"])
    }

    func testASiteTypedWithoutASchemeIsKeptAsItsPlainHost() {
        var lists = TrustLists()
        for site in ["example.com:8080", "example.com?x=1", "Example.com#top", "amazon.com@evil.com", "b\u{00FC}cher.de"] {
            XCTAssertNil(refusal { () throws(Broad) in try lists.approve(site) }, site)
        }
        XCTAssertEqual(lists.approvedSites, ["evil.com", "example.com", "xn--bcher-kva.de"])
        lists.disapprove("xn--bcher-kva.de")
        XCTAssertEqual(lists.approvedSites, ["evil.com", "example.com"])
    }

    func testASiteWithASharedPartIsRefusedAndAHostBesideThatPartIsKept() {
        var lists = TrustLists()
        XCTAssertEqual(refusal { () throws(Broad) in try lists.approve("google.com") }, .sharedPart)
        XCTAssertEqual(refusal { () throws(Broad) in try lists.approve("https://sites.google.com/view/x") }, .sharedHost)
        XCTAssertNil(refusal { () throws(Broad) in try lists.approve("https://www.google.com/maps") })
        XCTAssertEqual(lists.approvedSites, ["www.google.com"])
        XCTAssertEqual(lists.approvedEntries, ["www.google.com"])
    }

    func testAnApprovedSiteIsRemovedByItsStoredText() throws {
        var lists = try decoded(#"{"approved_sites": ["odd entry", "example.org"]}"#)
        lists.disapprove("odd entry")
        XCTAssertEqual(lists.approvedSites, ["example.org"])
    }

    func testAnEntryThatWouldTrustEveryoneIsRefused() {
        var lists = TrustLists()
        XCTAssertEqual(refusal { () throws(Broad) in try lists.know("@gmail.com") }, .freeMail)
        XCTAssertEqual(refusal { () throws(Broad) in try lists.know("com") }, .publicSuffix)
        XCTAssertTrue(lists.knownSenders.isEmpty)
        XCTAssertEqual(refusal { () throws(Broad) in try lists.approve("github.io") }, .publicSuffix)
        XCTAssertTrue(lists.approvedSites.isEmpty)
        lists.acceptName(address: "gmail.com", name: "Gmail")
        XCTAssertTrue(lists.knownSenders.isEmpty)
        XCTAssertNil(refusal { () throws(Broad) in try lists.know("ana@gmail.com") })
        XCTAssertNil(refusal { () throws(Broad) in try lists.approve("alice.github.io") })
    }

    func testAStoredEntryThatIsTooBroadIsIgnored() throws {
        let lists = try decoded(
            #"{"known_senders":[{"entry":"com"},{"entry":"gmail.com"},{"entry":"ana@gmail.com"}],"favorites":["co.uk"]}"#
        )
        let known = lists.knownEntries
        XCTAssertFalse(SenderEntries(known).match("x@example.com"))
        XCTAssertFalse(SenderEntries(known).match("x@example.co.uk"))
        XCTAssertFalse(SenderEntries(known).match("bob@gmail.com"))
        XCTAssertTrue(SenderEntries(known).match("Ana@gmail.com"))
    }

    func testAFavoriteTooBroadToTrustIsRefusedWithItsReason() {
        var lists = TrustLists()
        XCTAssertEqual(refusal { () throws(Broad) in try lists.favor("gmail.com") }, .freeMail)
        XCTAssertEqual(refusal { () throws(Broad) in try lists.favor("@co.uk") }, .publicSuffix)
        XCTAssertTrue(lists.favorites.isEmpty)
        XCTAssertNil(refusal { () throws(Broad) in try lists.favor("ana@gmail.com") })
        XCTAssertEqual(lists.favorites, ["ana@gmail.com"])
    }

    func testAStoredFavoriteThatIsTooBroadIsNotAFavorite() throws {
        let lists = try decoded(#"{"favorites":["gmail.com","com","family.example"]}"#)
        XCTAssertFalse(lists.isFavorite("bob@gmail.com"))
        XCTAssertFalse(lists.isFavorite("x@example.com"))
        XCTAssertTrue(lists.isFavorite("mom@family.example"))
    }

    func testTheTrustListsRoundTripAndOldValuesLoadWithoutThem() throws {
        var lists = TrustLists()
        lists.acceptName(address: "laura@example.com", name: "Laura Anderson")
        try lists.approve("example.org")
        let text = try JSONEncoder().encode(lists)
        XCTAssertEqual(try JSONDecoder().decode(TrustLists.self, from: text), lists)
        let old = try decoded(#"{"favorites": ["family.example"]}"#)
        XCTAssertEqual(old.favorites, ["family.example"])
        XCTAssertTrue(old.knownSenders.isEmpty)
        XCTAssertTrue(old.approvedSites.isEmpty)
        XCTAssertEqual(try decoded("{}"), TrustLists())
    }

    func testAStoredSharedHostApprovesNothing() throws {
        let lists = try decoded(#"{"approved_sites": ["docs.google.com", "example.org", "github.io", "mailchi.mp"]}"#)
        XCTAssertEqual(lists.approvedEntries, ["example.org"])
    }

    func testASharedHostIsRefusedWhenApproved() {
        var lists = TrustLists()
        XCTAssertEqual(refusal { () throws(Broad) in try lists.approve("https://docs.google.com/forms/x") }, .sharedHost)
        XCTAssertTrue(lists.approvedSites.isEmpty)
    }

    func testEntriesAreSortedByTheirBytesAndKeptApartScalarByScalar() throws {
        var lists = TrustLists()
        try lists.know("zed@example.com")
        try lists.know("\u{00E9}mile@example.com")
        try lists.know("e\u{0301}mile@example.com")
        try lists.know("Zoe@example.com")
        XCTAssertEqual(lists.knownSenders.map { Array($0.entry.utf8) }, [
            Array("e\u{0301}mile@example.com".utf8),
            Array("zed@example.com".utf8),
            Array("zoe@example.com".utf8),
            Array("\u{00E9}mile@example.com".utf8),
        ])
        lists.forget("e\u{0301}mile@example.com")
        XCTAssertEqual(lists.knownSenders.map { Array($0.entry.utf8) }, [
            Array("zed@example.com".utf8),
            Array("zoe@example.com".utf8),
            Array("\u{00E9}mile@example.com".utf8),
        ])
        XCTAssertNotEqual(KnownSender(entry: "\u{00E9}@x", name: nil), KnownSender(entry: "e\u{0301}@x", name: nil))
    }

    func testAnEntryIsTrimmedAndLowercasedAsTheDesktopDoes() throws {
        var lists = TrustLists()
        try lists.know("\u{2003}\u{0130}STANBUL@EXAMPLE.COM\u{3000}")
        XCTAssertEqual(lists.knownSenders.map(\.entry), ["i\u{0307}stanbul@example.com"])
        try lists.know("a@example.com\u{00A0}b@example.com")
        XCTAssertEqual(lists.knownSenders.count, 1)
    }
}

extension Runners {
    static let sites: Runner = { testCase, check in
        let sites = Sites(approved: try testCase.strings("approved"), vouched: try testCase.optionalString("vouched"))
        check.equal("approves", sites.approves(try testCase.string("host")))
    }
}
