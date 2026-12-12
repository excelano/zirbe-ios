import XCTest
import ZirbeTrust
@testable import ZirbeCore

final class NotificationRulesTests: XCTestCase {
    private let nobody = Trust(lists: TrustLists(), book: [], accounts: [])

    private func item(_ address: String?, _ kinds: Set<MessageKind>, alert: ConversationAlert = .default) -> NewMailItem {
        NewMailItem(accountID: "me@example.com", threadID: "t", senderName: nil, senderAddress: address,
                    subject: "Hello", kinds: kinds, alert: alert)
    }

    private func trust(known: [String] = [], favorites: [String] = [], book: [String] = []) throws -> Trust {
        var lists = TrustLists(favorites: favorites)
        for entry in known {
            try lists.know(entry)
        }
        return Trust(lists: lists, book: book.map { (address: $0, name: nil) }, accounts: [])
    }

    func testDefaultsNotifyForEverything() {
        let rules = NotificationRules()
        for kind in MessageKind.allCases {
            XCTAssertTrue(rules.notifies(item(nil, [kind]), by: nobody))
        }
    }

    func testTextFromFavoritesAndAllAudio() throws {
        let rules = NotificationRules(who: [.plainText: .favorites, .formattedText: .favorites])
        let trust = try trust(favorites: ["family.example"])
        XCTAssertTrue(rules.notifies(item("mom@family.example", [.plainText]), by: trust))
        XCTAssertFalse(rules.notifies(item("boss@work.example", [.plainText]), by: trust))
        XCTAssertTrue(rules.notifies(item("boss@work.example", [.plainText, .audio]), by: trust))
    }

    func testKnownSendersNotifyForKnownAddressesOnly() throws {
        let rules = NotificationRules(who: [.plainText: .knownSenders])
        let trust = try trust(known: ["a@x.example"])
        XCTAssertTrue(rules.notifies(item("A@x.example", [.plainText]), by: trust))
        XCTAssertFalse(rules.notifies(item("b@x.example", [.plainText]), by: trust))
    }

    func testFavoritesAndTheAddressBookAreKnownSenders() throws {
        let rules = NotificationRules(who: [.plainText: .knownSenders])
        let trust = try trust(favorites: ["family.example"], book: ["ben@example.net"])
        XCTAssertTrue(rules.notifies(item("mom@family.example", [.plainText]), by: trust))
        XCTAssertTrue(rules.notifies(item("ben@example.net", [.plainText]), by: trust))
        XCTAssertFalse(rules.notifies(item("cy@example.net", [.plainText]), by: trust))
    }

    func testAKnownSenderIsNotAFavorite() throws {
        let rules = NotificationRules(who: [.plainText: .favorites])
        let trust = try trust(known: ["a@x.example"], book: ["ben@example.net"])
        XCTAssertFalse(rules.notifies(item("a@x.example", [.plainText]), by: trust))
        XCTAssertFalse(rules.notifies(item("ben@example.net", [.plainText]), by: trust))
    }

    func testASenderNotYetJudgedIsNotKnown() throws {
        let rules = NotificationRules(who: [.plainText: .knownSenders])
        let beforeTheBookIsRead = try trust()
        let afterward = try trust(book: ["ben@example.net"])
        XCTAssertFalse(rules.notifies(item("ben@example.net", [.plainText]), by: beforeTheBookIsRead))
        XCTAssertTrue(rules.notifies(item("ben@example.net", [.plainText]), by: afterward))
    }

    func testAConversationTheUserWroteInDoesNotMakeItsSenderKnown() throws {
        let rules = NotificationRules(who: [.plainText: .knownSenders])
        let account = TrustAccount(address: "me@example.com", name: "Sam")
        let sent = TrustMessage(from: TrustPerson(address: "me@example.com", name: nil),
                                to: [TrustPerson(address: "b@x.example", name: nil)], subject: "Hi", date: 1, inSent: true)
        let reply = TrustMessage(from: TrustPerson(address: "b@x.example", name: nil),
                                 to: [TrustPerson(address: "me@example.com", name: nil)], subject: "Re: Hi", date: 2)
        let trust = Trust(lists: TrustLists(), book: [], accounts: [account])
        let judged = trust.judge([TrustConversation(id: "t", members: [], messages: [sent, reply])])
        XCTAssertEqual(judged.conversations.first?.known, true)
        XCTAssertFalse(rules.notifies(item("b@x.example", [.plainText]), by: trust))
    }

