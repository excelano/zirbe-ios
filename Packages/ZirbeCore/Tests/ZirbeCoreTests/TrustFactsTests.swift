// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import XCTest
import GRDB
import ZirbeMail
import ZirbeTrust
@testable import ZirbeCore

final class TrustFactsTests: XCTestCase {
    private let account = Account(emailAddress: "me@example.com", imapHost: "imap.example.com", smtpHost: "smtp.example.com")
    private var store: MailStore!

    override func setUp() async throws {
        store = try MailStore()
        try await store.upsert(account)
        try await store.upsert(Mailbox(accountID: account.id, name: "INBOX", role: .inbox))
        try await store.upsert(Mailbox(accountID: account.id, name: "Sent", role: .sent))
        try await store.upsert(Mailbox(accountID: account.id, name: "Drafts", role: .drafts))
    }

    private func message(
        _ id: String?,
        uid: UInt32? = nil,
        from: Participant,
        to: [String] = [],
        cc: [String] = [],
        subject: String,
        minutes: Int,
        inReplyTo: String? = nil
    ) -> Message {
        Message(
            messageID: id,
            uid: uid,
            inReplyTo: inReplyTo,
            references: inReplyTo.map { [$0] } ?? [],
            subject: subject,
            from: from,
            to: to.map { Participant(address: $0) },
            cc: cc.map { Participant(address: $0) },
            date: Date(timeIntervalSince1970: TimeInterval(minutes * 60))
        )
    }

    private func judged() async throws -> [TrustConversation] {
        let facts = try await store.trustFacts(accountID: account.id)
        let trust = Trust(lists: TrustLists(), book: [], accounts: [TrustAccount(address: account.emailAddress, name: "")])
        return trust.judge(facts).conversations
    }

    private func forgedThenReplied(inSent: Bool) async throws -> [TrustConversation] {
        let forged = message(
            "<forged@x>", uid: 1,
            from: Participant(address: "me@example.com", claimedName: "DocuSign"),
            to: ["cy@stranger.example"], subject: "Please sign", minutes: 2
        )
        try await store.save([forged], accountID: account.id, mailboxName: "INBOX")
        if inSent {
            try await store.save([forged], accountID: account.id, mailboxName: "Sent")
        }
        let reply = message(
            "<b@x>", uid: 2, from: Participant(address: "cy@stranger.example"),
            to: ["me@example.com"], subject: "Re: Invoice", minutes: 1
        )
        try await store.save([reply], accountID: account.id, mailboxName: "INBOX")
        try await store.rethread(accountID: account.id)
        return try await judged()
    }

    private func stacked(_ subject: String) async throws -> [StackedMessage] {
        let summaries = try await store.threadSummaries(accountID: account.id)
        let summary = try XCTUnwrap(summaries.first { $0.subject == subject })
        let thread = try await store.thread(id: summary.key.threadID, accountID: account.id)
        return MessageStack.rows(try XCTUnwrap(thread).messages, ownedBy: account.trustAccount)
    }

    func testForgedMailFromTheUsersAddressHeldOnlyInTheInboxIsDrawnAsSomeoneElsesWithItsAddressAndWarning() async throws {
        let judged = try await forgedThenReplied(inSent: false)
        let warnings = try XCTUnwrap(judged.first { $0.messages.first?.subject == "Please sign" }).messages[0].warnings
        XCTAssertEqual(warnings, [.brand(brand: "DocuSign", domain: "example.com")])
        let row = try await stacked("Please sign")[0]
        XCTAssertFalse(row.isOwn)
        XCTAssertTrue(row.showsAddress(warned: !warnings.isEmpty, noted: false))
    }

    func testTheSentCopyOfTheUsersMailIsDrawnAsTheUsersOwn() async throws {
        _ = try await forgedThenReplied(inSent: true)
        let row = try await stacked("Please sign")[0]
        XCTAssertTrue(row.isOwn)
        XCTAssertFalse(row.showsAddress(warned: false, noted: false))
    }

