// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import XCTest
import Observation
import ZirbeTrust
@testable import ZirbeCore

actor FakeTrustFacts: TrustFactsSource {
    private var facts: [String: [TrustConversation]] = [:]
    private var held: Set<String> = []
    private var waiting: [String: [CheckedContinuation<Void, Never>]] = [:]
    private(set) var reads = 0
    private var failing = false

    struct ReadFailed: Error {}

    func fail(_ failing: Bool) {
        self.failing = failing
    }

    func set(_ conversations: [TrustConversation], accountID: String) {
        facts[accountID] = conversations
    }

    func hold(_ accountID: String) {
        held.insert(accountID)
    }

    func release(_ accountID: String) {
        held.remove(accountID)
        for waiter in waiting.removeValue(forKey: accountID) ?? [] {
            waiter.resume()
        }
    }

    func isWaiting(_ accountID: String) -> Bool {
        waiting[accountID]?.isEmpty == false
    }

    func trustFacts(accountID: String) async throws -> [TrustConversation] {
        reads += 1
        if failing { throw ReadFailed() }
        let answer = facts[accountID] ?? []
        if held.contains(accountID) {
            await withCheckedContinuation { waiting[accountID, default: []].append($0) }
        }
        return answer
    }
}

@MainActor
@Observable
final class FakeAddressBook: AddressBook {
    var people: [TrustPerson] = []
}

@MainActor
final class TrustCenterTests: XCTestCase {
    private let work = Account(emailAddress: "me@example.com", displayName: "Me Myself", imapHost: "imap.example.com", smtpHost: "smtp.example.com")
    private let home = Account(emailAddress: "me@home.example", imapHost: "imap.home.example", smtpHost: "smtp.home.example")
    private var suite = ""
    private var defaults: UserDefaults!
    private var store: FakeTrustFacts!
    private var book: FakeAddressBook!
    private var center: TrustCenter!

    override func setUp() async throws {
        suite = "TrustCenterTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
        store = FakeTrustFacts()
        book = FakeAddressBook()
        center = TrustCenter(lists: TrustListsStore(defaults: defaults), book: book)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
    }

    private func person(_ address: String, _ name: String? = nil) -> TrustPerson {
        TrustPerson(address: address, name: name)
    }

    private func replyFrom(_ address: String, subject: String, daysAgo: Double, row: String) -> TrustMessage {
        TrustMessage(
            id: row, rowID: row, from: person(address, "Billing"), to: [person("me@example.com")],
            subject: subject, date: 1_000_000 - daysAgo * 86_400, account: "me@example.com"
        )
    }

    private func sent(to address: String, subject: String, daysAgo: Double, row: String, from: String = "me@example.com") -> TrustMessage {
        TrustMessage(
            id: row, rowID: row, from: person(from), to: [person(address)],
            subject: subject, date: 1_000_000 - daysAgo * 86_400, inSent: true, account: from
        )
    }

    private func conversation(_ id: String, _ messages: [TrustMessage]) -> TrustConversation {
        var members: [TrustPerson] = []
        for person in messages.flatMap({ [$0.from].compactMap { $0 } + $0.to + $0.cc })
        where !person.address.hasPrefix("me@") && !members.contains(where: { $0.address == person.address }) {
            members.append(TrustPerson(address: person.address))
        }
        return TrustConversation(id: id, members: members, messages: messages)
    }

    private func judge(_ accounts: [Account]) async {
        center.judge(accounts, in: store)
        await center.settled()
    }

    private func key(_ thread: String, _ account: Account? = nil) -> ThreadKey {
        ThreadKey(accountID: (account ?? work).id, threadID: thread)
    }

