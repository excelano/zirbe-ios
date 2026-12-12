// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)
//
// The Text Messages filter: a conversation with written text from a person, as
// zirbe-desktop's text_messages_are_written_text_from_people admits it.

import GRDB
import XCTest
import ZirbeMail
import ZirbeTrust
@testable import ZirbeCore

final class TextMessagesTests: XCTestCase {
    private let account = Account(emailAddress: "me@x.com", imapHost: "imap.x.com", smtpHost: "smtp.x.com")
    private let login = MailLogin.password("pw")
    private var store: MailStore!

    override func setUp() async throws {
        store = try MailStore()
        try await store.upsert(account)
        try await store.upsert(Mailbox(accountID: account.id, name: "INBOX", role: .inbox))
    }

    private func envelope(
        _ subject: String,
        uid: UInt32,
        types: [String],
        listID: String? = nil,
        unsubscribe: [String] = []
    ) -> MailEnvelope {
        MailEnvelope(
            uid: uid,
            subject: subject,
            from: "Pat <pat@x.com>",
            to: ["me@x.com"],
            date: Date(timeIntervalSince1970: TimeInterval(uid) * 60),
            messageID: "<\(uid)@x>",
            parts: types.map { EnvelopePart(mimeType: $0) },
            listID: listID,
            unsubscribe: unsubscribe,
            listHeaders: listID != nil || !unsubscribe.isEmpty
        )
    }

    private func saved(_ envelopes: [MailEnvelope]) async throws -> [Message] {
        let messages = envelopes.map { Message($0, in: "INBOX") }
        try await store.save(messages, accountID: account.id, mailboxName: "INBOX")
        return messages
    }

    private func admitted() async throws -> Set<String> {
        try await store.rethread(accountID: account.id)
        let summaries = try await store.threadSummaries(accountID: account.id)
        return Set(summaries.filter { InboxFilter.text.includes($0) }.map(\.subject))
    }

    func testTheFilterAdmitsWrittenTextAndNothingElse() async throws {
        let messages = try await saved([
            envelope("Note", uid: 1, types: ["text/html"]),
            envelope("Plain with audio", uid: 2, types: ["text/plain", "audio/mp4"]),
            envelope("Newsletter", uid: 3, types: ["text/html"], listID: "news.x.com", unsubscribe: ["mailto:u@x.com"]),
            envelope("Designed", uid: 4, types: ["text/html"]),
            envelope("Memo", uid: 5, types: ["audio/mp4"]),
        ])
        try await store.setDesigned([messages[3].id: true], accountID: account.id)

        let found = try await admitted()

        XCTAssertEqual(found, ["Note", "Plain with audio"])
    }

    func testAListMessageIsNotWrittenTextWhateverItsKinds() {
        var message = Message(kinds: [.plainText])
        XCTAssertTrue(message.isTextMessage)
        message.isListMail = true
        XCTAssertFalse(message.isTextMessage)
        message.isListMail = false
        message.kinds = [.formattedText, .newsletters]
        XCTAssertFalse(message.isTextMessage)
    }

    func testABodyJudgedDesignedTakesItsConversationOutOfTheFilterAtOnce() async throws {
        let messages = try await saved([envelope("Note", uid: 1, types: ["text/html"])])
        let before = try await admitted()
        XCTAssertEqual(before, ["Note"])

        try await store.storeBodies([messages[0].id: FetchedBody(text: "Hi", hasHTML: true, designed: true)], accountID: account.id)

        let summaries = try await store.threadSummaries(accountID: account.id)
        XCTAssertFalse(InboxFilter.text.includes(try XCTUnwrap(summaries.first)))
        let held = try await store.junkSamples(threadIDs: summaries.map(\.id), accountID: account.id)
        XCTAssertEqual(held.map(\.designed), [true])
    }

    func testAHeaderResaveKeepsWhatItsBodyWasJudged() async throws {
        let messages = try await saved([envelope("Note", uid: 1, types: ["text/html"])])
        try await store.storeBodies([messages[0].id: FetchedBody(text: "Hi", hasHTML: true, designed: true)], accountID: account.id)

        _ = try await saved([envelope("Note", uid: 1, types: ["text/html"])])

        let found = try await admitted()
        XCTAssertEqual(found, [])
    }

    func testABodyWithNoHTMLLeavesWhatWasJudged() async throws {
        let messages = try await saved([envelope("Note", uid: 1, types: ["text/html"])])
        try await store.setDesigned([messages[0].id: true], accountID: account.id)

        try await store.storeBodies([messages[0].id: FetchedBody(text: "Hi", hasHTML: false)], accountID: account.id)
        try await store.rethread(accountID: account.id)

        let summaries = try await store.threadSummaries(accountID: account.id)
        let held = try await store.junkSamples(threadIDs: summaries.map(\.id), accountID: account.id)
        XCTAssertEqual(held.map(\.designed), [true])
    }

    func testSyncDoesNotDownloadTheHTMLOfListMail() async throws {
        let server = FakeMailServer()
        let sync = SyncService(
            account: account, store: store, engine: server, sender: FakeMailSender(),
            junkFilter: JunkFilterStore(filter: JunkFilter())
        )
        await server.add(envelope("List", uid: 1, types: ["text/html"], listID: "news.x.com"))
        await server.add(envelope("Offer", uid: 2, types: ["text/html"], unsubscribe: ["mailto:u@x.com"]))
        await server.add(envelope("Note", uid: 3, types: ["text/html"]))

        _ = try await sync.syncInbox(login: login)

        let requested = await server.wholeHTMLRequests
        XCTAssertEqual(requested, [[3]])
    }

