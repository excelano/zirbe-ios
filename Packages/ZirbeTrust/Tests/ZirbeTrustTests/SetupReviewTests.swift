// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import XCTest
@testable import ZirbeTrust

private let accounts = [TrustAccount(address: "me@example.com", name: "Sam Rivera")]

private func received(
    _ id: Int, _ address: String, name: String? = nil, seen: Bool = false, receipt: Receipt? = nil
) -> TrustMessage {
    TrustMessage(
        id: "m\(id)", from: TrustPerson(address: address, name: name), to: [TrustPerson(address: "me@example.com")],
        subject: "News \(id)", date: Double(id), account: "me@example.com", inInbox: true, receipt: receipt, seen: seen
    )
}

private func sent(_ id: Int, _ to: [(String?, String)], subject: String = "Note", receipt: Receipt? = nil) -> TrustMessage {
    TrustMessage(
        id: "m\(id)", from: TrustPerson(address: "me@example.com"), to: to.map { TrustPerson(address: $0.1, name: $0.0) },
        subject: subject, date: Double(id), inSent: true, account: "me@example.com", receipt: receipt
    )
}

private func review(_ messages: [TrustMessage], lists: TrustLists = TrustLists()) -> SetupReview {
    let conversations = messages.map { TrustConversation(id: $0.id ?? "", members: [], messages: [$0]) }
    let trust = Trust(lists: lists, book: [], accounts: accounts)
    return SetupReview(conversations, judgment: trust.judge(conversations), trust: trust, accounts: accounts)
}

final class SetupReviewTests: XCTestCase {
    func testPeopleAreThoseWrittenToMostWrittenFirst() {
        let found = review([
            sent(1, [("Ben", "ben@example.org")]),
            sent(2, [("Ana", "ana@example.org"), (nil, "me@example.com")]),
            sent(3, [(nil, "ANA@example.org")]),
            received(4, "stranger@example.org", name: "Stranger", seen: true),
        ])
        XCTAssertEqual(found.people, [
            .init(isOn: true, address: "ana@example.org", name: "Ana"),
            .init(isOn: true, address: "ben@example.org", name: "Ben"),
        ])
    }

    func testANameIsTheNewestTheUserWroteNeverTheSenders() {
        let found = review([
            sent(1, [("Ana", "ana@example.org")]),
            sent(2, [("Ana Bell", "ana@example.org")]),
            received(3, "ana@example.org", name: "Your Bank", seen: true),
            received(4, "ben@example.org", name: "Nameless", seen: true),
            sent(5, [(nil, "ben@example.org")]),
        ])
        XCTAssertEqual(found.people.first { $0.address == "ana@example.org" }?.name, "Ana Bell")
        XCTAssertEqual(found.people.map(\.address).sorted(), ["ana@example.org", "ben@example.org"])
        XCTAssertNil(found.people.first { $0.address == "ben@example.org" }?.name)
    }

    func testANameThatWouldEarnAWarningIsLeftOut() {
        let found = review([sent(1, [("PayPal", "pay@example.org")])])
        XCTAssertEqual(found.people, [.init(isOn: true, address: "pay@example.org", name: nil)])
    }

    func testKnownPeopleAndUnsubscribeRequestsAreLeftOut() throws {
        var lists = TrustLists()
        try lists.know("ana@example.org")
        let messages = [
            sent(1, [("Ana", "ana@example.org")]),
            sent(2, [(nil, "leave@news.example")], subject: "Unsubscribe"),
        ]
        XCTAssertEqual(review(messages, lists: lists).people, [])
    }

    func testAMailingListsPostingAddressIsLeftOut() {
        var post = received(1, "ana@example.org", seen: true)
        post.mailingList = TrustMailingList(id: "club", name: "Club", post: "club@lists.example")
        XCTAssertEqual(review([post, sent(2, [(nil, "club@lists.example")])]).people, [])
    }