    func testAnOwnDraftIsDrawnAsAnyonesAndNeverNoted() async throws {
        var draft = message("<draft@x>", uid: 3, from: account.me, to: ["cy@stranger.example"], subject: "Plans", minutes: 1)
        draft.replyTo = [Participant(address: "desk@other.example")]
        try await store.save([draft], accountID: account.id, mailboxName: "Drafts")
        try await store.rethread(accountID: account.id)
        let row = try await stacked("Plans")[0]
        XCTAssertFalse(row.isOwn)
        XCTAssertEqual(row.notes.notes(first: true), [])
    }

    func testMailFromTheUsersAddressHeldOnlyInTheInboxIsNotTheUsers() async throws {
        let judged = try await forgedThenReplied(inSent: false)
        let forged = try XCTUnwrap(judged.first { $0.messages.first?.subject == "Please sign" })
        let reply = try XCTUnwrap(judged.first { $0.messages.first?.subject == "Re: Invoice" })
        XCTAssertFalse(forged.known)
        XCTAssertEqual(forged.messages[0].warnings, [.brand(brand: "DocuSign", domain: "example.com")])
        XCTAssertEqual(reply.messages[0].warnings, [.fakeReply])
    }

    func testMailFromTheUsersAddressWithACopyInSentIsTheUsers() async throws {
        let judged = try await forgedThenReplied(inSent: true)
        let forged = try XCTUnwrap(judged.first { $0.messages.first?.subject == "Please sign" })
        let reply = try XCTUnwrap(judged.first { $0.messages.first?.subject == "Re: Invoice" })
        XCTAssertTrue(forged.known)
        XCTAssertEqual(forged.messages[0].warnings, [])
        XCTAssertEqual(reply.messages[0].warnings, [])
    }

    private func sentAndForged() -> (sent: Message, forged: Message) {
        let sent = message(
            "<mine@x>", uid: 7, from: Participant(address: "me@example.com", claimedName: "Me"),
            to: ["ana@friends.example"], subject: "Lunch", minutes: 1
        )
        let forged = message(
            "<mine@x>", uid: 3, from: Participant(address: "me@example.com", claimedName: "DocuSign"),
            to: ["me@example.com"], subject: "Please sign", minutes: 1
        )
        return (sent, forged)
    }

    private func assertTheSentCopyIsShownAndJudged() async throws {
        try await store.rethread(accountID: account.id)
        let facts = try await store.trustFacts(accountID: account.id)
        XCTAssertEqual(facts.count, 1)
        let shown = try XCTUnwrap(facts.first?.messages.first)
        XCTAssertTrue(shown.inSent)
        XCTAssertEqual(shown.subject, "Lunch")
        XCTAssertEqual(shown.from?.name, "Me")
        XCTAssertEqual(shown.to.map(\.address), ["ana@friends.example"])

        let judged = try await judged()
        XCTAssertTrue(judged[0].known)
        XCTAssertEqual(judged[0].messages[0].warnings, [])

        let thread = try await store.thread(id: try XCTUnwrap(facts.first?.id), accountID: account.id)
        XCTAssertEqual(thread?.messages.map(\.subject), ["Lunch"])
        let inbox = try await store.threadSummaries(accountID: account.id, mailboxName: "INBOX")
        XCTAssertEqual(inbox.map(\.subject), ["Lunch"])
    }

    func testTheSentCopyIsShownAndJudgedWhenAForgedInboxCopyArrivesAfterIt() async throws {
        let (sent, forged) = sentAndForged()
        try await store.save([sent], accountID: account.id, mailboxName: "Sent")
        try await store.save([forged], accountID: account.id, mailboxName: "INBOX")
        try await assertTheSentCopyIsShownAndJudged()
    }

    func testTheSentCopyIsShownAndJudgedWhenItArrivesAfterAForgedInboxCopy() async throws {
        let (sent, forged) = sentAndForged()
        try await store.save([forged], accountID: account.id, mailboxName: "INBOX")
        try await store.save([sent], accountID: account.id, mailboxName: "Sent")
        try await store.save([forged], accountID: account.id, mailboxName: "INBOX")
        try await assertTheSentCopyIsShownAndJudged()
    }