    func testAMessageWithNoSenderAddressIsAllowedOnlyByEveryone() throws {
        let trust = try trust(known: ["family.example"], favorites: ["family.example"])
        for who in NotifyWho.allCases {
            let rules = NotificationRules(who: [.plainText: who])
            XCTAssertEqual(rules.notifies(item(nil, [.plainText]), by: trust), who == .everyone, "\(who)")
        }
    }

    func testALikelyJunkConversationNeverNotifiesNotEvenAlways() throws {
        let rules = NotificationRules()
        let trust = try trust(favorites: ["mom@family.example"])
        var junk = item("mom@family.example", [.plainText], alert: .always)
        junk.likelyJunk = true
        XCTAssertFalse(rules.notifies(junk, by: trust))
        XCTAssertEqual(NewMailNotification.plan(for: [junk], rules: rules, trust: trust), .none)
    }

    func testTheBadgeLeavesOutLikelyJunk() {
        var junk = item("a@x.example", [.plainText])
        junk.likelyJunk = true
        let unread = [item("b@x.example", [.plainText]), junk, item("c@x.example", [.plainText])]
        XCTAssertEqual(NotificationRules().badge(unread, by: nobody), 2)
    }

    func testMuteBeatsAFavorite() throws {
        let rules = NotificationRules()
        let trust = try trust(favorites: ["mom@family.example"])
        XCTAssertFalse(rules.notifies(item("mom@family.example", [.plainText], alert: .mute), by: trust))
    }

    func testAlwaysBeatsNobody() {
        let rules = NotificationRules(who: Dictionary(uniqueKeysWithValues: MessageKind.allCases.map { ($0, NotifyWho.nobody) }))
        XCTAssertFalse(rules.notifies(item(nil, [.plainText]), by: nobody))
        XCTAssertTrue(rules.notifies(item(nil, [.plainText], alert: .always), by: nobody))
    }

    func testWithNotificationsOffNothingNotifiesNotEvenAlways() {
        let rules = NotificationRules(enabled: false)
        XCTAssertFalse(rules.notifies(item("a@x.example", [.plainText]), by: nobody))
        XCTAssertFalse(rules.notifies(item("a@x.example", [.plainText], alert: .always), by: nobody))
    }

    func testMissingAddressIsNotAFavorite() throws {
        let rules = NotificationRules(who: [.plainText: .favorites])
        XCTAssertFalse(rules.notifies(item(nil, [.plainText]), by: try trust(favorites: ["family.example"])))
    }

    func testAStoredFavoriteTooBroadIsNotAFavoriteAndNotKnown() throws {
        let trust = try trust(favorites: ["gmail.com", "com", "family.example"])
        for who in [NotifyWho.favorites, .knownSenders] {
            let rules = NotificationRules(who: [.plainText: who])
            XCTAssertFalse(rules.notifies(item("bob@gmail.com", [.plainText]), by: trust), "\(who)")
            XCTAssertFalse(rules.notifies(item("x@example.com", [.plainText]), by: trust), "\(who)")
            XCTAssertTrue(rules.notifies(item("mom@family.example", [.plainText]), by: trust), "\(who)")
        }
    }

    func testTheChoicesRunFromWidestToNarrowestWithTheDesktopsWords() {
        XCTAssertEqual(NotifyWho.allCases, [.everyone, .knownSenders, .favorites, .nobody])
        XCTAssertEqual(NotifyWho.allCases.map(\.label), ["Everyone", "Known senders", "Favorites", "Nobody"])
    }

