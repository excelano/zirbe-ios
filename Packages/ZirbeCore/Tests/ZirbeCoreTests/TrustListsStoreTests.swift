// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import XCTest
import ZirbeTrust
@testable import ZirbeCore

@MainActor
final class TrustListsStoreTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suite = ""

    override func setUp() async throws {
        suite = "TrustListsStoreTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
    }

    private func bytes(_ entries: [String]) -> [[UInt8]] {
        entries.map { Array($0.utf8) }
    }

    func testOldFavoritesLoadUnchangedAndLoadingWritesNothing() {
        defaults.set("zeta.example\nmom@family.example\n\nnews.example", forKey: "settings.notifyFavorites")

        let store = TrustListsStore(defaults: defaults)

        XCTAssertEqual(bytes(store.lists.favorites), bytes(["zeta.example", "mom@family.example", "news.example"]))
        XCTAssertTrue(store.lists.knownSenders.isEmpty)
        XCTAssertTrue(store.lists.approvedSites.isEmpty)
        XCTAssertEqual(defaults.string(forKey: "settings.notifyFavorites"), "zeta.example\nmom@family.example\n\nnews.example")
        XCTAssertNil(defaults.object(forKey: "settings.trustLists"))
    }

    func testAnEmptyValueStartsEmpty() {
        let store = TrustListsStore(defaults: defaults)

        XCTAssertTrue(store.lists.knownSenders.isEmpty)
        XCTAssertTrue(store.lists.favorites.isEmpty)
        XCTAssertTrue(store.lists.approvedSites.isEmpty)
        XCTAssertNil(defaults.object(forKey: "settings.trustLists"))
        XCTAssertNil(defaults.object(forKey: "settings.notifyFavorites"))
        XCTAssertNil(defaults.object(forKey: "settings.trustLists.unreadable"))
    }

    func testARoundTripLosesNothing() throws {
        let store = TrustListsStore(defaults: defaults)
        try store.lists.know("pat@work.example")
        store.lists.acceptName(address: "kim@home.example", name: "Kim Müller")
        try store.lists.know("bank.example")
        try store.lists.favor("mom@family.example")
        try store.lists.favor("news.example")
        try store.lists.approve("https://docs.example.org/page")
        try store.lists.approve("bücher.example")

        let reloaded = TrustListsStore(defaults: defaults)

        XCTAssertEqual(reloaded.lists.knownSenders.map(\.entry), store.lists.knownSenders.map(\.entry))
        XCTAssertEqual(reloaded.lists.knownSenders.map { $0.name.map { Array($0.utf8) } }, store.lists.knownSenders.map { $0.name.map { Array($0.utf8) } })
        XCTAssertEqual(reloaded.lists.knownSenders.first { $0.entry == "kim@home.example" }?.name, "Kim Müller")
        XCTAssertEqual(bytes(reloaded.lists.favorites), bytes(store.lists.favorites))
        XCTAssertEqual(bytes(reloaded.lists.approvedSites), bytes(store.lists.approvedSites))
        XCTAssertEqual(reloaded.lists.knownSenders.count, 3)
        XCTAssertEqual(reloaded.lists.favorites.count, 2)
        XCTAssertEqual(reloaded.lists.approvedSites.count, 2)
    }

    func testFavoritesAreSavedOnlyUnderTheirOldKey() throws {
        let store = TrustListsStore(defaults: defaults)
        try store.lists.favor("mom@family.example")
        try store.lists.favor("news.example")
        try store.lists.know("pat@work.example")

        XCTAssertEqual(SenderList.entries(defaults.string(forKey: "settings.notifyFavorites") ?? ""), store.lists.favorites)
        let saved = try XCTUnwrap(defaults.string(forKey: "settings.trustLists"))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(saved.utf8)) as? [String: Any])
        XCTAssertNil(object["favorites"])
        XCTAssertNotNil(object["known_senders"])
        XCTAssertNotNil(object["approved_sites"])
    }

    func testAChangeToOneListLeavesTheOthersStoredValueAlone() throws {
        defaults.set("zeta.example\nalpha.example", forKey: "settings.notifyFavorites")

        let store = TrustListsStore(defaults: defaults)
        try store.lists.know("pat@work.example")

        XCTAssertEqual(defaults.string(forKey: "settings.notifyFavorites"), "zeta.example\nalpha.example")
    }

    func testAnUnreadableValueIsKeptAndNeverOverwrittenWithEmptyLists() throws {
        defaults.set("{\"known_senders\": [", forKey: "settings.trustLists")
        defaults.set("mom@family.example", forKey: "settings.notifyFavorites")

        let store = TrustListsStore(defaults: defaults)

        XCTAssertTrue(store.lists.knownSenders.isEmpty)
        XCTAssertTrue(store.lists.approvedSites.isEmpty)
        XCTAssertEqual(store.lists.favorites, ["mom@family.example"])
        XCTAssertEqual(defaults.string(forKey: "settings.trustLists"), "{\"known_senders\": [")
        XCTAssertEqual(defaults.string(forKey: "settings.trustLists.unreadable"), "{\"known_senders\": [")

        try store.lists.favor("news.example")
        XCTAssertEqual(defaults.string(forKey: "settings.trustLists"), "{\"known_senders\": [")

        try store.lists.know("pat@work.example")
        XCTAssertEqual(defaults.string(forKey: "settings.trustLists.unreadable"), "{\"known_senders\": [")
        XCTAssertEqual(TrustListsStore(defaults: defaults).lists.knownSenders.map(\.entry), ["pat@work.example"])
    }

    func testAValueOfTheWrongTypeIsKeptAsUnreadable() {
        defaults.set(42, forKey: "settings.trustLists")

        let store = TrustListsStore(defaults: defaults)

        XCTAssertTrue(store.lists.knownSenders.isEmpty)
        XCTAssertEqual(defaults.object(forKey: "settings.trustLists.unreadable") as? Int, 42)
        XCTAssertEqual(defaults.object(forKey: "settings.trustLists") as? Int, 42)
    }

    func testASecondUnreadableValueLeavesTheFirstCopyKept() {
        defaults.set("first [", forKey: "settings.trustLists")
        _ = TrustListsStore(defaults: defaults)
        defaults.set("second [", forKey: "settings.trustLists")

        _ = TrustListsStore(defaults: defaults)

        XCTAssertEqual(defaults.string(forKey: "settings.trustLists.unreadable"), "first [")
        XCTAssertEqual(defaults.string(forKey: "settings.trustLists"), "second [")
    }

    func testAValueStoredAsDataIsRead() {
        defaults.set(Data(#"{"known_senders":[{"entry":"pat@work.example","name":"Pat"}],"approved_sites":["example.org"]}"#.utf8), forKey: "settings.trustLists")

        let store = TrustListsStore(defaults: defaults)

        XCTAssertEqual(store.lists.knownSenders, [KnownSender(entry: "pat@work.example", name: "Pat")])
        XCTAssertEqual(store.lists.approvedSites, ["example.org"])
        XCTAssertNil(defaults.object(forKey: "settings.trustLists.unreadable"))
    }

    func testUnreadableDataIsKeptAsData() {
        let unreadable = Data([0xFF, 0x00, 0x7B])
        defaults.set(unreadable, forKey: "settings.trustLists")

        let store = TrustListsStore(defaults: defaults)

        XCTAssertTrue(store.lists.knownSenders.isEmpty)
        XCTAssertEqual(defaults.data(forKey: "settings.trustLists.unreadable"), unreadable)
        XCTAssertEqual(defaults.data(forKey: "settings.trustLists"), unreadable)
    }

    func testAddingAnEntryReportsWhatHappened() {
        let store = TrustListsStore(defaults: defaults)

        XCTAssertEqual(store.add("ana@vendor.example", to: .knownSenders), .added)
        XCTAssertEqual(store.add(" Ana@Vendor.example ", to: .knownSenders), .listed)
        XCTAssertEqual(store.add("vendor.example", to: .favorites), .added)
        XCTAssertEqual(store.add("@Vendor.example", to: .favorites), .listed)
        XCTAssertEqual(store.add("example.org", to: .approvedSites), .added)
        XCTAssertEqual(store.add("https://Example.org/path", to: .approvedSites), .listed)
        XCTAssertEqual(store.lists.knownSenders.count, 1)
        XCTAssertEqual(store.lists.favorites.count, 1)
        XCTAssertEqual(store.lists.approvedSites.count, 1)
    }

    func testAnEntryThatCannotBeReadIsUnreadable() {
        let store = TrustListsStore(defaults: defaults)

        XCTAssertEqual(store.add("ana vendor.example", to: .knownSenders), .unreadable)
        XCTAssertEqual(store.add("ana vendor.example", to: .favorites), .unreadable)
        XCTAssertEqual(store.add("not a site", to: .approvedSites), .unreadable)
        XCTAssertEqual(store.add("   ", to: .knownSenders), .unreadable)
        XCTAssertTrue(store.lists.knownSenders.isEmpty)
        XCTAssertTrue(store.lists.favorites.isEmpty)
        XCTAssertTrue(store.lists.approvedSites.isEmpty)
    }

    func testABroadEntryIsRefusedWithItsReason() {
        let store = TrustListsStore(defaults: defaults)

        XCTAssertEqual(store.add("gmail.com", to: .knownSenders), .refused(.freeMail))
        XCTAssertEqual(store.add("co.uk", to: .favorites), .refused(.publicSuffix))
        XCTAssertEqual(store.add("@@gmail.com", to: .favorites), .refused(.freeMail))
        XCTAssertEqual(store.add("@@gmail.com", to: .knownSenders), .refused(.freeMail))
        XCTAssertEqual(store.add("github.io", to: .approvedSites), .refused(.publicSuffix))
    }

    func testTheNoteTexts() {
        XCTAssertEqual(AddOutcome.listed.note(for: .knownSenders), "Already in the list.")
        XCTAssertEqual(AddOutcome.unreadable.note(for: .favorites), "Enter an address or a domain, with no spaces.")
        XCTAssertEqual(AddOutcome.unreadable.note(for: .knownSenders), "Enter an address or a domain, with no spaces.")
        XCTAssertEqual(AddOutcome.unreadable.note(for: .approvedSites), "Enter a site, such as example.com.")
        XCTAssertEqual(AddOutcome.refused(.freeMail).note(for: .knownSenders), Broad.freeMail.reason)
        XCTAssertNil(AddOutcome.added.note(for: .knownSenders))
        XCTAssertEqual(AddOutcome.unreadable.note(for: .imageSenders), "Enter an address or a domain, with no spaces.")
        XCTAssertEqual(AddOutcome.unreadable.note(for: .imageSites), "Enter a site, such as example.com.")
    }

    func testImageSendersKeepTheirOldKeyAndImageSitesHaveTheirOwn() {
        defaults.set("gmail.com\nshop.example", forKey: "settings.trustedImageSenders")

        let store = TrustListsStore(defaults: defaults)

        XCTAssertEqual(store.lists.imageSenders, ["gmail.com", "shop.example"])
        XCTAssertEqual(store.add("news@other.example", to: .imageSenders), .added)
        XCTAssertEqual(store.add("hotmail.com", to: .imageSenders), .refused(.freeMail))
        XCTAssertEqual(store.add("https://img.Photos.example/a.png", to: .imageSites), .added)
        XCTAssertEqual(store.add("cdn.photos.example", to: .imageSites), .listed)
        XCTAssertEqual(store.add("docs.google.com", to: .imageSites), .refused(.sharedHost))
        XCTAssertEqual(store.add("not a site", to: .imageSites), .unreadable)
        XCTAssertEqual(defaults.string(forKey: "settings.trustedImageSenders"), "gmail.com\nnews@other.example\nshop.example")
        XCTAssertEqual(defaults.string(forKey: "settings.imageSites"), "photos.example")
        XCTAssertEqual(TrustListsStore(defaults: defaults).lists, store.lists)
    }

    func testAnOfferFromTheMenuIsAddedToItsList() {
        let store = TrustListsStore(defaults: defaults)

        XCTAssertTrue(store.allow(.sender("news@shop.example")))
        XCTAssertTrue(store.allow(.sender("news@shop.example")))
        XCTAssertTrue(store.allow(.site("photos.example")))
        XCTAssertFalse(store.allow(.sender("gmail.com")))
        XCTAssertEqual(store.lists.imageSenders, ["news@shop.example"])
        XCTAssertEqual(store.lists.imageSites, ["photos.example"])
    }
}