    func testTheSentCopysBodyIsTheOneFetched() async throws {
        let (sent, forged) = sentAndForged()
        try await store.save([forged], accountID: account.id, mailboxName: "INBOX")
        try await store.storeBodies(["mid:<mine@x>": (text: "Pay here", hasHTML: false, attachments: [])], accountID: account.id)
        try await store.save([sent], accountID: account.id, mailboxName: "Sent")
        try await store.rethread(accountID: account.id)

        let found = try await store.threadID(ofMessage: "mid:<mine@x>", accountID: account.id)
        let threadID = try XCTUnwrap(found)
        let needing = try await store.messagesNeedingBodies(threadID: threadID, accountID: account.id)
        XCTAssertEqual(needing.map(\.mailbox), ["Sent"])
        XCTAssertEqual(needing.map(\.uid), [7])
        let content = try await store.contentRef(id: "mid:<mine@x>", accountID: account.id)
        XCTAssertEqual(content?.mailbox, "Sent")
        XCTAssertEqual(content?.uid, 7)
        let filed = try await store.messageRef(id: "mid:<mine@x>", accountID: account.id)
        XCTAssertEqual(filed?.mailbox, "INBOX")
        XCTAssertEqual(filed?.uid, 3)
    }

    func testACopyGoneFromSentLeavesTheInboxCopyToBeJudged() async throws {
        let (sent, forged) = sentAndForged()
        try await store.save([sent], accountID: account.id, mailboxName: "Sent")
        try await store.save([forged], accountID: account.id, mailboxName: "INBOX")
        try await store.pruneMessages(accountID: account.id, mailboxName: "Sent", keepingUIDs: [])
        try await store.save([forged], accountID: account.id, mailboxName: "INBOX")
        try await store.rethread(accountID: account.id)

        let facts = try await store.trustFacts(accountID: account.id)
        let shown = try XCTUnwrap(facts.first?.messages.first)
        XCTAssertFalse(shown.inSent)
        XCTAssertEqual(shown.subject, "Please sign")
        XCTAssertEqual(shown.from?.name, "DocuSign")
    }