    func testEveryStoredChoiceStillReadsAsItself() {
        XCTAssertEqual(NotifyWho(rawValue: "everyone"), .everyone)
        XCTAssertEqual(NotifyWho(rawValue: "favorites"), .favorites)
        XCTAssertEqual(NotifyWho(rawValue: "nobody"), .nobody)
        XCTAssertEqual(NotifyWho(rawValue: NotifyWho.knownSenders.rawValue), .knownSenders)
        XCTAssertNil(NotifyWho(rawValue: "sometimes"))
    }

    func testRulesReadFromSettingsKeepOldChoicesAndDropUnknownOnes() throws {
        let suite = "NotificationRulesTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("favorites", forKey: NotificationRules.whoKey(.plainText))
        defaults.set("nobody", forKey: NotificationRules.whoKey(.audio))
        defaults.set("knownSenders", forKey: NotificationRules.whoKey(.pictures))
        defaults.set("sometimes", forKey: NotificationRules.whoKey(.video))

        let rules = NotificationRules(defaults: defaults)

        XCTAssertTrue(rules.enabled)
        XCTAssertEqual(rules.who, [.plainText: .favorites, .audio: .nobody, .pictures: .knownSenders])
        defaults.set(false, forKey: NotificationRules.enabledKey)
        XCTAssertFalse(NotificationRules(defaults: defaults).enabled)
    }

    func testTheBadgeCountsUnreadInboxMailThatWouldNotify() {
        let rules = NotificationRules(who: [.newsletters: .nobody])
        let unread = [
            item("a@x.example", [.plainText]),
            item("list@x.example", [.newsletters]),
            item("b@x.example", [.plainText], alert: .mute),
            item("c@x.example", [.newsletters], alert: .always),
        ]
        XCTAssertEqual(rules.badge(unread, by: nobody), 2)
    }

    func testTheBadgeCountsOnlyKnownSendersWhenAKindIsLimitedToThem() throws {
        let rules = NotificationRules(who: [.plainText: .knownSenders])
        let unread = [item("a@x.example", [.plainText]), item("b@x.example", [.plainText])]
        XCTAssertEqual(rules.badge(unread, by: try trust(known: ["a@x.example"])), 1)
    }

    func testTheBadgeLeavesOutARefusedFavorite() throws {
        let rules = NotificationRules(who: [.plainText: .favorites])
        let unread = [item("bob@gmail.com", [.plainText]), item("mom@family.example", [.plainText])]
        XCTAssertEqual(rules.badge(unread, by: try trust(favorites: ["gmail.com", "family.example"])), 1)
    }

    func testMailFromTheReceivingAccountsOwnAddressesNeverNotifies() {
        let trust = Trust(lists: TrustLists(), book: [], accounts: [
            TrustAccount(address: "me@work.example", name: "Sam Work", aliases: ["sam@alias.example"]),
            TrustAccount(address: "sam@home.example", name: "Sam Home"),
        ])
        func from(_ address: String, alert: ConversationAlert = .default) -> NewMailItem {
            NewMailItem(accountID: "work", accountAddress: "me@work.example", threadID: "t", senderName: nil,
                        senderAddress: address, subject: "Hello", kinds: [.plainText], alert: alert)
        }
        let rules = NotificationRules()
        XCTAssertFalse(rules.notifies(from("Me@Work.example"), by: trust))
        XCTAssertFalse(rules.notifies(from("sam@alias.example", alert: .always), by: trust))
        XCTAssertTrue(rules.notifies(from("sam@home.example"), by: trust))
        XCTAssertEqual(rules.badge([from("me@work.example"), from("sam@alias.example"), from("sam@home.example")], by: trust), 1)
    }

    func testTheBadgeIsEmptyWithNotificationsOff() {
        let rules = NotificationRules(enabled: false)
        XCTAssertEqual(rules.badge([item("a@x.example", [.plainText], alert: .always)], by: nobody), 0)
    }
}
