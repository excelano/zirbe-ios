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
            id: row, row: row, from: person(address, "Billing"), to: [person("me@example.com")],
            subject: subject, date: 1_000_000 - daysAgo * 86_400, account: "me@example.com"
        )
    }

    private func sent(to address: String, subject: String, daysAgo: Double, row: String, from: String = "me@example.com") -> TrustMessage {
        TrustMessage(
            id: row, row: row, from: person(from), to: [person(address)],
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

    func testAChangeToTheListsChangesTheWarningsWithoutASync() async throws {
        await store.set([conversation("t1", [replyFrom("billing@vendor.example", subject: "Re: Invoice", daysAgo: 1, row: "mid:<a@x>")])], accountID: work.id)
        await judge([work])
        XCTAssertEqual(center.warnings(messageID: "mid:<a@x>", accountID: work.id), [.fakeReply])
        XCTAssertEqual(center.judged(ThreadKey(accountID: work.id, threadID: "t1")).known, false)
        XCTAssertEqual(center.judged(ThreadKey(accountID: work.id, threadID: "t1")).warned, true)
        let reads = await store.reads

        try center.lists.lists.know("billing@vendor.example")
        await center.settled()

        XCTAssertEqual(center.warnings(messageID: "mid:<a@x>", accountID: work.id), [])
        XCTAssertEqual(center.judged(ThreadKey(accountID: work.id, threadID: "t1")).known, true)
        XCTAssertEqual(center.judged(ThreadKey(accountID: work.id, threadID: "t1")).warned, false)
        let after = await store.reads
        XCTAssertEqual(after, reads)
    }

    func testReplyingMakesTheConversationKnownAndNotTheSender() async {
        let quote = replyFrom("ana@vendor.example", subject: "Re: Quote", daysAgo: 3, row: "mid:<q@x>")
        let next = TrustMessage(
            id: "mid:<b@x>", row: "mid:<b@x>", from: person("ana@vendor.example"), to: [person("me@example.com")],
            subject: "New quote", date: 1_000_000, account: "me@example.com"
        )
        await store.set([conversation("t1", [quote]), conversation("t2", [next])], accountID: work.id)
        await judge([work])
        XCTAssertFalse(center.judged(ThreadKey(accountID: work.id, threadID: "t1")).known)

        let reply = sent(to: "ana@vendor.example", subject: "Re: Quote", daysAgo: 2, row: "mid:<r@x>")
        await store.set([conversation("t1", [quote, reply]), conversation("t2", [next])], accountID: work.id)
        await judge([work])

        XCTAssertTrue(center.judged(ThreadKey(accountID: work.id, threadID: "t1")).known)
        XCTAssertEqual(center.warnings(messageID: "mid:<b@x>", accountID: work.id), [])
        XCTAssertFalse(center.judged(ThreadKey(accountID: work.id, threadID: "t2")).known)
        XCTAssertFalse(center.judged(ThreadKey(accountID: work.id, threadID: "t2")).warned)
    }

    func testAnAddressBookChangeJudgesAgain() async {
        await store.set([conversation("t1", [replyFrom("billing@vendor.example", subject: "Re: Invoice", daysAgo: 1, row: "mid:<a@x>")])], accountID: work.id)
        await judge([work])
        XCTAssertNil(center.shownName("billing@vendor.example"))

        book.people = [person("billing@vendor.example", "Vendor Billing")]
        await center.settled()

        XCTAssertEqual(center.shownName("billing@vendor.example"), "Vendor Billing")
        XCTAssertTrue(center.judged(ThreadKey(accountID: work.id, threadID: "t1")).known)
        XCTAssertEqual(center.warnings(messageID: "mid:<a@x>", accountID: work.id), [])
    }

    func testReplacingTheListsStoreJudgesWithTheNewLists() async throws {
        await store.set([conversation("t1", [replyFrom("billing@vendor.example", subject: "Re: Invoice", daysAgo: 1, row: "mid:<a@x>")])], accountID: work.id)
        await judge([work])
        let other = TrustListsStore(defaults: defaults)
        try other.lists.know("billing@vendor.example")

        center.lists = other
        await center.settled()
        XCTAssertTrue(center.judged(ThreadKey(accountID: work.id, threadID: "t1")).known)

        other.lists.forget("billing@vendor.example")
        await center.settled()
        XCTAssertFalse(center.judged(ThreadKey(accountID: work.id, threadID: "t1")).known)
    }

    func testAccountsAreJudgedTogether() async {
        await store.set([conversation("h1", [sent(to: "bob@vendor.example", subject: "Plans", daysAgo: 4, row: "mid:<h@x>", from: "me@home.example")])], accountID: home.id)
        await store.set([conversation("w1", [replyFrom("bob@vendor.example", subject: "Re: Plans", daysAgo: 1, row: "mid:<w@x>")])], accountID: work.id)
        await judge([work, home])

        XCTAssertEqual(center.warnings(messageID: "mid:<w@x>", accountID: work.id), [])
        XCTAssertTrue(center.judged(ThreadKey(accountID: home.id, threadID: "h1")).known)
        XCTAssertEqual(center.warnings(messageID: "mid:<w@x>", accountID: home.id), [])
    }

    func testAMessageWithoutAMessageIDIsLookedUpByItsRow() async {
        var warned = replyFrom("billing@vendor.example", subject: "Re: Invoice", daysAgo: 1, row: "uid:7")
        warned.id = nil
        var clean = TrustMessage(from: person("cy@other.example"), subject: "Hello", date: 1_000_000, account: "me@example.com")
        clean.row = "uid:8"
        await store.set([conversation("t1", [warned]), conversation("t2", [clean])], accountID: work.id)
        await judge([work])

        XCTAssertEqual(center.warnings(messageID: "uid:7", accountID: work.id), [.fakeReply])
        XCTAssertEqual(center.warnings(messageID: "uid:8", accountID: work.id), [])
        XCTAssertTrue(center.isFirst(messageID: "uid:8", accountID: work.id))
        XCTAssertEqual(center.warnings(messageID: "uid:7", accountID: home.id), [])
    }

    func testOnlyTheEarliestMessageFromAnAddressIsItsFirst() async {
        let early = TrustMessage(id: "mid:<1@x>", row: "mid:<1@x>", from: person("cy@other.example"), subject: "One", date: 100, account: "me@example.com")
        let late = TrustMessage(id: "mid:<2@x>", row: "mid:<2@x>", from: person("cy@other.example"), subject: "Two", date: 200, account: "me@example.com")
        await store.set([conversation("t1", [early]), conversation("t2", [late])], accountID: work.id)
        await judge([work])

        XCTAssertTrue(center.isFirst(messageID: "mid:<1@x>", accountID: work.id))
        XCTAssertFalse(center.isFirst(messageID: "mid:<2@x>", accountID: work.id))
    }

    func testTheAccountKeepsItsOwnNameAndWarningsAreKeptForTheSenderAndItsDomain() async {
        await store.set([conversation("t1", [replyFrom("billing@vendor.example", subject: "Re: Invoice", daysAgo: 1, row: "mid:<a@x>")])], accountID: work.id)
        await judge([work])

        XCTAssertEqual(center.shownName("ME@example.com"), "Me Myself")
        XCTAssertEqual(center.warningsFor(entry: "billing@vendor.example"), [.fakeReply])
        XCTAssertEqual(center.warningsFor(entry: "vendor.example"), [.fakeReply])
        XCTAssertEqual(center.warningsFor(entry: "other.example"), [])
    }

    func testAStaleResultNeverOverwritesANewerOne() async {
        await store.set([conversation("w1", [replyFrom("billing@vendor.example", subject: "Re: Invoice", daysAgo: 1, row: "mid:<w@x>")])], accountID: work.id)
        await store.set([conversation("h1", [sent(to: "bob@vendor.example", subject: "Plans", daysAgo: 4, row: "mid:<h@x>", from: "me@home.example")])], accountID: home.id)
        await store.hold(work.id)

        center.judge([work], in: store)
        while await !store.isWaiting(work.id) { await Task.yield() }
        center.judge([home], in: store)
        while center.judged(ThreadKey(accountID: home.id, threadID: "h1")).known == false { await Task.yield() }

        await store.release(work.id)
        await center.settled()

        XCTAssertTrue(center.judged(ThreadKey(accountID: home.id, threadID: "h1")).known)
        XCTAssertFalse(center.judged(ThreadKey(accountID: work.id, threadID: "w1")).warned)
        XCTAssertEqual(center.warnings(messageID: "mid:<w@x>", accountID: work.id), [])
    }
}