    func testOrganizationsAreCheckedOnlyWhenOpenedAndWithoutAWarning() {
        var messages = [received(60, "once@once.example", seen: true)]
        for index in 0..<5 {
            messages.append(received(10 + index, "news@mail.shop.example", name: "Shop", seen: true))
            messages.append(received(20 + index, "loud@loud.example"))
            messages.append(received(30 + index, "rare@rare.example", seen: index < 2))
            messages.append(received(40 + index, "pay@pretend.example", name: "PayPal", seen: true))
            messages.append(received(50 + index, "pal@gmail.com", seen: true))
        }
        XCTAssertEqual(review(messages).organizations, [
            .init(isOn: false, domain: "loud.example", messages: 5, addresses: 1, note: "You have opened none of these"),
            .init(isOn: false, domain: "pretend.example", messages: 5, addresses: 1, note: "Some of its mail has a warning"),
            .init(isOn: false, domain: "rare.example", messages: 5, addresses: 1, note: "You have opened few of these"),
            .init(isOn: true, domain: "shop.example", messages: 5, addresses: 1, note: nil),
        ])
    }

    func testLikelySpamStartsUncheckedAndSaysWhy() {
        let found = review([received(1, "pay@pretend.example", name: "PayPal"), received(2, "ana@example.org")])
        XCTAssertEqual(found.spam.count, 1)
        XCTAssertEqual(found.spam.first?.isOn, false)
        XCTAssertEqual(found.spam.first?.blocks, true)
        XCTAssertEqual(found.spam.first?.sender, "pay@pretend.example")
        XCTAssertEqual(found.spam.first?.reasons.first?.contains("PayPal"), true)
        XCTAssertEqual(found.choices, .init())
    }

    func testMailForgingAKnownOrOwnAddressIsJunkedWithoutBlockingIt() throws {
        var lists = TrustLists()
        try lists.know("boss@example.com")
        var found = review([
            sent(1, [(nil, "ana@example.org")], receipt: .authenticated),
            received(2, "boss@example.com", receipt: .unauthenticated),
            received(3, "me@example.com", receipt: .unauthenticated),
        ], lists: lists)
        for index in found.spam.indices { found.spam[index].isOn = true }
        XCTAssertEqual(found.choices.junk.count, 2)
        XCTAssertTrue(found.choices.junk.allSatisfy { $0.block == nil })
    }

    func testTheSummaryCountsWhatFinishWillDo() {
        var found = review([
            sent(1, [("Ana", "ana@example.org")]),
            sent(2, [(nil, "ben@example.org")]),
            received(3, "pay@pretend.example", name: "PayPal"),
            received(4, "pay@pretend.example", name: "PayPal"),
        ])
        for index in found.spam.indices { found.spam[index].isOn = true }
        XCTAssertEqual(found.choices.summary, [
            "2 people added to Known senders, 1 with a name",
            "2 conversations moved to Junk, and 1 sender blocked",
        ])
    }

    func testChoicesJoinTheLists() {
        var lists = TrustLists()
        SetupReview.Choices(
            people: [KnownSender(entry: "ana@example.org", name: "Ana"), KnownSender(entry: "ben@example.org", name: nil)],
            domains: ["shop.example"]
        ).apply(to: &lists)
        XCTAssertEqual(lists.knownSenders, [
            KnownSender(entry: "ana@example.org", name: "Ana"),
            KnownSender(entry: "ben@example.org", name: nil),
            KnownSender(entry: "shop.example", name: nil),
        ])
    }

    func testScreensWithNothingToShowArePassedOverBothWays() {
        let found = review([received(1, "pay@pretend.example", name: "PayPal")])
        XCTAssertEqual(SetupStep.intro.next(in: found), .permission)
        XCTAssertEqual(SetupStep.permission.next(in: found), .spam)
        XCTAssertEqual(SetupStep.spam.next(in: found), .finish)
        XCTAssertEqual(SetupStep.spam.previous(in: found), .permission)
        XCTAssertEqual(SetupStep.permission.next(in: SetupReview()), .finish)
    }
}