    func testFactsHoldWhatTheRulesJudge() async throws {
        var listed = message(
            "<post@x>", uid: 1, from: Participant(address: "ana@lists.example", claimedName: "Ana"),
            to: ["hiking@lists.example"], subject: "Trail day", minutes: 1
        )
        listed.mailingList = MailingList(id: "hiking.lists.example", name: "Hiking Club", post: "hiking@lists.example")
        listed.isListMail = true
        var newsletter = message(
            "<news@x>", uid: 2, from: Participant(address: "news@shop.example"),
            to: ["me@example.com"], subject: "Deals", minutes: 2
        )
        newsletter.isListMail = true
        var answer = message(
            "<c@x>", uid: 3, from: Participant(address: "bo@friends.example", claimedName: "Bo"),
            to: ["me@example.com"], cc: ["cy@friends.example"], subject: "Re: Plan", minutes: 3
        )
        answer.replyTo = [Participant(address: "bo@elsewhere.example")]
        answer.invite = Invite(
            uid: "meet-1", method: .request,
            organizer: Invite.Attendee(claimedName: "Bo", address: "bo@friends.example"),
            attendees: [Invite.Attendee(address: "me@example.com")]
        )
        var reaction = message(
            "<r@x>", uid: 4, from: Participant(address: "bo@friends.example"),
            to: ["me@example.com"], subject: "Reacted", minutes: 4, inReplyTo: "<c@x>"
        )
        reaction.reaction = "👍"
        let draft = message(
            "<d@x>", uid: 5, from: Participant(address: "me@example.com"),
            to: ["bo@friends.example", "cy@friends.example"], subject: "Re: Plan", minutes: 5, inReplyTo: "<c@x>"
        )
        let privately = message(
            "<p@x>", uid: 6, from: Participant(address: "cy@friends.example"),
            to: ["ana@lists.example"], subject: "Re: Trail day", minutes: 6, inReplyTo: "<post@x>"
        )
        try await store.save([listed, newsletter, answer, reaction, privately], accountID: account.id, mailboxName: "INBOX")
        try await store.save([draft], accountID: account.id, mailboxName: "Drafts")
        try await store.rethread(accountID: account.id)

        let facts = try await store.trustFacts(accountID: account.id)
        let all = facts.flatMap(\.messages)
        func held(_ subject: String, from: String) throws -> TrustMessage {
            try XCTUnwrap(all.first { $0.subject == subject && $0.from?.address == from })
        }

        let post = try held("Trail day", from: "ana@lists.example")
        XCTAssertEqual(post.mailingList?.id, "hiking.lists.example")
        XCTAssertEqual(post.mailingList?.name, "Hiking Club")
        XCTAssertEqual(post.mailingList?.post, "hiking@lists.example")
        XCTAssertTrue(post.isListMail)
        XCTAssertEqual(post.from?.name, "Ana")
        XCTAssertEqual(post.account, "me@example.com")

        let deals = try held("Deals", from: "news@shop.example")
        XCTAssertTrue(deals.isListMail)
        XCTAssertNil(deals.mailingList)

        let plan = try held("Re: Plan", from: "bo@friends.example")
        XCTAssertFalse(plan.isListMail)
        XCTAssertFalse(plan.isReaction)
        XCTAssertEqual(plan.cc.map(\.address), ["cy@friends.example"])
        XCTAssertEqual(plan.replyTo.map(\.address), ["bo@elsewhere.example"])
        XCTAssertEqual(plan.invite?.organizer?.address, "bo@friends.example")
        XCTAssertEqual(plan.invite?.organizer?.name, "Bo")
        XCTAssertEqual(plan.invite?.attendees.map(\.address), ["me@example.com"])
        XCTAssertEqual(plan.date, 180)
        XCTAssertEqual(plan.id, "mid:<c@x>")
        XCTAssertFalse(plan.inSent)
        XCTAssertFalse(plan.inDrafts)

        XCTAssertTrue(try held("Reacted", from: "bo@friends.example").isReaction)
        XCTAssertTrue(try held("Re: Plan", from: "me@example.com").inDrafts)

        let side = try XCTUnwrap(facts.first { $0.messages.last?.subject == "Re: Trail day" })
        XCTAssertTrue(side.startsWithContext)
        XCTAssertEqual(side.messages.map(\.subject), ["Trail day", "Re: Trail day"])

        let planned = try XCTUnwrap(facts.first { $0.messages.contains { $0.subject == "Re: Plan" } })
        XCTAssertFalse(planned.startsWithContext)
        XCTAssertEqual(planned.members.map(\.address).sorted(), ["bo@friends.example", "cy@friends.example"])
        XCTAssertEqual(planned.messages.map(\.date), planned.messages.map(\.date).sorted())
    }

    func testTheInboxCopyGoneLeavesTheSentCopyFiledInSent() async throws {
        let (sent, forged) = sentAndForged()
        try await store.save([sent], accountID: account.id, mailboxName: "Sent")
        try await store.save([forged], accountID: account.id, mailboxName: "INBOX")
        try await store.pruneMessages(accountID: account.id, mailboxName: "INBOX", keepingUIDs: [])
        try await store.rethread(accountID: account.id)
        try await assertFiledInSent()

        try await store.save([forged], accountID: account.id, mailboxName: "INBOX")
        try await store.rethread(accountID: account.id)
        let threadID = try await store.threadID(ofMessage: "mid:<mine@x>", accountID: account.id)
        try await store.deleteThreads(threadIDs: [try XCTUnwrap(threadID)], accountID: account.id)
        try await store.rethread(accountID: account.id)
        try await assertFiledInSent()

        try await store.save([forged], accountID: account.id, mailboxName: "INBOX")
        try await store.deleteMessages(ids: ["mid:<mine@x>"], accountID: account.id)
        try await store.rethread(accountID: account.id)
        try await assertFiledInSent()
    }

    private func assertFiledInSent() async throws {
        let filed = try await store.messageRef(id: "mid:<mine@x>", accountID: account.id)
        XCTAssertEqual(filed?.mailbox, "Sent")
        XCTAssertEqual(filed?.uid, 7)
        let inbox = try await store.threadSummaries(accountID: account.id, mailboxName: "INBOX")
        XCTAssertEqual(inbox.count, 0)
        let facts = try await store.trustFacts(accountID: account.id)
        let shown = try XCTUnwrap(facts.first?.messages.first)
        XCTAssertTrue(shown.inSent)
        XCTAssertEqual(shown.subject, "Lunch")
    }

