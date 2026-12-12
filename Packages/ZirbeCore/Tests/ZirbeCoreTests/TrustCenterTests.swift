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
    private(set) var tokenRequests: [Set<String>?] = []
    private(set) var people: Set<String> = []
    private(set) var regrouped: [String] = []
    private(set) var setCalls = 0
    private var failing = false

    struct ReadFailed: Error {}

    func fail(_ failing: Bool) {
        self.failing = failing
    }

    func set(_ conversations: [TrustConversation], accountID: String) {
        facts[accountID] = conversations
    }

    func setPeople(_ people: Set<String>) {
        setCalls += 1
        self.people = people
    }

    func knownPeople() -> Set<String> {
        people
    }

    func seed(people: Set<String>) {
        self.people = people
    }

    func rethread(accountID: String) async throws {
        regrouped.append(accountID)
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

    static func signature(of conversation: TrustConversation) -> ThreadSignature {
        let own = conversation.ownMessages
        return ThreadSignature(count: own.count, newestRow: Int64(own.count), newestID: own.last?.rowID ?? "")
    }

    func threadSignatures(accountID: String) async throws -> [String: ThreadSignature] {
        if failing { throw ReadFailed() }
        var signatures: [String: ThreadSignature] = [:]
        for conversation in facts[accountID] ?? [] {
            signatures[conversation.id] = Self.signature(of: conversation)
        }
        return signatures
    }

    func trustFacts(accountID: String, tokensFor threadIDs: Set<String>?) async throws -> [TrustConversation] {
        reads += 1
        tokenRequests.append(threadIDs)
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
    var hasRead = true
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
    private var held: [ThreadKey: ThreadSignature] = [:]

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
        await settle()
    }

    private func key(_ thread: String, _ account: Account? = nil) -> ThreadKey {
        ThreadKey(accountID: (account ?? work).id, threadID: thread)
    }

    private func set(_ conversations: [TrustConversation], _ account: Account) async {
        await store.set(conversations, accountID: account.id)
        held = held.filter { $0.key.accountID != account.id }
        for conversation in conversations {
            held[key(conversation.id, account)] = FakeTrustFacts.signature(of: conversation)
        }
    }

    private func judged(_ thread: String, _ account: Account? = nil) -> (known: Bool, warned: Bool, likelyJunk: Bool)? {
        center.judged(key(thread, account), holding: held[key(thread, account)])
    }

    func testAddingAKnownSenderRegroupsACachedConversationWithNoNetwork() async throws {
        let mail = try MailStore()
        try await mail.upsert(work)
        let claimed = MailingList(id: "evil.example", name: "Evil", post: "carol@example.com")
        try await mail.save([
            Message(messageID: "<e@x>", uid: 1, subject: "join", from: Participant(address: "evil@example.net"),
                    to: [Participant(address: work.emailAddress)], date: Date(timeIntervalSince1970: 60), mailingList: claimed),
            Message(messageID: "<d@x>", uid: 2, subject: "hello", from: Participant(address: "dan@example.net"),
                    to: [Participant(address: "carol@example.com")], date: Date(timeIntervalSince1970: 120)),
        ], accountID: work.id, mailboxName: "INBOX")
        try await mail.rethread(accountID: work.id)
        let before = try await mail.threadSummaries(accountID: work.id)
        XCTAssertEqual(before.count, 1)

        center.judge([work], in: mail)
        await settle()
        center.lists.lists.knownSenders.append(KnownSender(entry: "Carol@Example.com", name: nil))
        await settle()

        let after = try await mail.threadSummaries(accountID: work.id)
        XCTAssertEqual(after.count, 2)
    }

    func testThePeopleTheUserKnowsAreSentToTheStoreWhichRegroupsEveryAccount() async {
        center.lists.lists.favorites = ["bob@example.org", "example.net"]
        book.people = [person(" Ana@Example.COM ")]
        await judge([work, home])
        let people = await store.people
        let regrouped = await store.regrouped
        XCTAssertEqual(people, ["bob@example.org", "ana@example.com"])
        XCTAssertEqual(regrouped, [work.id, home.id])
    }

    private func arrival(_ address: String, subject: String, row: String, tokens: [String], daysAgo: Double = 1) -> TrustMessage {
        TrustMessage(
            id: row, rowID: row, from: person(address), to: [person("me@example.com")],
            subject: subject, date: 1_000_000 - daysAgo * 86_400, account: "me@example.com",
            inInbox: true, junkKey: "id:\(row)", junkTokens: tokens
        )
    }

    private func trainedFilter(extra: [JunkTraining] = []) async throws -> JunkFilterStore {
        let junk = JunkFilterStore()
        var items = extra
        for index in 0..<20 {
            items.append(JunkTraining(key: "junk-\(index)", tokens: ["prize", "claim", "junk\(index)"], junkClass: .junk))
            items.append(JunkTraining(key: "good-\(index)", tokens: ["agenda", "minutes", "good\(index)"], junkClass: .good))
        }
        try await junk.train(items)
        return junk
    }

    private func summary(_ thread: String, accountID: String? = nil) -> ThreadSummary {
        ThreadSummary(
            id: thread, accountID: accountID ?? work.id, subject: thread, participants: [], lastActivity: nil,
            isUnread: true, messageCount: 1, signature: held[key(thread)]
        )
    }

    func testAConversationTheFilterJudgesJunkIsLikelyJunkInTheJudgment() async throws {
        center.junk = try await trainedFilter()
        await set([
            conversation("a", [arrival("win@prize.example", subject: "Prize", row: "r1", tokens: ["prize", "claim"])]),
            conversation("b", [arrival("ann@work.example", subject: "Agenda", row: "r2", tokens: ["agenda", "minutes"])]),
        ], work)
        await judge([work])

        XCTAssertEqual(judged("a")?.likelyJunk, true)
        XCTAssertEqual(judged("b")?.likelyJunk, false)
        XCTAssertTrue(center.isLikelyJunk(accountID: work.id, threadID: "a"))
        XCTAssertFalse(center.isLikelyJunk(accountID: work.id, threadID: "b"))
        XCTAssertFalse(center.isLikelyJunk(accountID: work.id, threadID: nil))
    }

    func testTheJudgmentFollowsTheFilterWhenItLearnsWithoutReadingTheMailAgain() async throws {
        let junk = try await trainedFilter()
        center.junk = junk
        await set([conversation("a", [arrival("win@prize.example", subject: "Prize", row: "r1", tokens: ["prize", "claim"])])], work)
        await judge([work])
        XCTAssertEqual(judged("a")?.likelyJunk, true)
        let reads = await store.reads

        try await junk.train([JunkTraining(key: "id:r1", tokens: ["prize", "claim"], junkClass: .good)])
        await settle()

        XCTAssertEqual(judged("a")?.likelyJunk, false)
        let after = await store.reads
        XCTAssertEqual(after, reads)
    }

    func testABlockOfferNamesOneUnknownSenderWhoStartedEveryConversation() async throws {
        await set([
            conversation("a", [arrival("win@prize.example", subject: "One", row: "r1", tokens: [])]),
            conversation("b", [arrival("WIN@prize.example", subject: "Two", row: "r2", tokens: [])]),
            conversation("c", [arrival("other@prize.example", subject: "Three", row: "r3", tokens: [])]),
        ], work)
        await judge([work])

        XCTAssertEqual(center.blockOffer(for: [summary("a")]), "win@prize.example")
        XCTAssertEqual(center.blockOffer(for: [summary("a"), summary("b")]), "win@prize.example")
        XCTAssertNil(center.blockOffer(for: [summary("a"), summary("c")]))
        XCTAssertNil(center.blockOffer(for: []))
    }

    func testNoBlockIsOfferedForAKnownSenderOrTheUsersOwnAddress() async throws {
        center.lists.lists.knownSenders.append(KnownSender(entry: "ann@work.example", name: nil))
        let own = TrustMessage(
            id: "r2", rowID: "r2", from: person("me@example.com"), to: [person("pal@x.example")],
            subject: "Note", date: 1_000_000, inInbox: true
        )
        await set([
            conversation("a", [arrival("ann@work.example", subject: "Agenda", row: "r1", tokens: [])]),
            conversation("b", [own]),
        ], work)
        await judge([work])

        XCTAssertNil(center.blockOffer(for: [summary("a")]))
        XCTAssertNil(center.blockOffer(for: [summary("b")]))
    }

    func testNoBlockIsOfferedAcrossTwoAccounts() async throws {
        await set([conversation("a", [arrival("win@prize.example", subject: "One", row: "r1", tokens: [])])], work)
        await set([conversation("a", [arrival("win@prize.example", subject: "One", row: "r9", tokens: [])])], home)
        await judge([work, home])

        XCTAssertNil(center.blockOffer(for: [summary("a"), summary("a", accountID: home.id)]))
    }

    private func settle() async {
        let settled = await until { self.center.isSettled }
        XCTAssertTrue(settled, "the trust center did not settle")
    }

    private func until(_ condition: () async -> Bool) async -> Bool {
        for _ in 0..<5000 {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(1))
        }
        return await condition()
    }

    private var invoice: TrustConversation {
        conversation("t1", [replyFrom("billing@vendor.example", subject: "Re: Invoice", daysAgo: 1, row: "mid:<a@x>")])
    }

    func testAChangeToTheListsChangesTheWarningsWithoutASync() async throws {
        await set([invoice], work)
        await judge([work])
        XCTAssertEqual(center.warnings(messageID: "mid:<a@x>", accountID: work.id), [.fakeReply])
        XCTAssertEqual(judged("t1")?.known, false)
        XCTAssertEqual(judged("t1")?.warned, true)
        let reads = await store.reads

        try center.lists.lists.know("vendor.example")
        await settle()

        XCTAssertEqual(center.warnings(messageID: "mid:<a@x>", accountID: work.id), [])
        XCTAssertEqual(judged("t1")?.known, true)
        XCTAssertEqual(judged("t1")?.warned, false)
        let after = await store.reads
        XCTAssertEqual(after, reads)
        let regrouped = await store.regrouped
        XCTAssertEqual(regrouped, [])
    }

    func testAStoreAlreadyHoldingTheCurrentPeopleIsNotRethreadedAtLaunch() async {
        center.lists.lists.favorites = ["bob@example.org"]
        await store.seed(people: ["bob@example.org"])

        await judge([work, home])

        let regrouped = await store.regrouped
        XCTAssertEqual(regrouped, [])
    }

    func testANewStoreIsGivenThePeopleEvenWhenItAlreadyHoldsThem() async {
        center.lists.lists.favorites = ["bob@example.org"]
        await judge([work])
        let next = FakeTrustFacts()
        await next.seed(people: ["bob@example.org"])

        center.judge([work], in: next)
        await settle()

        let calls = await next.setCalls
        let regrouped = await next.regrouped
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(regrouped, [])
    }

    func testAKnownSenderKeepsAListFromClaimingItWithContactsDenied() async throws {
        center.book = DeviceAddressBook(reader: FakeContacts([], access: .none))
        let mail = try MailStore()
        try await mail.upsert(work)
        let claimed = MailingList(id: "evil.example", name: "Evil", post: "carol@example.com")
        try await mail.save([
            Message(messageID: "<e@x>", uid: 1, subject: "join", from: Participant(address: "evil@example.net"),
                    to: [Participant(address: work.emailAddress)], date: Date(timeIntervalSince1970: 60), mailingList: claimed),
            Message(messageID: "<d@x>", uid: 2, subject: "hello", from: Participant(address: "dan@example.net"),
                    to: [Participant(address: "carol@example.com")], date: Date(timeIntervalSince1970: 120)),
        ], accountID: work.id, mailboxName: "INBOX")
        try await mail.rethread(accountID: work.id)
        center.lists.lists.knownSenders.append(KnownSender(entry: "carol@example.com", name: nil))

        center.judge([work], in: mail)
        await settle()

        let threads = try await mail.threadSummaries(accountID: work.id)
        XCTAssertEqual(threads.count, 2)
    }

    func testAnErasedStoreIsGivenThePeopleAgain() async {
        center.lists.lists.favorites = ["bob@example.org"]
        await judge([work])
        await store.seed(people: [])

        center.storeWasErased()
        await judge([work])

        let people = await store.people
        XCTAssertEqual(people, ["bob@example.org"])
    }

    func testNothingIsRegroupedBeforeTheAddressBookHasBeenRead() async {
        book.hasRead = false
        center.lists.lists.favorites = ["bob@example.org"]
        await judge([work])
        var regrouped = await store.regrouped
        XCTAssertEqual(regrouped, [])

        book.hasRead = true
        await settle()

        regrouped = await store.regrouped
        XCTAssertEqual(regrouped, [work.id])
    }

    func testReplyingMakesTheConversationKnownAndNotTheSender() async {
        let quote = replyFrom("ana@vendor.example", subject: "Re: Quote", daysAgo: 3, row: "mid:<q@x>")
        let next = TrustMessage(
            id: "mid:<b@x>", rowID: "mid:<b@x>", from: person("ana@vendor.example"), to: [person("me@example.com")],
            subject: "New quote", date: 1_000_000, account: "me@example.com"
        )
        await set([conversation("t1", [quote]), conversation("t2", [next])], work)
        await judge([work])
        XCTAssertEqual(judged("t1")?.known, false)

        let reply = sent(to: "ana@vendor.example", subject: "Re: Quote", daysAgo: 2, row: "mid:<r@x>")
        await set([conversation("t1", [quote, reply]), conversation("t2", [next])], work)
        await judge([work])

        XCTAssertEqual(judged("t1")?.known, true)
        XCTAssertEqual(center.warnings(messageID: "mid:<b@x>", accountID: work.id), [])
        XCTAssertEqual(center.isFirst(messageID: "mid:<b@x>", accountID: work.id), false)
        XCTAssertEqual(judged("t2")?.known, false)
        XCTAssertEqual(judged("t2")?.warned, false)
    }

    func testAnAddressBookChangeJudgesAgain() async {
        await set([invoice], work)
        await judge([work])
        XCTAssertNil(center.shownName("billing@vendor.example"))

        book.people = [person("billing@vendor.example", "Vendor Billing")]
        await settle()

        XCTAssertEqual(center.shownName("billing@vendor.example"), "Vendor Billing")
        XCTAssertEqual(judged("t1")?.known, true)
        XCTAssertEqual(center.warnings(messageID: "mid:<a@x>", accountID: work.id), [])
    }

    func testReplacingTheListsStoreJudgesWithTheNewLists() async throws {
        await set([invoice], work)
        await judge([work])
        let other = TrustListsStore(defaults: defaults)
        try other.lists.know("billing@vendor.example")

        center.lists = other
        await settle()
        XCTAssertEqual(judged("t1")?.known, true)

        other.lists.forget("billing@vendor.example")
        await settle()
        XCTAssertEqual(judged("t1")?.known, false)
    }

    func testAccountsAreJudgedTogether() async {
        await set([conversation("h1", [sent(to: "bob@vendor.example", subject: "Plans", daysAgo: 4, row: "mid:<h@x>", from: "me@home.example")])], home)
        await set([conversation("w1", [replyFrom("bob@vendor.example", subject: "Re: Plans", daysAgo: 1, row: "mid:<w@x>")])], work)
        await judge([work, home])

        XCTAssertEqual(center.warnings(messageID: "mid:<w@x>", accountID: work.id), [])
        XCTAssertEqual(judged("h1", home)?.known, true)
        XCTAssertNil(center.warnings(messageID: "mid:<w@x>", accountID: home.id))
    }

    func testAMessageWithoutAMessageIDIsLookedUpByItsRowID() async {
        var warned = replyFrom("billing@vendor.example", subject: "Re: Invoice", daysAgo: 1, row: "uid:7")
        warned.id = nil
        var clean = TrustMessage(from: person("cy@other.example"), subject: "Hello", date: 1_000_000, account: "me@example.com")
        clean.rowID = "uid:8"
        let unkeyed = TrustMessage(from: person("dee@other.example"), subject: "Hi", date: 1_000_000, account: "me@example.com")
        await set([conversation("t1", [warned]), conversation("t2", [clean]), conversation("t3", [unkeyed])], work)
        await judge([work])

        XCTAssertEqual(center.warnings(messageID: "uid:7", accountID: work.id), [.fakeReply])
        XCTAssertEqual(center.warnings(messageID: "uid:8", accountID: work.id), [])
        XCTAssertEqual(center.isFirst(messageID: "uid:8", accountID: work.id), true)
        XCTAssertNil(center.warnings(messageID: "uid:7", accountID: home.id))
        XCTAssertNil(center.warnings(messageID: "", accountID: work.id))
    }

    func testThePostAPrivateReplyAnswersIsJudgedInsideTheReplyEvenWithNoThreadOfItsOwn() async {
        var post = replyFrom("notices@vendor.example", subject: "Re: Invoice", daysAgo: 3, row: "mid:<post@x>")
        post.from = person("notices@vendor.example", "DocuSign")
        var reply = conversation("t1", [post, replyFrom("cy@stranger.example", subject: "Re: Invoice", daysAgo: 1, row: "mid:<reply@x>")])
        reply.startsWithContext = true
        await set([reply, conversation("t2", [TrustMessage(id: "mid:<c@x>", rowID: "mid:<c@x>", from: person("dee@other.example"), subject: "Hi", date: 1, account: "me@example.com")])], work)
        XCTAssertNil(center.postWarnings(threadID: "t1", accountID: work.id))
        await judge([work])

        XCTAssertNil(center.warnings(messageID: "mid:<post@x>", accountID: work.id))
        XCTAssertEqual(
            center.postWarnings(threadID: "t1", accountID: work.id),
            [.brand(brand: "DocuSign", domain: "vendor.example"), .fakeReply]
        )
        XCTAssertNil(center.postWarnings(threadID: "t2", accountID: work.id))
        XCTAssertNil(center.postWarnings(threadID: "t1", accountID: home.id))
    }

    func testOnlyTheEarliestMessageFromAnAddressIsItsFirst() async {
        let early = TrustMessage(id: "mid:<1@x>", rowID: "mid:<1@x>", from: person("cy@other.example"), subject: "One", date: 100, account: "me@example.com")
        let late = TrustMessage(id: "mid:<2@x>", rowID: "mid:<2@x>", from: person("cy@other.example"), subject: "Two", date: 200, account: "me@example.com")
        await set([conversation("t1", [early]), conversation("t2", [late])], work)
        await judge([work])

        XCTAssertEqual(center.isFirst(messageID: "mid:<1@x>", accountID: work.id), true)
        XCTAssertEqual(center.isFirst(messageID: "mid:<2@x>", accountID: work.id), false)
    }

    func testTheAccountKeepsItsOwnNameAndWarningsAreKeptForTheSenderAndItsDomain() async {
        await set([invoice], work)
        await judge([work])

        XCTAssertEqual(center.shownName("ME@example.com"), "Me Myself")
        XCTAssertEqual(center.warningsFor(entry: "billing@vendor.example"), [.fakeReply])
        XCTAssertEqual(center.warningsFor(entry: "vendor.example"), [.fakeReply])
        XCTAssertEqual(center.warningsFor(entry: "other.example"), [])
    }

    func testNothingReadsAsJudgedUntilAJudgmentCoversIt() async {
        XCTAssertNil(judged("t1"))
        XCTAssertNil(center.warnings(messageID: "mid:<a@x>", accountID: work.id))
        XCTAssertNil(center.isFirst(messageID: "mid:<a@x>", accountID: work.id))

        await set([invoice], work)
        await judge([work])
        let arrival = conversation("t2", [replyFrom("cy@forged.example", subject: "Re: Sign", daysAgo: 0, row: "mid:<n@x>")])
        await set([invoice, arrival], work)

        XCTAssertNil(judged("t2"))
        XCTAssertNil(center.warnings(messageID: "mid:<n@x>", accountID: work.id))
        XCTAssertNil(center.isFirst(messageID: "mid:<n@x>", accountID: work.id))

        await judge([work])
        XCTAssertEqual(judged("t2")?.warned, true)
        XCTAssertEqual(center.warnings(messageID: "mid:<n@x>", accountID: work.id), [.fakeReply])
        XCTAssertEqual(center.isFirst(messageID: "mid:<n@x>", accountID: work.id), true)
    }

    func testAFailedReadLeavesNewMailUnjudgedAppliesTheListsAndIsTriedAgain() async throws {
        await set([invoice], work)
        await judge([work])
        let arrival = conversation("t2", [replyFrom("cy@forged.example", subject: "Re: Sign", daysAgo: 0, row: "mid:<n@x>")])
        await set([invoice, arrival], work)
        await store.fail(true)

        try center.lists.lists.know("billing@vendor.example")
        await judge([work])

        XCTAssertEqual(center.warnings(messageID: "mid:<a@x>", accountID: work.id), [])
        XCTAssertEqual(judged("t1")?.known, true)
        XCTAssertNil(judged("t2"))
        XCTAssertNil(center.warnings(messageID: "mid:<n@x>", accountID: work.id))

        await store.fail(false)
        try center.lists.lists.favor("pat@friend.example")
        await settle()

        XCTAssertEqual(center.warnings(messageID: "mid:<n@x>", accountID: work.id), [.fakeReply])
    }

    func testABurstOfRequestsCostsAtMostTwoRuns() async throws {
        await set([invoice], work)
        await store.hold(work.id)
        center.judge([work], in: store)
        let held = await until { await self.store.isWaiting(self.work.id) }
        XCTAssertTrue(held)

        for _ in 0..<10 {
            center.judge([work], in: store)
        }
        try center.lists.lists.know("billing@vendor.example")
        await store.release(work.id)
        await settle()

        let reads = await store.reads
        XCTAssertEqual(reads, 2)
        XCTAssertEqual(judged("t1")?.known, true)
    }

    func testTheNewestRequestIsTheOneLeftApplied() async {
        await set([invoice], work)
        await set([conversation("h1", [sent(to: "bob@vendor.example", subject: "Plans", daysAgo: 4, row: "mid:<h@x>", from: "me@home.example")])], home)
        await store.hold(work.id)

        center.judge([work], in: store)
        let held = await until { await self.store.isWaiting(self.work.id) }
        XCTAssertTrue(held)
        center.judge([home], in: store)
        await store.release(work.id)
        await settle()

        XCTAssertEqual(judged("h1", home)?.known, true)
        XCTAssertNil(judged("t1"))
        XCTAssertNil(center.warnings(messageID: "mid:<a@x>", accountID: work.id))
    }

    func testAConversationThatGainedAMessageReadsUnjudgedUntilJudgedAgain() async {
        let hello = TrustMessage(id: "mid:<c@x>", rowID: "mid:<c@x>", from: person("cy@other.example"), to: [person("me@example.com")], subject: "Hello", date: 900_000, account: "me@example.com")
        await set([invoice, conversation("t2", [hello])], work)
        await judge([work])
        XCTAssertEqual(judged("t1")?.known, false)
        XCTAssertEqual(judged("t2")?.warned, false)

        let reply = sent(to: "billing@vendor.example", subject: "Re: Invoice", daysAgo: 0, row: "mid:<r@x>")
        let forged = replyFrom("dee@forged.example", subject: "Re: Hello", daysAgo: 0, row: "mid:<f@x>")
        await set([conversation("t1", invoice.messages + [reply]), conversation("t2", [hello, forged])], work)

        XCTAssertNil(judged("t1"))
        XCTAssertNil(judged("t2"))

        await judge([work])
        XCTAssertEqual(judged("t1")?.known, true)
        XCTAssertEqual(judged("t2")?.warned, true)
    }

    func testAStuckReadGivesUpAndIsTriedAgain() async throws {
        center = TrustCenter(lists: TrustListsStore(defaults: defaults), book: book, readLimit: .milliseconds(200))
        await set([invoice], work)
        await store.hold(work.id)

        await judge([work])
        XCTAssertNil(judged("t1"))
        XCTAssertNil(center.warnings(messageID: "mid:<a@x>", accountID: work.id))

        await store.release(work.id)
        try center.lists.lists.favor("pat@friend.example")
        await settle()

        XCTAssertEqual(judged("t1")?.warned, true)
        XCTAssertEqual(center.warnings(messageID: "mid:<a@x>", accountID: work.id), [.fakeReply])
    }

    func testTheStrangerIsTheNewestSenderNotTheUserAndReadsUnjudgedWithTheThread() async {
        let opening = sent(to: "ana@vendor.example", subject: "Plan", daysAgo: 3, row: "mid:<p@x>")
        let ana = replyFrom("ana@vendor.example", subject: "Re: Plan", daysAgo: 2, row: "mid:<q@x>")
        let bo = replyFrom("bo@other.example", subject: "Re: Plan", daysAgo: 1, row: "mid:<r@x>")
        let mine = sent(to: "ana@vendor.example", subject: "Re: Plan", daysAgo: 0, row: "mid:<s@x>")
        let note = sent(to: "me@example.com", subject: "Note", daysAgo: 0, row: "mid:<n@x>")
        await set([conversation("t1", [opening, ana, bo, mine]), conversation("t2", [note])], work)

        XCTAssertNil(center.stranger(key("t1"), holding: held[key("t1")]))

        await judge([work])
        XCTAssertEqual(center.stranger(key("t1"), holding: held[key("t1")]), "bo@other.example")
        XCTAssertNil(center.stranger(key("t2"), holding: held[key("t2")]))

        let later = replyFrom("cy@third.example", subject: "Re: Plan", daysAgo: 0, row: "mid:<t@x>")
        await set([conversation("t1", [opening, ana, bo, mine, later]), conversation("t2", [note])], work)
        XCTAssertNil(center.stranger(key("t1"), holding: held[key("t1")]))
    }

    func testAConversationThatGainedMailKeepsItsPlacementButNothingElse() async {
        let reply = sent(to: "billing@vendor.example", subject: "Re: Invoice", daysAgo: 0, row: "mid:<r@x>")
        let hello = replyFrom("dee@friend.example", subject: "Hello", daysAgo: 0, row: "mid:<h@x>")
        await set([conversation("t1", invoice.messages + [reply])], work)
        XCTAssertFalse(center.hasJudged(accountID: work.id))
        XCTAssertNil(center.placement(key("t1")))

        await judge([work])
        XCTAssertTrue(center.hasJudged(accountID: work.id))
        XCTAssertFalse(center.hasJudged(accountID: home.id))
        XCTAssertEqual(center.placement(key("t1")), true)

        let later = replyFrom("billing@vendor.example", subject: "Re: Invoice", daysAgo: 0, row: "mid:<l@x>")
        await set([conversation("t1", invoice.messages + [reply, later]), conversation("t2", [hello])], work)
        XCTAssertNil(judged("t1"))
        XCTAssertNil(center.stranger(key("t1"), holding: held[key("t1")]))
        XCTAssertEqual(center.placement(key("t1")), true)
        XCTAssertNil(center.placement(key("t2")))
    }

    private func invoiceThread() -> ZirbeCore.Thread {
        let message = Message(messageID: "<a@x>", subject: "Re: Invoice", from: Participant(address: "billing@vendor.example"))
        return ZirbeCore.Thread(id: "t1", subject: "Invoice", messages: [message], participants: [], lastActivity: nil)
    }

    func testALinkInAJudgedMessageNamesItsSenderAndWarnings() async {
        await set([invoice], work)
        await judge([work])
        let source = center.linkSource(messageID: "mid:<a@x>", in: invoiceThread(), accountID: work.id)
        XCTAssertEqual(source.sender, "billing@vendor.example")
        guard case .message(let warnings?) = source.origin else { return XCTFail("\(source.origin)") }
        XCTAssertEqual(warnings, [.fakeReply])
    }

    func testALinkFromAMessageThatCannotBeFoundCountsAsFromASenderNotYetJudged() async throws {
        try center.lists.lists.approve("garden.example")
        await set([invoice], work)
        await judge([work])
        let source = center.linkSource(messageID: "mid:<gone@x>", in: invoiceThread(), accountID: work.id)
        XCTAssertNil(source.sender)
        guard case .message(nil) = source.origin else { return XCTFail("\(source.origin)") }
        let link = try XCTUnwrap(source.marks.judge(href: "https://shop.example/a", text: ""))
        XCTAssertTrue(LinkPanelButtons(link: link, from: source.origin).warned)
        XCTAssertFalse(LinkPanelButtons(link: link, from: source.origin).buttons.contains(.approve))
        let approved = try XCTUnwrap(source.marks.judge(href: "https://garden.example/a", text: ""))
        XCTAssertTrue(LinkPanelButtons.opensAtOnce(approved, from: source.origin))
    }

    func testALinkOfferedByAWarnedMessageNamesItsSenderNeverOpensAtOnceAndIsNotOfferedForApproval() async throws {
        try center.lists.lists.approve("zoom.us")
        await set([invoice], work)
        await judge([work])
        let source = center.linkSource(messageID: "mid:<a@x>", in: invoiceThread(), accountID: work.id)
        let offered = source.origin.offeredOutsidePage
        XCTAssertEqual(source.sender, "billing@vendor.example")
        guard case .offered(let warnings?) = offered else { return XCTFail("\(offered)") }
        XCTAssertEqual(warnings, [.fakeReply])

        let approved = try XCTUnwrap(source.marks.judge(href: "https://zoom.us/j/4471", text: ""))
        XCTAssertTrue(LinkPanelButtons.opensAtOnce(approved, from: source.origin))
        XCTAssertFalse(LinkPanelButtons.opensAtOnce(approved, from: offered))

        let link = try XCTUnwrap(source.marks.judge(href: "https://meet-portal.example/j/123", text: ""))
        let panel = LinkPanelButtons(link: link, from: offered)
        XCTAssertTrue(panel.warned)
        XCTAssertFalse(panel.buttons.contains(.approve))
        XCTAssertEqual(panel.apart, [.openAnyway])
    }

    func testApprovingASiteOpensItsLinksAtOnceAndARefusedSiteChangesNothing() async throws {
        await set([invoice], work)
        await judge([work])
        let link = { try XCTUnwrap(self.center.linkSource(messageID: "mid:<a@x>", in: self.invoiceThread(), accountID: self.work.id).marks.judge(href: "https://shop.vendor.example/pay", text: "")) }
        XCTAssertFalse(try link().opensAtOnce)

        let site = try XCTUnwrap(try link().approve)
        try center.lists.lists.approve(site)
        await settle()
        XCTAssertTrue(try link().opensAtOnce)
        let source = center.linkSource(messageID: "mid:<a@x>", in: invoiceThread(), accountID: work.id)
        XCTAssertTrue(LinkPanelButtons.opensAtOnce(try link(), from: source.origin))

        let before = center.lists.lists
        XCTAssertThrowsError(try center.lists.lists.approve("github.io")) { error in
            XCTAssertEqual(error as? Broad, .publicSuffix)
        }
        XCTAssertEqual(center.lists.lists, before)
        await settle()
        XCTAssertTrue(try link().opensAtOnce)
    }

    func testAMessageIsKnownForImagesOnlyOnceJudgedWithoutWarnings() async throws {
        await set([invoice], work)
        XCTAssertFalse(center.knownForImages(.knownSenders, messageID: "mid:<a@x>", in: invoiceThread(), accountID: work.id))
        XCTAssertTrue(center.knownForImages(.always, messageID: "mid:<a@x>", in: invoiceThread(), accountID: work.id))
        await judge([work])
        XCTAssertFalse(center.knownForImages(.knownSenders, messageID: "mid:<a@x>", in: invoiceThread(), accountID: work.id))

        try center.lists.lists.know("vendor.example")
        await settle()
        XCTAssertTrue(center.knownForImages(.knownSenders, messageID: "mid:<a@x>", in: invoiceThread(), accountID: work.id))
        XCTAssertFalse(center.knownForImages(.never, messageID: "mid:<a@x>", in: invoiceThread(), accountID: work.id))
        let policy = center.imagePolicy(.knownSenders, messageID: "mid:<a@x>", in: invoiceThread(), account: work, pressed: .neither)
        XCTAssertEqual(policy, ImagePolicy(all: true, sites: [], recipient: Recipient(["me@example.com"])))
        let hidden = center.imagePolicy(.always, messageID: "mid:<a@x>", in: invoiceThread(), account: work, pressed: .hide)
        XCTAssertFalse(hidden.all)
    }

    func testTheTrackerRulesForAnAccountAreTheRulesForItsAddresses() async throws {
        await set([invoice], work)
        let policy = center.imagePolicy(.always, messageID: "mid:<a@x>", in: invoiceThread(), account: work, pressed: .neither)
        let rules = trackerBlockRules(Recipient(["me@example.com"]))
        XCTAssertEqual(center.trackerBlockRules(for: policy.recipient), rules)
        XCTAssertEqual(center.trackerBlockRules(for: policy.recipient), rules)
        var aliased = work
        aliased.aliases = ["me@other.example"]
        let aliasedPolicy = center.imagePolicy(.always, messageID: "mid:<a@x>", in: invoiceThread(), account: aliased, pressed: .neither)
        XCTAssertEqual(aliasedPolicy.recipient, Recipient(["me@example.com", "me@other.example"]))
        XCTAssertEqual(center.trackerBlockRules(for: aliasedPolicy.recipient), trackerBlockRules(Recipient(["me@example.com", "me@other.example"])))
        XCTAssertEqual(center.trackerBlockRules(for: Recipient(["else@x.example"])), trackerBlockRules(Recipient(["else@x.example"])))
    }

    func testImageOffersNameTheSenderOnlyWhenItsMessageIsUnwarnedAndNotTheUsers() async throws {
        await set([invoice], work)
        await judge([work])
        let none = ImagePolicy(all: false, sites: [], recipient: Recipient([]))
        let warned = center.imageOffers(messageID: "mid:<a@x>", in: invoiceThread(), account: work, policy: none, hosts: ["img.vendor.example"])
        XCTAssertEqual(warned, [.site("vendor.example")])

        try center.lists.lists.know("vendor.example")
        await settle()
        let offers = center.imageOffers(messageID: "mid:<a@x>", in: invoiceThread(), account: work, policy: none, hosts: [])
        XCTAssertEqual(offers, [.sender("billing@vendor.example"), .sender("vendor.example")])

        let mine = ZirbeCore.Thread(
            id: "t1", subject: "Invoice",
            messages: [Message(messageID: "<a@x>", subject: "Re: Invoice", from: Participant(address: "me@example.com"))],
            participants: [], lastActivity: nil
        )
        XCTAssertEqual(center.imageOffers(messageID: "mid:<a@x>", in: mine, account: work, policy: none, hosts: []), [])
    }

    func testALinkFromOutsideAMessageHasNoSender() {
        let source = center.linkSource(messageID: nil, in: invoiceThread(), accountID: work.id)
        XCTAssertNil(source.sender)
        guard case .outside = source.origin else { return XCTFail("\(source.origin)") }
    }

    func testAPagesMarksChangeWhenItsSenderVouchesAndNotOnAnUnrelatedChange() async throws {
        let marks = { self.center.linkSource(messageID: "mid:<a@x>", in: self.invoiceThread(), accountID: self.work.id).marks }
        let unjudged = marks()
        XCTAssertNil(unjudged.sites.vouched)

        try center.lists.lists.know("billing@vendor.example")
        await set([invoice], work)
        await judge([work])
        let vouched = marks()
        XCTAssertEqual(vouched.sites.vouched, "vendor.example")
        XCTAssertNotEqual(vouched, unjudged)

        let hello = replyFrom("dee@friend.example", subject: "Hello", daysAgo: 0, row: "mid:<h@x>")
        await set([invoice, conversation("t2", [hello])], work)
        await judge([work])
        XCTAssertNotNil(judged("t2"))
        XCTAssertEqual(marks(), vouched)

        try center.lists.lists.approve("garden.example")
        await settle()
        XCTAssertNotEqual(marks(), vouched)
    }
}