    func testTheSweepJudgesMailCachedBeforeDesignWasJudged() async throws {
        let training = FakeMailServer()
        let written = envelope("Note", uid: 1, types: ["text/html"])
        let shop = envelope("Receipt", uid: 2, types: ["text/html"])
        let words = envelope("Words", uid: 3, types: ["text/plain"])
        let list = envelope("List", uid: 4, types: ["text/html"], listID: "news.x.com")
        for old in [written, shop, words, list] { await training.add(old) }
        let offer = #"<p>Winter range.</p><img src="https://cdn.example.com/hero.jpg" width="600">"#
        await training.setFilterPart(FilterPart(text: offer, html: true, wholeHTML: offer), in: "INBOX", uid: 2)
        await training.setFilterPart(FilterPart(text: "<p>Lunch?</p>", html: true, wholeHTML: "<p>Lunch?</p>"), in: "INBOX", uid: 1)
        _ = try await saved([written, shop, words, list])
        try await store.rethread(accountID: account.id)
        try await store.setJunkTrained(true, accountID: account.id)
        let before = try await store.threadSummaries(accountID: account.id)
        XCTAssertEqual(Set(before.filter { InboxFilter.text.includes($0) }.map(\.subject)), ["Note", "Receipt", "Words"])
        let sync = SyncService(
            account: account, store: store, engine: FakeMailServer(), sender: FakeMailSender(),
            junkFilter: JunkFilterStore(filter: JunkFilter()), trainingEngine: { training }
        )

        await sync.startFirstTraining(login: login)
        await sync.waitForFirstTraining()

        let after = try await store.threadSummaries(accountID: account.id)
        XCTAssertEqual(Set(after.filter { InboxFilter.text.includes($0) }.map(\.subject)), ["Note", "Words"])
        let requested = await training.wholeHTMLRequests
        XCTAssertEqual(requested, [[1, 2]])
        let pending = try await store.designedToJudge(accountID: account.id, limit: 10)
        XCTAssertTrue(pending.isEmpty)
    }

    func testASyncJudgesTheHTMLOfNewInboxMailFromOthersAndKeepsTheJunkTokens() async throws {
        let server = FakeMailServer()
        let sync = SyncService(
            account: account, store: store, engine: server, sender: FakeMailSender(),
            junkFilter: JunkFilterStore(filter: JunkFilter())
        )
        await server.add(envelope("Offer", uid: 1, types: ["text/html"]))
        await server.add(envelope("Note", uid: 2, types: ["text/html"]))
        await server.add(envelope("Words", uid: 3, types: ["text/plain"]))
        let offer = #"<p>Winter range.</p><img src="https://cdn.example.com/hero.jpg" width="600">"#
        await server.setFilterPart(FilterPart(text: offer, html: true, wholeHTML: offer), in: "INBOX", uid: 1)
        await server.setFilterPart(FilterPart(text: "<p>Lunch?</p>", html: true, wholeHTML: "<p>Lunch?</p>"), in: "INBOX", uid: 2)
        await server.setFilterPart(FilterPart(text: "Hello", html: false), in: "INBOX", uid: 3)

        let summaries = try await sync.syncInbox(login: login)

        XCTAssertEqual(Set(summaries.filter { InboxFilter.text.includes($0) }.map(\.subject)), ["Note", "Words"])
        let requested = await server.wholeHTMLRequests
        XCTAssertEqual(requested, [[1, 2]])
        let held = try await store.junkSamples(threadIDs: summaries.map(\.id), accountID: account.id)
        XCTAssertTrue(held.allSatisfy { !$0.junkTokens.isEmpty })
    }
}

final class TextMessagesMigrationTests: XCTestCase {
    func testUpgradeMarksTheConversationsHoldingWrittenText() throws {
        let dbQueue = try DatabaseQueue()
        try MailStore.migrator.migrate(dbQueue, upTo: "v41-junk-filter")
        try dbQueue.write { db in
            for (id, kinds, listMail) in [
                ("written", #"["formattedText"]"#, 0),
                ("list", #"["formattedText","newsletters"]"#, 1),
                ("memo", #"["audio"]"#, 0),
            ] as [(String, String, Int)] {
                try db.execute(
                    sql: """
                        INSERT INTO thread (id, accountID, subject, isUnread, messageCount, participants, isFlagged, media)
                        VALUES (?, 'acct', ?, 0, 1, '[]', 0, 0)
                        """,
                    arguments: [id, id]
                )
                try db.execute(
                    sql: """
                        INSERT INTO message
                            (id, accountID, mailboxName, referenceIDs, toParticipants, ccParticipants,
                             flags, hasHTML, attachments, sendState, media, threadID, kinds, listMail)
                        VALUES (?, 'acct', 'INBOX', '[]', '[]', '[]', '[]', 0, '[]', 'sent', 0, ?, ?, ?)
                        """,
                    arguments: [id, id, kinds, listMail]
                )
            }
        }

        try MailStore.migrator.migrate(dbQueue)

        try dbQueue.read { db in
            let held = try String.fetchSet(db, sql: "SELECT id FROM thread WHERE hasTextMessage")
            XCTAssertEqual(held, ["written"])
        }
    }
}