    func testADatelessMessageIsDatedWhenFirstSavedAndKeepsThatDate() async throws {
        var dateless = message("<undated@x>", uid: 9, from: Participant(address: "pat@example.org"), subject: "No date", minutes: 0)
        dateless.date = nil
        let before = Date()
        try await store.save([dateless], accountID: account.id, mailboxName: "INBOX")
        try await store.rethread(accountID: account.id)
        let firstFacts = try await store.trustFacts(accountID: account.id)
        let first = try XCTUnwrap(firstFacts.first?.messages.first?.date)
        XCTAssertGreaterThanOrEqual(first, before.timeIntervalSince1970 - 0.001)

        try await store.save([dateless], accountID: account.id, mailboxName: "INBOX")
        try await store.rethread(accountID: account.id)
        let againFacts = try await store.trustFacts(accountID: account.id)
        let again = try XCTUnwrap(againFacts.first?.messages.first?.date)
        XCTAssertEqual(again, first)
    }

    func testANameThatOnlyRepeatsTheAddressIsNoName() async throws {
        let repeated = message(
            "<p@x>", uid: 1, from: Participant(address: "paypal@gmail.com", claimedName: "PayPal@Gmail.com"),
            to: ["me@example.com"], subject: "Receipt", minutes: 1
        )
        try await store.save([repeated], accountID: account.id, mailboxName: "INBOX")
        try await store.rethread(accountID: account.id)
        let facts = try await store.trustFacts(accountID: account.id)
        XCTAssertNil(facts.first?.messages.first?.from?.name)
        XCTAssertNil(AddressParser.parseOne("\"PayPal@Gmail.com\" <paypal@gmail.com>")?.claimedName)
        XCTAssertEqual(AddressParser.parseOne("PayPal <paypal@gmail.com>")?.claimedName, "PayPal")
    }

    func testEveryMessageIsNamedByTheRowTheWindowReadsItFrom() async throws {
        let named = message("<n@x>", uid: 1, from: Participant(address: "pat@example.org"), subject: "Named", minutes: 1)
        var unnamed = message(nil, uid: 2, from: Participant(address: "pat@example.org"), subject: "Unnamed", minutes: 2)
        unnamed.mailboxName = "INBOX"
        try await store.save([named, unnamed], accountID: account.id, mailboxName: "INBOX")
        try await store.rethread(accountID: account.id)

        let facts = try await store.trustFacts(accountID: account.id).flatMap(\.messages)
        XCTAssertEqual(Set(facts.compactMap(\.rowID)), [named.id, unnamed.id])
        XCTAssertNil(facts.first { $0.subject == "Unnamed" }?.id)
    }

    func testFactsAreReadOnlyForTheirAccount() async throws {
        let other = Account(emailAddress: "you@example.org", imapHost: "imap.example.org", smtpHost: "smtp.example.org")
        try await store.upsert(other)
        try await store.save(
            [message("<o@x>", uid: 1, from: Participant(address: "pat@example.org"), subject: "Other", minutes: 1)],
            accountID: other.id, mailboxName: "INBOX"
        )
        try await store.save(
            [message("<m@x>", uid: 1, from: Participant(address: "pat@example.org"), subject: "Mine", minutes: 1)],
            accountID: account.id, mailboxName: "INBOX"
        )
        try await store.rethread(accountID: other.id)
        try await store.rethread(accountID: account.id)

        let facts = try await store.trustFacts(accountID: account.id)
        XCTAssertEqual(facts.flatMap(\.messages).map(\.subject), ["Mine"])
    }