    private func until(_ condition: () async -> Bool) async -> Bool {
        for _ in 0..<2000 {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(1))
        }
        return await condition()
    }

    private var invoice: TrustConversation {
        conversation("t1", [replyFrom("billing@vendor.example", subject: "Re: Invoice", daysAgo: 1, row: "mid:<a@x>")])
    }

    func testAChangeToTheListsChangesTheWarningsWithoutASync() async throws {
        await store.set([invoice], accountID: work.id)
        await judge([work])
        XCTAssertEqual(center.warnings(messageID: "mid:<a@x>", accountID: work.id), [.fakeReply])
        XCTAssertEqual(center.judged(key("t1"))?.known, false)
        XCTAssertEqual(center.judged(key("t1"))?.warned, true)
        let reads = await store.reads

        try center.lists.lists.know("billing@vendor.example")
        await center.settled()

        XCTAssertEqual(center.warnings(messageID: "mid:<a@x>", accountID: work.id), [])
        XCTAssertEqual(center.judged(key("t1"))?.known, true)
        XCTAssertEqual(center.judged(key("t1"))?.warned, false)
        let after = await store.reads
        XCTAssertEqual(after, reads)
    }

    func testReplyingMakesTheConversationKnownAndNotTheSender() async {
        let quote = replyFrom("ana@vendor.example", subject: "Re: Quote", daysAgo: 3, row: "mid:<q@x>")
        let next = TrustMessage(
            id: "mid:<b@x>", rowID: "mid:<b@x>", from: person("ana@vendor.example"), to: [person("me@example.com")],
            subject: "New quote", date: 1_000_000, account: "me@example.com"
        )
        await store.set([conversation("t1", [quote]), conversation("t2", [next])], accountID: work.id)
        await judge([work])
        XCTAssertEqual(center.judged(key("t1"))?.known, false)

        let reply = sent(to: "ana@vendor.example", subject: "Re: Quote", daysAgo: 2, row: "mid:<r@x>")
        await store.set([conversation("t1", [quote, reply]), conversation("t2", [next])], accountID: work.id)
        await judge([work])

        XCTAssertEqual(center.judged(key("t1"))?.known, true)
        XCTAssertEqual(center.warnings(messageID: "mid:<b@x>", accountID: work.id), [])
        XCTAssertEqual(center.isFirst(messageID: "mid:<b@x>", accountID: work.id), false)
        XCTAssertEqual(center.judged(key("t2"))?.known, false)
        XCTAssertEqual(center.judged(key("t2"))?.warned, false)
    }

    func testAnAddressBookChangeJudgesAgain() async {
        await store.set([invoice], accountID: work.id)
        await judge([work])
        XCTAssertNil(center.shownName("billing@vendor.example"))

        book.people = [person("billing@vendor.example", "Vendor Billing")]
        await center.settled()

        XCTAssertEqual(center.shownName("billing@vendor.example"), "Vendor Billing")
        XCTAssertEqual(center.judged(key("t1"))?.known, true)
        XCTAssertEqual(center.warnings(messageID: "mid:<a@x>", accountID: work.id), [])
    }

    func testReplacingTheListsStoreJudgesWithTheNewLists() async throws {
        await store.set([invoice], accountID: work.id)
        await judge([work])
        let other = TrustListsStore(defaults: defaults)
        try other.lists.know("billing@vendor.example")

        center.lists = other
        await center.settled()
        XCTAssertEqual(center.judged(key("t1"))?.known, true)

        other.lists.forget("billing@vendor.example")
        await center.settled()
        XCTAssertEqual(center.judged(key("t1"))?.known, false)
    }

    func testAccountsAreJudgedTogether() async {
        await store.set([conversation("h1", [sent(to: "bob@vendor.example", subject: "Plans", daysAgo: 4, row: "mid:<h@x>", from: "me@home.example")])], accountID: home.id)
        await store.set([conversation("w1", [replyFrom("bob@vendor.example", subject: "Re: Plans", daysAgo: 1, row: "mid:<w@x>")])], accountID: work.id)
        await judge([work, home])

        XCTAssertEqual(center.warnings(messageID: "mid:<w@x>", accountID: work.id), [])
        XCTAssertEqual(center.judged(key("h1", home))?.known, true)
        XCTAssertNil(center.warnings(messageID: "mid:<w@x>", accountID: home.id))
    }

    func testAMessageWithoutAMessageIDIsLookedUpByItsRowID() async {
        var warned = replyFrom("billing@vendor.example", subject: "Re: Invoice", daysAgo: 1, row: "uid:7")
        warned.id = nil
        var clean = TrustMessage(from: person("cy@other.example"), subject: "Hello", date: 1_000_000, account: "me@example.com")
        clean.rowID = "uid:8"
        let unkeyed = TrustMessage(from: person("dee@other.example"), subject: "Hi", date: 1_000_000, account: "me@example.com")
        await store.set([conversation("t1", [warned]), conversation("t2", [clean]), conversation("t3", [unkeyed])], accountID: work.id)
        await judge([work])

        XCTAssertEqual(center.warnings(messageID: "uid:7", accountID: work.id), [.fakeReply])
        XCTAssertEqual(center.warnings(messageID: "uid:8", accountID: work.id), [])
        XCTAssertEqual(center.isFirst(messageID: "uid:8", accountID: work.id), true)
        XCTAssertNil(center.warnings(messageID: "uid:7", accountID: home.id))
        XCTAssertNil(center.warnings(messageID: "", accountID: work.id))
    }

    func testOnlyTheEarliestMessageFromAnAddressIsItsFirst() async {
        let early = TrustMessage(id: "mid:<1@x>", rowID: "mid:<1@x>", from: person("cy@other.example"), subject: "One", date: 100, account: "me@example.com")
        let late = TrustMessage(id: "mid:<2@x>", rowID: "mid:<2@x>", from: person("cy@other.example"), subject: "Two", date: 200, account: "me@example.com")
        await store.set([conversation("t1", [early]), conversation("t2", [late])], accountID: work.id)
        await judge([work])

        XCTAssertEqual(center.isFirst(messageID: "mid:<1@x>", accountID: work.id), true)
        XCTAssertEqual(center.isFirst(messageID: "mid:<2@x>", accountID: work.id), false)
    }

    func testTheAccountKeepsItsOwnNameAndWarningsAreKeptForTheSenderAndItsDomain() async {
        await store.set([invoice], accountID: work.id)
        await judge([work])

        XCTAssertEqual(center.shownName("ME@example.com"), "Me Myself")
        XCTAssertEqual(center.warningsFor(entry: "billing@vendor.example"), [.fakeReply])
        XCTAssertEqual(center.warningsFor(entry: "vendor.example"), [.fakeReply])
        XCTAssertEqual(center.warningsFor(entry: "other.example"), [])
    }

    func testNothingReadsAsJudgedUntilAJudgmentCoversIt() async {
        XCTAssertNil(center.judged(key("t1")))
        XCTAssertNil(center.warnings(messageID: "mid:<a@x>", accountID: work.id))
        XCTAssertNil(center.isFirst(messageID: "mid:<a@x>", accountID: work.id))

        await store.set([invoice], accountID: work.id)
        await judge([work])
        let arrival = conversation("t2", [replyFrom("cy@forged.example", subject: "Re: Sign", daysAgo: 0, row: "mid:<n@x>")])
        await store.set([invoice, arrival], accountID: work.id)

        XCTAssertNil(center.judged(key("t2")))
        XCTAssertNil(center.warnings(messageID: "mid:<n@x>", accountID: work.id))
        XCTAssertNil(center.isFirst(messageID: "mid:<n@x>", accountID: work.id))

        await judge([work])
        XCTAssertEqual(center.judged(key("t2"))?.warned, true)
        XCTAssertEqual(center.warnings(messageID: "mid:<n@x>", accountID: work.id), [.fakeReply])
        XCTAssertEqual(center.isFirst(messageID: "mid:<n@x>", accountID: work.id), true)
    }

    func testAFailedReadLeavesNewMailUnjudgedAppliesTheListsAndIsTriedAgain() async throws {
        await store.set([invoice], accountID: work.id)
        await judge([work])
        let arrival = conversation("t2", [replyFrom("cy@forged.example", subject: "Re: Sign", daysAgo: 0, row: "mid:<n@x>")])
        await store.set([invoice, arrival], accountID: work.id)
        await store.fail(true)

        try center.lists.lists.know("billing@vendor.example")
        await judge([work])

        XCTAssertEqual(center.warnings(messageID: "mid:<a@x>", accountID: work.id), [])
        XCTAssertEqual(center.judged(key("t1"))?.known, true)
        XCTAssertNil(center.judged(key("t2")))
        XCTAssertNil(center.warnings(messageID: "mid:<n@x>", accountID: work.id))

        await store.fail(false)
        try center.lists.lists.favor("pat@friend.example")
        await center.settled()

        XCTAssertEqual(center.warnings(messageID: "mid:<n@x>", accountID: work.id), [.fakeReply])
    }

    func testABurstOfRequestsCostsAtMostTwoRuns() async throws {
        await store.set([invoice], accountID: work.id)
        await store.hold(work.id)
        center.judge([work], in: store)
        let held = await until { await self.store.isWaiting(self.work.id) }
        XCTAssertTrue(held)

        for _ in 0..<10 {
            center.judge([work], in: store)
        }
        try center.lists.lists.know("billing@vendor.example")
        await store.release(work.id)
        await center.settled()

        let reads = await store.reads
        XCTAssertEqual(reads, 2)
        XCTAssertEqual(center.judged(key("t1"))?.known, true)
    }

    func testTheNewestRequestIsTheOneLeftApplied() async {
        await store.set([invoice], accountID: work.id)
        await store.set([conversation("h1", [sent(to: "bob@vendor.example", subject: "Plans", daysAgo: 4, row: "mid:<h@x>", from: "me@home.example")])], accountID: home.id)
        await store.hold(work.id)

        center.judge([work], in: store)
        let held = await until { await self.store.isWaiting(self.work.id) }
        XCTAssertTrue(held)
        center.judge([home], in: store)
        await store.release(work.id)
        await center.settled()

        XCTAssertEqual(center.judged(key("h1", home))?.known, true)
        XCTAssertNil(center.judged(key("t1")))
        XCTAssertNil(center.warnings(messageID: "mid:<a@x>", accountID: work.id))
    }
}
