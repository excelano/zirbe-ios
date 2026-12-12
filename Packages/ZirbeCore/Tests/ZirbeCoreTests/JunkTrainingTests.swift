// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)
//
// The junk filter's feed on a device: the tokens a synced message holds, Junk
// and Not Junk training the one filter file, and each account's first training.

import XCTest
import ZirbeTrust
import ZirbeMail
@testable import ZirbeCore

final class JunkTrainingTests: XCTestCase {
    private let account = Account(emailAddress: "me@x.com", imapHost: "imap.x.com", smtpHost: "smtp.x.com")
    private let login = MailLogin.password("pw")
    private let longAgo = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 - 3 * 86_400).rounded())

    private var store: MailStore!
    private var server: FakeMailServer!
    private var trainingServer: FakeMailServer!
    private var filterURL: URL!
    private var filter: JunkFilterStore!
    private var sync: SyncService!

    override func setUp() async throws {
        store = try MailStore()
        server = FakeMailServer()
        trainingServer = FakeMailServer()
        filterURL = FileManager.default.temporaryDirectory.appendingPathComponent("junk-\(UUID().uuidString).json")
        try await start()
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: filterURL)
    }

    private func start() async throws {
        filter = JunkFilterStore(url: filterURL)
        sync = makeSync(filter: filter)
        try await store.upsert(account)
    }

    private func makeSync(filter: JunkFilterStore) -> SyncService {
        SyncService(
            account: account, store: store, engine: server, sender: FakeMailSender(),
            junkFilter: filter, trainingEngine: { [trainingServer] in trainingServer! }
        )
    }

    private func mail(
        _ subject: String,
        id: String,
        from: String = "Pat <pat@x.com>",
        inReplyTo: String? = nil,
        minutes: Int = 0,
        arrived: Date? = nil,
        spam: [String: String] = [:]
    ) -> MailEnvelope {
        MailEnvelope(
            subject: subject,
            from: from,
            to: ["me@x.com"],
            date: Date(timeIntervalSince1970: TimeInterval(minutes * 60)),
            arrived: arrived,
            messageID: id,
            inReplyTo: inReplyTo,
            references: inReplyTo.map { [$0] } ?? [],
            spamHeaders: spam
        )
    }

    private func key(_ id: String) -> String { "id:" + id }

    private func samples(_ summaries: [ThreadSummary]) async throws -> [Message] {
        try await store.junkSamples(threadIDs: summaries.map(\.id), accountID: account.id)
    }

    // MARK: Tokens

    func testASyncedMessageHoldsItsFilterTokensAndArrival() async throws {
        await server.add(mail("Offer", id: "<a@x>", arrived: longAgo, spam: ["x-spam-flag": "YES"]))
        await server.setFilterPart(FilterPart(text: "Cheap watches today", html: false), in: "INBOX", uid: 1)

        let held = try await samples(sync.syncInbox(login: login))

        let message = try XCTUnwrap(held.first)
        XCTAssertTrue(message.junkTokens.contains("spam-flag:yes"))
        XCTAssertTrue(message.junkTokens.contains("watches"))
        XCTAssertEqual(message.arrived, longAgo)
    }

    func testAnHTMLOnlyMessageIsTokenizedFromItsHTML() async throws {
        await server.add(mail("Offer", id: "<a@x>"))
        let page = "<p>Visit <a href=\"https://shop.example.com/x\">here</a></p><script>zzzscript()</script>"
        await server.setFilterPart(FilterPart(text: page, html: true), in: "INBOX", uid: 1)

        let held = try await samples(sync.syncInbox(login: login))

        let tokens = try XCTUnwrap(held.first).junkTokens
        XCTAssertTrue(tokens.contains("url:example.com"))
        XCTAssertFalse(tokens.contains { $0.contains("zzzscript") })
    }

    func testAMessageWithNoReadableTextPartIsTokenizedFromItsHeaders() async throws {
        await server.add(mail("Offer", id: "<a@x>"))

        let held = try await samples(sync.syncInbox(login: login))

        let tokens = try XCTUnwrap(held.first).junkTokens
        XCTAssertTrue(tokens.contains("from:pat@x.com"))
        XCTAssertTrue(tokens.contains("subject:offer"))
    }

    func testACacheWrittenBeforeTokensLoads() async throws {
        let old = Message(messageID: "<old@x>", uid: 1, subject: "Old", from: Participant(address: "pat@x.com"), date: Date(timeIntervalSince1970: 60))
        try await store.upsert(Mailbox(accountID: account.id, name: "INBOX", role: .inbox))
        try await store.save([old], accountID: account.id, mailboxName: "INBOX")
        try await store.rethread(accountID: account.id)

        let held = try await samples(store.threadSummaries(accountID: account.id))

        XCTAssertEqual(held.count, 1)
        XCTAssertEqual(held.first?.junkTokens, [])
        XCTAssertNil(held.first?.arrived)
    }

    func testNewInboxMailGetsItsFilterTokensAtSync() async throws {
        await server.add(mail("First", id: "<a@x>"))
        try await sync.syncInbox(login: login)
        await server.add(mail("Second", id: "<b@x>", minutes: 1))
        await server.setFilterPart(FilterPart(text: "Lottery winnings", html: false), in: "INBOX", uid: 2)
        let before = await server.filterFetches.count

        let held = try await samples(sync.syncInbox(login: login))

        let fetches = await server.filterFetches
        XCTAssertEqual(fetches[before...].filter { $0.mailbox == "INBOX" }.first?.uids, [2])
        XCTAssertTrue(try XCTUnwrap(held.first { $0.messageID == "<b@x>" }).junkTokens.contains("lottery"))
    }

    func testAnInboxMessageFromTheUsersOwnAddressHoldsItsTokensForTheVerdict() async throws {
        await server.add(mail("Prize", id: "<a@x>", from: "Me <me@x.com>"))
        await server.setFilterPart(FilterPart(text: "Lottery winnings", html: false), in: "INBOX", uid: 1)

        try await sync.syncInbox(login: login)

        let fetches = await server.filterFetches
        XCTAssertEqual(fetches.filter { $0.mailbox == "INBOX" }.first?.uids, [1])
        let facts = try await store.trustFacts(accountID: account.id)
        let message = try XCTUnwrap(facts.first?.messages.last)
        XCTAssertTrue(message.junkTokens.contains("lottery"))
    }

    // MARK: Junk and Not Junk

    func testJunkTrainsTheConversationsMessagesFromOthersAsJunk() async throws {
        await server.add(mail("Plan", id: "<a@x>"))
        await server.add(mail("Re: Plan", id: "<b@x>", from: "me@x.com", inReplyTo: "<a@x>", minutes: 1))
        let summaries = try await sync.syncInbox(login: login)

        try await sync.junk(threadIDs: summaries.map(\.id), login: login)

        let theirs = await filter.trained(key: key("<a@x>"))
        let mine = await filter.trained(key: key("<b@x>"))
        XCTAssertEqual(theirs, .junk)
        XCTAssertNil(mine)
    }

    func testNotJunkInTheJunkFolderMovesBackToInboxAndTrainsGood() async throws {
        await server.add(mail("Receipt", id: "<a@x>"), to: "Junk")
        try await sync.discoverFolders(login: login)
        let summaries = try await sync.syncFolder(mailbox: "Junk", role: .junk, login: login)

        try await sync.notJunk(threadIDs: summaries.map(\.id), login: login)

        let moves = await server.calls(.move)
        XCTAssertEqual(moves, [.move(mailbox: "Junk", uids: [1], to: "INBOX")])
        let inbox = await server.messages(in: "INBOX").map(\.subject)
        let junk = await server.uids(in: "Junk")
        XCTAssertEqual(inbox, ["Receipt"])
        XCTAssertTrue(junk.isEmpty)
        let trained = await filter.trained(key: key("<a@x>"))
        XCTAssertEqual(trained, .good)
    }

    func testNotJunkInTheInboxTrainsGoodAndMovesNothing() async throws {
        await server.add(mail("Receipt", id: "<a@x>"))
        try await sync.discoverFolders(login: login)
        let summaries = try await sync.syncInbox(login: login)

        try await sync.notJunk(threadIDs: summaries.map(\.id), login: login)

        let moves = await server.calls(.move)
        XCTAssertTrue(moves.isEmpty)
        let trained = await filter.trained(key: key("<a@x>"))
        XCTAssertEqual(trained, .good)
    }

    func testTheFilterSurvivesARestart() async throws {
        await server.add(mail("Offer", id: "<a@x>"))
        let summaries = try await sync.syncInbox(login: login)
        try await sync.junk(threadIDs: summaries.map(\.id), login: login)

        let restarted = JunkFilterStore(url: filterURL)

        let trained = await restarted.trained(key: key("<a@x>"))
        XCTAssertEqual(trained, .junk)
    }

    func testBlockingMovesDoNotTrain() async throws {
        try await store.setBlocked(true, address: "spam@x.com", accountID: account.id)
        await server.add(mail("Deal", id: "<s@x>", from: "Spam <spam@x.com>"))

        try await sync.syncInbox(login: login)

        let trained = await filter.trained(key: key("<s@x>"))
        XCTAssertNil(trained)
    }

    // MARK: First training

    func testFirstTrainingTrainsTheJunkFolderAsJunkAndTheInboxAsGood() async throws {
        for index in 0..<3 { await server.add(mail("Junk \(index)", id: "<j\(index)@x>", arrived: longAgo), to: "Junk") }
        for index in 0..<4 { await server.add(mail("Mail \(index)", id: "<m\(index)@x>", arrived: longAgo)) }
        try await sync.discoverFolders(login: login)

        try await syncAndTrain()

        for index in 0..<3 {
            let trained = await filter.trained(key: key("<j\(index)@x>"))
            XCTAssertEqual(trained, .junk)
        }
        for index in 0..<4 {
            let trained = await filter.trained(key: key("<m\(index)@x>"))
            XCTAssertEqual(trained, .good)
        }
        let done = try await store.isJunkTrained(accountID: account.id)
        XCTAssertTrue(done)
    }

    func testFirstTrainingTakesTheNewestFiveHundredOfEach() async throws {
        for index in 0..<520 { await server.add(mail("Junk \(index)", id: "<j\(index)@x>", arrived: longAgo), to: "Junk") }
        try await sync.discoverFolders(login: login)

        try await syncAndTrain()

        var trained: [Int] = []
        for index in 0..<520 where await filter.trained(key: key("<j\(index)@x>")) == .junk { trained.append(index) }
        XCTAssertEqual(trained, Array(20..<520))
    }

    func testFirstTrainingLeavesOutWarnedBlockedAndUnsettledInboxMail() async throws {
        try await store.setBlocked(true, address: "spam@x.com", accountID: account.id)
        await server.add(mail("Plan", id: "<ok@x>", arrived: longAgo))
        await server.add(mail("Verify", id: "<w@x>", from: "PayPal <help@evil-mail.example>", arrived: longAgo))
        await server.add(mail("Deal", id: "<b@x>", from: "Spam <Spam@X.com>", arrived: longAgo))
        await server.add(mail("New", id: "<n@x>", arrived: Date()))
        await server.add(mail("Undated", id: "<u@x>"))

        try await syncAndTrain()

        let ok = await filter.trained(key: key("<ok@x>"))
        XCTAssertEqual(ok, .good)
        for left in ["<w@x>", "<n@x>", "<u@x>"] {
            let trained = await filter.trained(key: key(left))
            XCTAssertNil(trained, left)
        }
        let blockedClass = await filter.trained(key: key("<b@x>"))
        XCTAssertNotEqual(blockedClass, .good)
    }

    func testFirstTrainingWithoutAJunkFolderTrainsGoodOnlyOnce() async throws {
        await server.removeFolder("Junk")
        await server.add(mail("Plan", id: "<ok@x>", arrived: longAgo))
        try await syncAndTrain()
        let connections = await trainingServer.calls(.connect).count

        try await syncAndTrain()

        let trained = await filter.trained(key: key("<ok@x>"))
        XCTAssertEqual(trained, .good)
        let done = try await store.isJunkTrained(accountID: account.id)
        XCTAssertTrue(done)
        let after = await trainingServer.calls(.connect).count
        XCTAssertEqual(after, connections)
    }

    func testFirstTrainingFindsTheJunkFolderWhenNoFoldersWereDiscovered() async throws {
        await server.add(mail("Offer", id: "<j@x>", arrived: longAgo), to: "Junk")
        await server.add(mail("Plan", id: "<ok@x>", arrived: longAgo))

        try await sync.syncInbox(login: login)
        await train()

        let junk = await filter.trained(key: key("<j@x>"))
        let good = await filter.trained(key: key("<ok@x>"))
        XCTAssertEqual(junk, .junk)
        XCTAssertEqual(good, .good)
    }

    func testFirstTrainingIsNotMarkedDoneWhenFoldersCannotBeListed() async throws {
        await server.add(mail("Plan", id: "<ok@x>", arrived: longAgo))
        await trainingServer.fail(.listMailboxes)

        try await syncAndTrain()

        let done = try await store.isJunkTrained(accountID: account.id)
        XCTAssertFalse(done)
        let trained = await filter.trained(key: key("<ok@x>"))
        XCTAssertNil(trained)
    }

    func testAFailedFirstTrainingIsNotRepeatedInTheSameSession() async throws {
        await server.add(mail("Plan", id: "<ok@x>", arrived: longAgo))
        await trainingServer.fail(.listMailboxes)
        try await syncAndTrain()
        await trainingServer.succeed(.listMailboxes)

        await train()
        let done = try await store.isJunkTrained(accountID: account.id)
        XCTAssertFalse(done)

        try await start()
        await train()
        let later = try await store.isJunkTrained(accountID: account.id)
        XCTAssertTrue(later)
    }

    func testFirstTrainingSavesTheFilterFileEvenWhenNothingWasTrained() async throws {
        try await syncAndTrain()

        XCTAssertTrue(FileManager.default.fileExists(atPath: filterURL.path))
        let done = try await store.isJunkTrained(accountID: account.id)
        XCTAssertTrue(done)
    }

    func testFirstTrainingSavesAsItGoesSoAnInterruptedRunKeepsWhatItLearned() async throws {
        for index in 0..<150 { await server.add(mail("Mail \(index)", id: "<m\(index)@x>", arrived: longAgo)) }
        try await sync.syncInbox(login: login)
        await trainingServer.fail(.fetchFilterParts, after: 1)

        await train()

        let done = try await store.isJunkTrained(accountID: account.id)
        XCTAssertFalse(done)
        let restarted = JunkFilterStore(url: filterURL)
        let kept = await restarted.trained(key: key("<m0@x>"))
        let lost = await restarted.trained(key: key("<m149@x>"))
        XCTAssertEqual(kept, .good)
        XCTAssertNil(lost)
    }

    func testMailWithNoSenderCountsAsSomeoneElses() async throws {
        await server.add(MailEnvelope(subject: "Offer", to: ["me@x.com"], arrived: longAgo, messageID: "<n@x>"), to: "Junk")
        try await sync.discoverFolders(login: login)

        try await syncAndTrain()

        let trained = await filter.trained(key: key("<n@x>"))
        XCTAssertEqual(trained, .junk)
    }

    func testJunkMovesTheMailEvenWhenTheFilterCannotBeSaved() async throws {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("none-\(UUID().uuidString)/filter.json")
        sync = makeSync(filter: JunkFilterStore(url: missing))
        await server.add(mail("Offer", id: "<a@x>"))
        let summaries = try await sync.syncInbox(login: login)

        try await sync.junk(threadIDs: summaries.map(\.id), login: login)

        let junk = await server.messages(in: "Junk").map(\.subject)
        XCTAssertEqual(junk, ["Offer"])
    }

    func testJunkMovesTheMailEvenWhenItsTokensCannotBeRead() async throws {
        await server.add(mail("Offer", id: "<a@x>"))
        await server.failNext(.fetchFilterParts)
        let summaries = try await sync.syncInbox(login: login)
        await server.fail(.fetchEnvelopes)

        try await sync.junk(threadIDs: summaries.map(\.id), login: login)

        let junk = await server.messages(in: "Junk").map(\.subject)
        XCTAssertEqual(junk, ["Offer"])
    }

    func testFirstTrainingFetchesDoNotJoinTheInboxCache() async throws {
        await server.add(mail("Plan", id: "<ok@x>", arrived: longAgo))
        await server.add(mail("Offer", id: "<j@x>", arrived: longAgo), to: "Junk")
        try await sync.discoverFolders(login: login)

        try await syncAndTrain()

        let held = try await store.threadSummaries(accountID: account.id).map(\.subject)
        XCTAssertEqual(held, ["Plan"])
    }

    func testACorruptFilterFileStartsEmptyAndRetrains() async throws {
        await server.add(mail("Plan", id: "<ok@x>", arrived: longAgo))
        try await syncAndTrain()
        try Data("{\"junk\":".utf8).write(to: filterURL)

        try await start()
        let empty = await filter.trained(key: key("<ok@x>"))
        XCTAssertNil(empty)
        try await syncAndTrain()

        let again = await filter.trained(key: key("<ok@x>"))
        XCTAssertEqual(again, .good)
    }

    func testFirstTrainingResumesAfterARestartWhenItDidNotFinish() async throws {
        await server.add(mail("Offer", id: "<j@x>", arrived: longAgo), to: "Junk")
        await server.add(mail("Plan", id: "<ok@x>", arrived: longAgo))
        try await sync.discoverFolders(login: login)
        await trainingServer.fail(.fetchFilterParts, in: "Junk")

        try await syncAndTrain()

        let unfinished = try await store.isJunkTrained(accountID: account.id)
        XCTAssertFalse(unfinished)
        await trainingServer.succeed(.fetchFilterParts)
        try await start()
        try await syncAndTrain()

        let done = try await store.isJunkTrained(accountID: account.id)
        XCTAssertTrue(done)
        let junk = await filter.trained(key: key("<j@x>"))
        XCTAssertEqual(junk, .junk)
    }

    func testStartingFirstTrainingReturnsBeforeItHasRun() async throws {
        await server.add(mail("Plan", id: "<ok@x>", arrived: longAgo))
        try await sync.syncInbox(login: login)
        await trainingServer.loadFolders(from: server)

        await sync.startFirstTraining(login: login)

        let connects = await trainingServer.calls(.connect)
        XCTAssertTrue(connects.isEmpty)
        let early = try await store.isJunkTrained(accountID: account.id)
        XCTAssertFalse(early)
        await sync.waitForFirstTraining()
        let done = try await store.isJunkTrained(accountID: account.id)
        XCTAssertTrue(done)
    }

    func testFirstTrainingUsesAConnectionOfItsOwnAndClosesIt() async throws {
        await server.add(mail("Offer", id: "<j@x>", arrived: longAgo), to: "Junk")
        await server.add(mail("Plan", id: "<ok@x>", arrived: longAgo))
        try await sync.discoverFolders(login: login)
        try await sync.syncInbox(login: login)
        let before = await server.calls.count

        await train()

        let own = await trainingServer.calls
        XCTAssertEqual(own.first, .connect(username: "me@x.com"))
        XCTAssertEqual(own.last, .disconnect)
        XCTAssertFalse(own.filter { if case .fetchRecentEnvelopes = $0 { true } else { false } }.isEmpty)
        let after = await server.calls.count
        XCTAssertEqual(after, before)
    }

    func testACancelledFirstTrainingCanStartAgain() async throws {
        await server.add(mail("Plan", id: "<ok@x>", arrived: longAgo))
        try await sync.syncInbox(login: login)
        await trainingServer.loadFolders(from: server)
        await trainingServer.holdNextConnect()
        await sync.startFirstTraining(login: login)
        while await !trainingServer.isHoldingConnect { await Task.yield() }

        await sync.disconnect()
        await trainingServer.release()
        await sync.waitForFirstTraining()

        let unfinished = try await store.isJunkTrained(accountID: account.id)
        XCTAssertFalse(unfinished)
        await train()
        let done = try await store.isJunkTrained(accountID: account.id)
        XCTAssertTrue(done)
    }

    func testCancellingFirstTrainingWaitsUntilItHasEnded() async throws {
        await server.add(mail("Plan", id: "<ok@x>", arrived: longAgo))
        try await sync.syncInbox(login: login)
        await trainingServer.loadFolders(from: server)
        await trainingServer.holdNextConnect()
        await sync.startFirstTraining(login: login)
        while await !trainingServer.isHoldingConnect { await Task.yield() }

        let running = sync!
        let cancelling = Task { await running.cancelFirstTraining() }
        await trainingServer.release()
        await cancelling.value

        let calls = await trainingServer.calls
        XCTAssertEqual(calls.last, .disconnect)
        let unfinished = try await store.isJunkTrained(accountID: account.id)
        XCTAssertFalse(unfinished)
    }

    func testNotJunkMovesTheMailEvenWhenItsTokensCannotBeRead() async throws {
        await server.failNext(.fetchFilterParts)
        await server.add(mail("Receipt", id: "<a@x>"), to: "Junk")
        try await sync.discoverFolders(login: login)
        let summaries = try await sync.syncFolder(mailbox: "Junk", role: .junk, login: login)
        await server.fail(.fetchEnvelopes)

        try await sync.notJunk(threadIDs: summaries.map(\.id), login: login)

        let inbox = await server.messages(in: "INBOX").map(\.subject)
        XCTAssertEqual(inbox, ["Receipt"])
    }

    private func syncAndTrain() async throws {
        try await sync.syncInbox(login: login)
        await train()
    }

    private func train() async {
        await trainingServer.loadFolders(from: server)
        await sync.startFirstTraining(login: login)
        await sync.waitForFirstTraining()
    }
}