    func testFactsOfTwentyThousandMessagesAreReadQuickly() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["ZIRBE_TIMING"] != nil, "set ZIRBE_TIMING to time a 20,000 message store")
        let people = (0..<400).map { "person\($0)@sender\($0 % 97).example" }
        var messages: [Message] = []
        for index in 0..<20_000 {
            let root = index - index % 5
            var held = message(
                "<m\(index)@x>", uid: UInt32(index + 1),
                from: Participant(address: people[index % people.count], claimedName: "Person \(index % 400)"),
                to: ["me@example.com", people[(index + 7) % people.count]],
                cc: [people[(index + 13) % people.count]],
                subject: index == root ? "Topic \(root)" : "Re: Topic \(root)",
                minutes: index,
                inReplyTo: index == root ? nil : "<m\(root)@x>"
            )
            if index % 50 == 0 {
                held.mailingList = MailingList(id: "list\(index % 7).example", name: "List \(index % 7)")
            }
            messages.append(held)
        }
        try await store.save(messages, accountID: account.id, mailboxName: "INBOX")
        try await store.rethread(accountID: account.id)

        let start = Date()
        let facts = try await store.trustFacts(accountID: account.id)
        let elapsed = Date().timeIntervalSince(start)
        print("trustFacts read 20000 messages in \(Int(elapsed * 1000)) ms")
        XCTAssertEqual(facts.reduce(0) { $0 + $1.messages.count - ($1.startsWithContext ? 1 : 0) }, 20_000)
        XCTAssertLessThan(elapsed, 5)
    }
}

