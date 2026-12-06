import XCTest
import ZirbeTrust
@testable import ZirbeCore

final class NewMailNotificationTests: XCTestCase {
    private let trust = Trust(lists: TrustLists(knownSenders: [KnownSender(entry: "p@x.com", name: "Pat Lee")]), book: [], accounts: [])

    private func item(
        thread: String? = "t1",
        name: String? = nil,
        address: String? = "p@x.com",
        subject: String? = "Hello"
    ) -> NewMailItem {
        NewMailItem(accountID: "me@x.com", threadID: thread, senderName: name, senderAddress: address, subject: subject)
    }

    func testEmptyIsNone() {
        XCTAssertEqual(NewMailNotification.plan(for: [], trust: trust), .none)
    }

    func testSingleArrivalIsOneBanner() {
        let plan = NewMailNotification.plan(for: [item(name: "Pat Lee", subject: "Lunch?")], trust: trust)
        XCTAssertEqual(plan, .items([
            NewMailNotification.Pending(accountID: "me@x.com", threadID: "t1", title: "Pat Lee", body: "Lunch?")
        ]))
    }

    func testAReactionBannerSaysReactedInsteadOfQuotingTheSubject() {
        let reaction = NewMailItem(
            accountID: "me@x.com", threadID: "t1", senderName: "Pat Lee", senderAddress: "p@x.com",
            subject: "Re: Lunch?", kinds: [.reactions], reaction: "\u{1F44D}"
        )
        XCTAssertEqual(NewMailNotification.plan(for: [reaction], trust: trust), .items([
            NewMailNotification.Pending(accountID: "me@x.com", threadID: "t1", title: "Pat Lee", body: "Reacted \u{1F44D}")
        ]))
    }

    func testAtCapIsPerMessage() {
        let items = [
            item(thread: "a", name: "A", address: "a@x.com", subject: "1"),
            item(thread: "b", name: "B", address: "b@x.com", subject: "2"),
            item(thread: "c", name: "C", address: "c@x.com", subject: "3"),
        ]
        guard case let .items(banners) = NewMailNotification.plan(for: items, trust: trust) else {
            return XCTFail("expected per-message banners at the cap")
        }
        XCTAssertEqual(banners.map(\.title), ["a@x.com", "b@x.com", "c@x.com"])
        XCTAssertEqual(banners.map(\.body), ["1", "2", "3"])
    }

    func testOverCapCollapsesToSummary() {
        let items = (1...4).map { item(thread: "t\($0)", subject: "s\($0)") }
        XCTAssertEqual(NewMailNotification.plan(for: items, trust: trust), .summary(count: 4))
    }

    func testNameFallsBackToAddressThenStandIn() {
        let noName = NewMailNotification.plan(for: [item(name: nil, address: "raw@x.com")], trust: trust)
        XCTAssertEqual(noName, .items([
            NewMailNotification.Pending(accountID: "me@x.com", threadID: "t1", title: "raw@x.com", body: "Hello")
        ]))

        let noSender = NewMailNotification.plan(for: [item(name: "  ", address: "")], trust: trust)
        XCTAssertEqual(noSender, .items([
            NewMailNotification.Pending(accountID: "me@x.com", threadID: "t1", title: "New message", body: "Hello")
        ]))
    }

    func testMissingSubjectGetsStandIn() {
        let plan = NewMailNotification.plan(for: [item(name: "Pat", subject: "   ")], trust: trust)
        XCTAssertEqual(plan, .items([
            NewMailNotification.Pending(accountID: "me@x.com", threadID: "t1", title: "Pat Lee", body: "(no subject)")
        ]))
    }

    private func arrivals(_ count: Int, muted: Int) -> [NewMailItem] {
        (0..<count).map { n in
            NewMailItem(accountID: "me@x.com", threadID: "t\(n)", senderName: "S\(n)", senderAddress: "p@x.com",
                        subject: "s\(n)", alert: n < muted ? .mute : .default)
        }
    }

    func testSummaryCountsOnlyMessagesThatPass() {
        guard case let .items(banners) = NewMailNotification.plan(for: arrivals(5, muted: 2), rules: NotificationRules(), trust: trust) else {
            return XCTFail("expected per-message banners for the three that pass")
        }
        XCTAssertEqual(banners.count, 3)
        XCTAssertEqual(NewMailNotification.plan(for: arrivals(6, muted: 1), rules: NotificationRules(), trust: trust), .summary(count: 5))
    }

    func testNothingPassingPlansNone() {
        XCTAssertEqual(NewMailNotification.plan(for: arrivals(3, muted: 3), rules: NotificationRules(), trust: trust), .none)
    }

    func testABannerFromOneOfTheUsersOwnAddressesIsTitledWithTheAccountsName() {
        let accounts = [TrustAccount(address: "dana@work.example", name: "Dana Reyes", aliases: ["dana@alias.example"])]
        let trust = Trust(lists: TrustLists(), book: [], accounts: accounts)
        let fromAlias = item(address: "Dana@Alias.example", subject: "Notes")
        XCTAssertEqual(NewMailNotification.plan(for: [fromAlias], trust: trust), .items([
            NewMailNotification.Pending(accountID: "me@x.com", threadID: "t1", title: "Dana Reyes", body: "Notes")
        ]))
    }

    func testOnlyKnownSendersAreBanneredWhenEveryKindIsLimitedToThem() {
        let rules = NotificationRules(who: Dictionary(uniqueKeysWithValues: MessageKind.allCases.map { ($0, NotifyWho.knownSenders) }))
        let arrivals = [item(thread: "a", address: "p@x.com", subject: "1"), item(thread: "b", address: "q@x.com", subject: "2")]
        XCTAssertEqual(NewMailNotification.plan(for: arrivals, rules: rules, trust: trust), .items([
            NewMailNotification.Pending(accountID: "me@x.com", threadID: "a", title: "Pat Lee", body: "1")
        ]))
    }

    func testNothingIsPlannedWithNotificationsOff() {
        XCTAssertEqual(NewMailNotification.plan(for: [item()], rules: NotificationRules(enabled: false), trust: trust), .none)
    }

    func testNoBannerForMailFromTheReceivingAccountsOwnAddress() {
        let trust = Trust(lists: TrustLists(), book: [], accounts: [
            TrustAccount(address: "me@x.com", name: "Me", aliases: ["me@alias.example"]),
        ])
        let own = NewMailItem(accountID: "me@x.com", threadID: "t1", senderName: nil, senderAddress: "me@alias.example",
                              subject: "Note to self", alert: .always)
        XCTAssertEqual(NewMailNotification.plan(for: [own], trust: trust), .none)
    }
}