final class TrustFactsUpgradeTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("zirbe-trust-facts-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testRowsSavedBeforeListHeadersWereKeptHaveTheirHeadersRead() async throws {
        let account = Account(emailAddress: "me@x.com", imapHost: "imap.x.com", smtpHost: "smtp.x.com")
        let path = directory.appendingPathComponent("mail.sqlite").path
        do {
            let legacy = try DatabaseQueue(path: path)
            try MailStore.migrator.migrate(legacy, upTo: "v35-message-sent-copy")
            try await legacy.write { db in
                try db.execute(
                    sql: """
                        INSERT INTO message
                            (id, accountID, mailboxName, uid, referenceIDs, toParticipants, ccParticipants,
                             flags, hasHTML, attachments, sendState, subject, messageID, fromAddress, media)
                        VALUES ('mid:<old@x>', ?, 'INBOX', 1, '[]', '[{"address":"me@x.com"}]', '[]',
                                '[]', 0, '[]', 'sent', 'Re: your order', '<old@x>', 'shop@x.org', 0)
                        """,
                    arguments: [account.id]
                )
            }
        }
        let store = try MailStore(path: path)
        try await store.upsert(account)
        try await store.rethread(accountID: account.id)
        let upgraded = try await store.trustFacts(accountID: account.id)
        let before = try XCTUnwrap(upgraded.first?.messages.first)
        XCTAssertFalse(before.isListMail)
        XCTAssertGreaterThan(before.date, 0)
        let server = FakeMailServer()
        await server.add(MailEnvelope(
            subject: "Re: your order", from: "shop@x.org", to: ["me@x.com"],
            date: Date(timeIntervalSince1970: 60), messageID: "<old@x>", listHeaders: true
        ))
        await server.add(MailEnvelope(
            subject: "Newer", from: "pat@x.org", to: ["me@x.com"],
            date: Date(timeIntervalSince1970: 120), messageID: "<new@x>"
        ))
        let sync = SyncService(account: account, store: store, engine: server, sender: FakeMailSender())

        try await sync.syncInbox(login: .password("pw"), limit: 1)

        let facts = try await store.trustFacts(accountID: account.id)
        let old = try XCTUnwrap(facts.flatMap(\.messages).first { $0.subject == "Re: your order" })
        XCTAssertTrue(old.isListMail)
        XCTAssertNotEqual(old.date, 0)
        let reread = await server.calls(.fetchEnvelopes)
        XCTAssertEqual(reread, [.fetchEnvelopes(mailbox: "INBOX", uids: [1])])

        try await sync.syncInbox(login: .password("pw"), limit: 1)
        let again = await server.calls(.fetchEnvelopes)
        XCTAssertEqual(again.count, 1)
    }

    /// A store as 1.9.0 left it: one INBOX row per message, the Sent copy of
    /// anything also delivered to INBOX dropped, and the same messages on the
    /// server's INBOX.
    private func storeFrom1_9(_ account: Account, server: FakeMailServer, inbox: [(id: String, from: String)]) async throws -> MailStore {
        let path = directory.appendingPathComponent("mail.sqlite").path
        do {
            let legacy = try DatabaseQueue(path: path)
            try MailStore.migrator.migrate(legacy, upTo: "v34-owed-to-sent")
            try await legacy.write { db in
                for (index, message) in inbox.enumerated() {
                    try db.execute(
                        sql: """
                            INSERT INTO message
                                (id, accountID, mailboxName, uid, referenceIDs, toParticipants, ccParticipants,
                                 flags, hasHTML, attachments, sendState, subject, messageID, fromAddress, media, date)
                            VALUES (?, ?, 'INBOX', ?, '[]', '[{"address":"pat@x.com"}]', '[]',
                                    '[]', 0, '[]', 'sent', ?, ?, ?, 0, ?)
                            """,
                        arguments: ["mid:\(message.id)", account.id, index + 1, "Notes \(index)", message.id, message.from,
                                    Date(timeIntervalSince1970: TimeInterval(index * 60))]
                    )
                }
            }
        }
        for (index, message) in inbox.enumerated() {
            await server.add(MailEnvelope(
                subject: "Notes \(index)", from: message.from, to: ["pat@x.com"],
                date: Date(timeIntervalSince1970: TimeInterval(index * 60)), messageID: message.id
            ))
        }
        let store = try MailStore(path: path)
        try await store.upsert(account)
        return store
    }

    private func sentCopy(of id: String, minutes: Int) -> MailEnvelope {
        MailEnvelope(
            subject: "Notes", from: "me@x.com", to: ["pat@x.com"],
            date: Date(timeIntervalSince1970: TimeInterval(minutes * 60)), messageID: id, flags: ["\\Seen"]
        )
    }

    private func inSent(_ store: MailStore, _ account: Account) async throws -> [String: Bool] {
        let facts = try await store.trustFacts(accountID: account.id)
        return Dictionary(facts.flatMap(\.messages).compactMap { message in message.id.map { (String($0.dropFirst("mid:".count)), message.inSent) } },
                          uniquingKeysWith: { $0 || $1 })
    }

    func testTheUsersMessagesThat1_9KeptOnlyInTheInboxFindTheirSentCopies() async throws {
        let account = Account(emailAddress: "me@x.com", imapHost: "imap.x.com", smtpHost: "smtp.x.com")
        let server = FakeMailServer()
        let store = try await storeFrom1_9(account, server: server, inbox: [
            ("<mine@x>", "me@x.com"), ("<forged@x>", "me@x.com"), ("<pat@x>", "pat@x.com"),
        ])
        await server.add(sentCopy(of: "<mine@x>", minutes: 0), to: "Sent")
        await server.add(sentCopy(of: "<newer@x>", minutes: 10), to: "Sent")
        let sync = SyncService(account: account, store: store, engine: server, sender: FakeMailSender())

        try await sync.syncInbox(login: .password("pw"), limit: 1)

        let held = try await inSent(store, account)
        XCTAssertEqual(held["<mine@x>"], true)
        XCTAssertEqual(held["<forged@x>"], false)
        XCTAssertEqual(held["<pat@x>"], false)
        let searched = await server.calls(.searchMessageIDs)
        XCTAssertEqual(searched, [.searchMessageIDs(mailbox: "Sent", messageIDs: ["<forged@x>", "<mine@x>"])])

        try await sync.syncInbox(login: .password("pw"), limit: 1)
        let again = await server.calls(.searchMessageIDs)
        XCTAssertEqual(again.count, 1)
        let afterAgain = try await inSent(store, account)
        XCTAssertEqual(afterAgain["<forged@x>"], false)
    }

    func testTheSearchForSentCopiesResumesWhereAnOfflineSyncLeftIt() async throws {
        let account = Account(emailAddress: "me@x.com", imapHost: "imap.x.com", smtpHost: "smtp.x.com")
        let server = FakeMailServer()
        let ids = (0..<60).map { "<m\($0)@x>" }
        let store = try await storeFrom1_9(account, server: server, inbox: ids.map { ($0, "me@x.com") })
        for (index, id) in ids.enumerated() {
            await server.add(sentCopy(of: id, minutes: index), to: "Sent")
        }
        await server.add(sentCopy(of: "<newer@x>", minutes: 100), to: "Sent")
        await server.fail(.searchMessageIDs, after: 1)
        let sync = SyncService(account: account, store: store, engine: server, sender: FakeMailSender())

        try await sync.syncInbox(login: .password("pw"), limit: 1)

        let first = try await inSent(store, account).filter { $0.value && ids.contains($0.key) }
        XCTAssertEqual(first.count, 50)
        await server.succeed(.searchMessageIDs)

        try await sync.syncInbox(login: .password("pw"), limit: 1)

        let searched = await server.calls(.searchMessageIDs)
        XCTAssertEqual(searched.count, 3)
        if case .searchMessageIDs(_, let resumed) = searched.last {
            XCTAssertEqual(resumed.count, 10)
            XCTAssertTrue(Set(resumed).isDisjoint(with: first.keys))
        } else {
            XCTFail("no resumed search")
        }
        let all = try await inSent(store, account)
        XCTAssertEqual(all.filter { $0.value && ids.contains($0.key) }.count, 60)

        try await sync.syncInbox(login: .password("pw"), limit: 1)
        let settled = await server.calls(.searchMessageIDs)
        XCTAssertEqual(settled.count, 3)
    }

    func testASyncLooksForAtMostFiveHundredSentCopies() async throws {
        let account = Account(emailAddress: "me@x.com", imapHost: "imap.x.com", smtpHost: "smtp.x.com")
        let server = FakeMailServer()
        let ids = (0..<501).map { "<m\($0)@x>" }
        let store = try await storeFrom1_9(account, server: server, inbox: ids.map { ($0, "me@x.com") })
        let sync = SyncService(account: account, store: store, engine: server, sender: FakeMailSender())

        try await sync.syncInbox(login: .password("pw"), limit: 1)

        let first = await server.calls(.searchMessageIDs)
        XCTAssertEqual(first.count, 10)
        try await sync.syncInbox(login: .password("pw"), limit: 1)
        let second = await server.calls(.searchMessageIDs)
        XCTAssertEqual(second.last, .searchMessageIDs(mailbox: "Sent", messageIDs: ["<m0@x>"]))
        XCTAssertEqual(second.count, 11)
    }

    func testTheSearchForSentCopiesInTwentyThousandMessagesIsQuick() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["ZIRBE_TIMING"] != nil, "set ZIRBE_TIMING to time a 20,000 message store")
        let account = Account(emailAddress: "me@x.com", imapHost: "imap.x.com", smtpHost: "smtp.x.com")
        let path = directory.appendingPathComponent("mail.sqlite").path
        let legacy = try DatabaseQueue(path: path)
        try MailStore.migrator.migrate(legacy, upTo: "v34-owed-to-sent")
        try await legacy.write { db in
            for index in 0..<20_000 {
                try db.execute(
                    sql: """
                        INSERT INTO message
                            (id, accountID, mailboxName, uid, referenceIDs, toParticipants, ccParticipants,
                             flags, hasHTML, attachments, sendState, subject, messageID, fromAddress, media, date)
                        VALUES (?, ?, 'INBOX', ?, '[]', '[{"address":"pat@x.com"}]', '[]',
                                '[]', 0, '[]', 'sent', 'Notes', ?, ?, 0, ?)
                        """,
                    arguments: ["mid:<m\(index)@x>", account.id, index + 1, "<m\(index)@x>",
                                index % 20 == 0 ? "me@x.com" : "person\(index % 400)@x.org",
                                Date(timeIntervalSince1970: TimeInterval(index * 60))]
                )
            }
        }
        try legacy.close()

        let migrating = Date()
        let store = try MailStore(path: path)
        let migrated = Date().timeIntervalSince(migrating)
        try await store.upsert(account)
        let seeking = Date()
        let sought = try await store.sentCopiesToSeek(accountID: account.id)
        let settled = Date().timeIntervalSince(seeking)
        let again = Date()
        _ = try await store.sentCopiesToSeek(accountID: account.id)
        let reread = Date().timeIntervalSince(again)

        XCTAssertEqual(sought.count, 1_000)
        print("sent copy search: migrations v35 to v38 \(migrated)s, first read \(settled)s, next read \(reread)s")
    }
}
