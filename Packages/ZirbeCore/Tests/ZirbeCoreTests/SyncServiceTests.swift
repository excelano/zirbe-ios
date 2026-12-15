// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)
//
// SyncService against the in-memory server and sender: reconciliation (prune,
// UIDVALIDITY rebuild, the fetch window, the watermark reseed, the blocklist),
// folder discovery and lazy folder sync, body and attachment fetches, the send
// and draft filing rules, the per-thread mutations grouped by mailbox, and the
// IDLE watch. Every case asserts both sides: what the server was told and what
// the store holds afterward.

import XCTest
import ZirbeTrust
import ZirbeMail
@testable import ZirbeCore

final class SyncServiceTests: XCTestCase {
    private let account = Account(emailAddress: "me@x.com", imapHost: "imap.x.com", smtpHost: "smtp.x.com")
    private let login = MailLogin.password("pw")

    private var store: MailStore!
    private var server: FakeMailServer!
    private var sender: FakeMailSender!
    private var sync: SyncService!

    override func setUp() async throws {
        store = try MailStore()
        server = FakeMailServer()
        sender = FakeMailSender()
        sync = SyncService(account: account, store: store, engine: server, sender: sender)
    }

    // MARK: Fixtures

    private func incoming(
        _ subject: String,
        id: String,
        from: String = "Pat <pat@x.com>",
        inReplyTo: String? = nil,
        minutes: Int = 0,
        flags: [String] = []
    ) -> MailEnvelope {
        MailEnvelope(
            subject: subject,
            from: from,
            to: ["me@x.com"],
            date: Date(timeIntervalSince1970: TimeInterval(minutes * 60)),
            messageID: id,
            inReplyTo: inReplyTo,
            references: inReplyTo.map { [$0] } ?? [],
            flags: flags
        )
    }

    private func newDraft(subject: String = "Hello", body: String = "Hi there") -> OutgoingDraft {
        OutgoingDraft.new(
            from: account,
            to: [Participant(address: "pat@x.com")],
            subject: subject,
            body: body,
            sentAt: Date(timeIntervalSince1970: 5_000)
        )
    }

    private func savedDraft(body: String, id: String = "<draft@x>") -> OutgoingDraft {
        OutgoingDraft.draft(
            from: account,
            to: [Participant(address: "pat@x.com")],
            subject: "Draft",
            body: body,
            messageID: id,
            savedAt: Date(timeIntervalSince1970: 5_000)
        )
    }

    private func inboxSummaries() async throws -> [ThreadSummary] {
        try await store.threadSummaries(accountID: account.id, mailboxName: "INBOX")
    }

    private func allSummaries() async throws -> [ThreadSummary] {
        try await store.threadSummaries(accountID: account.id)
    }

    /// The one thread in the store, for tests that seed a single conversation.
    private func onlyThread() async throws -> ZirbeCore.Thread {
        let summaries = try await allSummaries()
        XCTAssertEqual(summaries.count, 1, "expected exactly one thread")
        let id = try XCTUnwrap(summaries.first?.id)
        let thread = try await store.thread(id: id, accountID: account.id)
        return try XCTUnwrap(thread)
    }

    /// A conversation split across INBOX and Archive: Pat's opener in the inbox
    /// and a reply the user filed away. Both folders synced.
    private func seedThreadAcrossTwoFolders() async throws -> ZirbeCore.Thread {
        await server.add(incoming("Plan", id: "<a@x>", minutes: 0))
        await server.add(incoming("Re: Plan", id: "<b@x>", inReplyTo: "<a@x>", minutes: 5), to: "Archive")
        try await sync.syncInbox(login: login)
        try await sync.syncFolder(mailbox: "Archive", role: .archive, login: login)
        let thread = try await onlyThread()
        XCTAssertEqual(thread.messages.count, 2)
        return thread
    }

    // MARK: Reconciliation

    func testFirstSyncCachesTheInboxAndItsIdentity() async throws {
        await server.add(incoming("Plan", id: "<a@x>"))
        await server.add(incoming("Budget", id: "<b@x>", minutes: 1))

        let summaries = try await sync.syncInbox(login: login)

        XCTAssertEqual(summaries.map(\.subject), ["Budget", "Plan"], "most recent activity first")
        let validity = try await store.uidValidity(accountID: account.id, mailboxName: "INBOX")
        XCTAssertEqual(validity, 1000)
        let mailboxes = try await store.mailboxes(accountID: account.id)
        XCTAssertEqual(mailboxes.first { $0.name == "INBOX" }?.role, .inbox)
        let calls = await server.calls
        XCTAssertEqual(calls.first, .connect(username: account.username))
    }

    func testMessagesWithoutAMessageIDAndTheSameUIDInTwoFoldersAreBothKept() async throws {
        let headerless = { (subject: String) in
            MailEnvelope(subject: subject, from: "pat@x.com", to: ["me@x.com"], date: Date(timeIntervalSince1970: 60))
        }
        let inInbox = await server.add(headerless("Plan"))
        let inArchive = await server.add(headerless("Notes"), to: "Archive")
        XCTAssertEqual(inInbox, inArchive)

        try await sync.syncInbox(login: login)
        try await sync.syncFolder(mailbox: "Archive", role: .archive, login: login)
        try await sync.syncInbox(login: login)

        let subjects = try await store.trustFacts(accountID: account.id).flatMap(\.messages).map(\.subject)
        XCTAssertEqual(Set(subjects), ["Plan", "Notes"])
    }

    func testDeletionMadeElsewhereIsPrunedOnTheNextSync() async throws {
        await server.add(incoming("Plan", id: "<a@x>"))
        let gone = await server.add(incoming("Spam", id: "<b@x>", minutes: 1))
        try await sync.syncInbox(login: login)

        await server.delete(uid: gone)
        let summaries = try await sync.syncInbox(login: login)

        XCTAssertEqual(summaries.map(\.subject), ["Plan"])
    }

    func testUIDValidityChangeRebuildsTheCacheUnderTheNewNumbering() async throws {
        await server.add(incoming("Plan", id: "<a@x>"))
        await server.add(incoming("Budget", id: "<b@x>", minutes: 1))
        try await sync.syncInbox(login: login)
        // Someone deletes Plan, then the server renumbers.
        await server.delete(uid: 1)
        await server.renumber()

        let summaries = try await sync.syncInbox(login: login)

        XCTAssertEqual(summaries.map(\.subject), ["Budget"])
        let validity = try await store.uidValidity(accountID: account.id, mailboxName: "INBOX")
        XCTAssertEqual(validity, 1001)
        let ref = try await store.messageRef(id: "mid:<b@x>", accountID: account.id)
        XCTAssertEqual(ref?.uid, 1, "the cached row carries the reissued UID, not the stale one")
    }

    func testMailThatArrivesWithARenumberIsAnnouncedAndTheRestIsNot() async throws {
        await server.add(incoming("Plan", id: "<a@x>"))
        try await sync.syncInbox(login: login)
        try await store.markNotificationWatermark(accountID: account.id)

        await server.add(incoming("New", id: "<n@x>", minutes: 2))
        await server.renumber()
        try await sync.syncInbox(login: login)

        let arrivals = try await store.unnotifiedInboxArrivals(accountID: account.id)
        XCTAssertEqual(arrivals.map(\.subject), ["New"])
    }

    func testRenumberReseedsTheNotificationMarkSoOnlyLaterMailNotifies() async throws {
        await server.add(incoming("Plan", id: "<a@x>"))
        try await sync.syncInbox(login: login)
        try await store.markNotificationWatermark(accountID: account.id)

        await server.renumber()
        try await sync.syncInbox(login: login)
        let rebuilt = try await store.unnotifiedInboxArrivals(accountID: account.id)
        XCTAssertTrue(rebuilt.isEmpty, "the rebuilt inbox is not announced wholesale")

        await server.add(incoming("New", id: "<n@x>", minutes: 2))
        try await sync.syncInbox(login: login)
        let arrivals = try await store.unnotifiedInboxArrivals(accountID: account.id)
        XCTAssertEqual(arrivals.map(\.subject), ["New"])
    }

    func testSyncStoresKindsFromTheStructure() async throws {
        var envelope = incoming("Memo", id: "<k@x>")
        envelope.parts = [
            EnvelopePart(mimeType: "text/html"),
            EnvelopePart(mimeType: "audio/mp4", filename: "voice.m4a", disposition: "attachment", size: 5_000),
        ]
        await server.add(envelope)
        try await sync.syncInbox(login: login)

        let arrivals = try await store.unnotifiedInboxArrivals(accountID: account.id)
        XCTAssertEqual(arrivals.map(\.kinds), [[.formattedText, .audio]])

        try await sync.syncInbox(login: login)
        let again = try await store.unnotifiedInboxArrivals(accountID: account.id)
        XCTAssertEqual(again.map(\.kinds), [[.formattedText, .audio]], "a re-sync keeps the header column")
    }

    func testMailOlderThanTheFetchWindowSurvivesPruning() async throws {
        for i in 0..<3 {
            await server.add(incoming("Old \(i)", id: "<o\(i)@x>", minutes: i))
        }
        try await sync.syncInbox(login: login, limit: 3)
        await server.add(incoming("New", id: "<n@x>", minutes: 10))

        let summaries = try await sync.syncInbox(login: login, limit: 2)

        XCTAssertEqual(summaries.count, 4, "the keep-set is the server's full UID list, not the window")
        let fetches = await server.calls(.fetchRecentEnvelopes)
        XCTAssertTrue(fetches.suffix(2).contains(.fetchRecentEnvelopes(mailbox: "INBOX", limit: 2)))
    }

    func testSnippetBackfillFetchesOnlyTheNewestMessagePerThread() async throws {
        await server.add(incoming("Plan", id: "<a@x>", minutes: 0), body: MessageBody(text: "first", hasHTML: false))
        await server.add(incoming("Re: Plan", id: "<b@x>", inReplyTo: "<a@x>", minutes: 5), body: MessageBody(text: "second", hasHTML: true))

        let summaries = try await sync.syncInbox(login: login)

        XCTAssertEqual(summaries.first?.preview, "second")
        let fetches = await server.calls(.fetchTextBodies)
        XCTAssertEqual(fetches, [.fetchTextBodies(mailbox: "INBOX", uids: [2])])
        let thread = try await onlyThread()
        XCTAssertEqual(thread.messages.map(\.bodyText), [nil, "second"])
        XCTAssertEqual(thread.messages.last?.hasHTML, true)
    }

    func testSnippetBackfillFailureDoesNotSinkTheSync() async throws {
        await server.add(incoming("Plan", id: "<a@x>"), body: MessageBody(text: "first", hasHTML: false))
        await server.fail(.fetchTextBodies)

        let summaries = try await sync.syncInbox(login: login)

        XCTAssertEqual(summaries.map(\.subject), ["Plan"])
        XCTAssertNil(summaries.first?.preview)
    }

    func testConnectionFailureLeavesTheStoreUntouched() async throws {
        await server.add(incoming("Plan", id: "<a@x>"))
        await server.fail(.connect)

        do {
            try await sync.syncInbox(login: login)
            XCTFail("expected the connect failure to propagate")
        } catch let error as FakeMailServer.ScriptedFailure {
            XCTAssertEqual(error.operation, .connect)
        }
        let summaries = try await inboxSummaries()
        XCTAssertTrue(summaries.isEmpty)
    }

    func testBlockedSenderMailIsJunkedDuringTheInboxSync() async throws {
        try await store.upsert(account)
        try await store.setBlocked(true, address: "spam@x.com", accountID: account.id)
        await server.add(incoming("Plan", id: "<a@x>"))
        await server.add(incoming("Deal", id: "<s@x>", from: "Spam <spam@x.com>", minutes: 1))

        let summaries = try await sync.syncInbox(login: login)

        XCTAssertEqual(summaries.map(\.subject), ["Plan"])
        let inbox = await server.messages(in: "INBOX").map(\.subject)
        XCTAssertEqual(inbox, ["Plan"])
        let junk = await server.messages(in: "Junk").map(\.subject)
        XCTAssertEqual(junk, ["Deal"])
        let junked = await server.calls(.markJunk)
        XCTAssertEqual(junked, [.markJunk(mailbox: "INBOX", uids: [2])])
    }

    // MARK: Folders

    func testSyncFolderScopesItsListToThatFolder() async throws {
        await server.add(incoming("Plan", id: "<a@x>"))
        await server.add(incoming("Filed", id: "<f@x>"), to: "Archive")
        try await sync.syncInbox(login: login)

        let archived = try await sync.syncFolder(mailbox: "Archive", role: .archive, login: login)

        XCTAssertEqual(archived.map(\.subject), ["Filed"])
        let inbox = try await inboxSummaries()
        XCTAssertEqual(inbox.map(\.subject), ["Plan"])
        let mailboxes = try await store.mailboxes(accountID: account.id)
        XCTAssertEqual(mailboxes.first { $0.name == "Archive" }?.role, .archive)
    }

    func testInboxSyncBringsInRepliesSentFromElsewhere() async throws {
        await server.add(incoming("Plan", id: "<a@x>", minutes: 0))
        await server.add(
            incoming("Re: Plan", id: "<b@x>", from: "Me <me@x.com>", inReplyTo: "<a@x>", minutes: 5, flags: ["\\Seen"]),
            to: "Sent"
        )

        let summaries = try await sync.syncInbox(login: login)

        XCTAssertEqual(summaries.map(\.subject), ["Plan"])
        XCTAssertEqual(summaries.first?.messageCount, 2)
        XCTAssertEqual(summaries.first?.lastActivity, Date(timeIntervalSince1970: 300))
        let mailboxes = try await store.mailboxes(accountID: account.id)
        XCTAssertEqual(mailboxes.first { $0.name == "Sent" }?.role, .sent)
    }

    func testSentSyncTakesOverTheLocalCopyOfAReply() async throws {
        let draft = newDraft()
        try await sync.send(draft, login: login)

        try await sync.syncInbox(login: login)

        let thread = try await onlyThread()
        XCTAssertEqual(thread.messages.count, 1)
        let ref = try await store.messageRef(id: try XCTUnwrap(thread.messages.first?.id), accountID: account.id)
        XCTAssertEqual(ref?.mailbox, "Sent")
        XCTAssertNotNil(ref?.uid)
    }

    func testMailToYourselfStaysInTheInboxWhenSentSyncs() async throws {
        let note = incoming("Note to self", id: "<self@x>", from: "Me <me@x.com>")
        await server.add(note)
        await server.add(note, to: "Sent")

        let summaries = try await sync.syncInbox(login: login)

        XCTAssertEqual(summaries.map(\.subject), ["Note to self"])
        let ref = try await store.messageRef(id: "mid:<self@x>", accountID: account.id)
        XCTAssertEqual(ref?.mailbox, "INBOX")
    }

    func testAnInboxCopyOfASentMessageShowsTheSentCopyAndItsBody() async throws {
        await server.add(
            incoming("Please sign", id: "<self@x>", from: "DocuSign <me@x.com>"),
            body: MessageBody(text: "Pay here", hasHTML: false)
        )
        await server.add(
            incoming("Note to self", id: "<self@x>", from: "Me <me@x.com>"),
            to: "Sent",
            body: MessageBody(text: "Remember the milk", hasHTML: false)
        )

        let summaries = try await sync.syncInbox(login: login)

        XCTAssertEqual(summaries.map(\.subject), ["Note to self"])
        let thread = try await sync.loadConversation(id: try XCTUnwrap(summaries.first?.id), login: login)
        XCTAssertEqual(thread?.messages.map(\.subject), ["Note to self"])
        XCTAssertEqual(thread?.messages.map(\.from?.claimedName), ["Me"])
        XCTAssertEqual(thread?.messages.map(\.bodyText), ["Remember the milk"])
        let facts = try await store.trustFacts(accountID: account.id)
        XCTAssertEqual(facts.flatMap(\.messages).map(\.inSent), [true])
    }

    func testACopyGoneFromSentGivesTheRowBackItsInboxHeaders() async throws {
        await server.add(incoming("Please sign", id: "<self@x>", from: "DocuSign <me@x.com>", minutes: 1))
        await server.add(incoming("Later", id: "<later@x>", minutes: 2))
        let sentUID = await server.add(incoming("Note to self", id: "<self@x>", from: "Me <me@x.com>", minutes: 1), to: "Sent")
        try await sync.syncInbox(login: login)

        await server.delete(uid: sentUID, from: "Sent")
        try await sync.syncInbox(login: login, limit: 1)

        let facts = try await store.trustFacts(accountID: account.id)
        let shown = try XCTUnwrap(facts.flatMap(\.messages).first { $0.id == "mid:<self@x>" })
        XCTAssertEqual(shown.subject, "Please sign")
        XCTAssertEqual(shown.from?.name, "DocuSign")
        XCTAssertFalse(shown.inSent)
        let reread = await server.calls(.fetchEnvelopes)
        XCTAssertEqual(reread, [.fetchEnvelopes(mailbox: "INBOX", uids: [1])])
    }

    func testListHeadersInAnyFormMakeListMail() async throws {
        var envelope = incoming("Re: your order", id: "<shop@x>", from: "shop@x.org")
        envelope.listHeaders = true
        await server.add(envelope)

        try await sync.syncInbox(login: login)

        let facts = try await store.trustFacts(accountID: account.id)
        XCTAssertEqual(facts.flatMap(\.messages).map(\.isListMail), [true])
    }

    func testMailFromTheOwnDomainReceivedFromOutsideIsWarnedOnceTheServerShowsItRecordsSignIns() async throws {
        var note = incoming("Note to self", id: "<note@x>", from: "Me <me@x.com>", minutes: 0)
        note.received = [
            "from x.com by x.com with LMTP id 1; Tue, 15 Dec 2026 10:00:01 -0500",
            "from [192.0.2.2] (helo=box)\r\n\tby x.com with esmtpsa (TLS1.3); Tue, 15 Dec 2026 10:00:00 -0500",
        ]
        var spoof = incoming("Verify your password", id: "<spoof@x>", from: "IT <it@x.com>", minutes: 1)
        spoof.received = [
            "from x.com by x.com with LMTP id 2; Tue, 15 Dec 2026 13:25:03 -0500",
            "from [192.0.2.1] (port=59707 helo=[10.0.0.2])\r\n\tby x.com with esmtp (Exim 4.100.3); Tue, 15 Dec 2026 13:25:02 -0500",
        ]
        await server.add(note)
        await server.add(spoof)

        try await sync.syncInbox(login: login)

        let facts = try await store.trustFacts(accountID: account.id)
        let messages = facts.flatMap(\.messages)
        XCTAssertEqual(messages.first { $0.id == "mid:<note@x>" }?.receipt, .authenticated)
        XCTAssertEqual(messages.first { $0.id == "mid:<spoof@x>" }?.receipt, .unauthenticated)
        let trust = Trust(lists: TrustLists(), book: [], accounts: [account.trustAccount])
        let judged = trust.judge(facts).conversations.flatMap(\.messages)
        XCTAssertEqual(judged.first { $0.id == "mid:<spoof@x>" }?.warnings, [.ownDomain(domain: "x.com")])
    }

    func testSentFailureLeavesTheInboxSyncStanding() async throws {
        await server.add(incoming("Plan", id: "<a@x>"))
        await server.fail(.sentMailbox)

        let summaries = try await sync.syncInbox(login: login)

        XCTAssertEqual(summaries.map(\.subject), ["Plan"])
    }

    func testDiscoverFoldersMapsRolesAndDropsContainers() async throws {
        await server.addFolder(MailboxInfo(name: "Projects", hierarchyDelimiter: "/"))
        await server.addFolder(MailboxInfo(name: "[Gmail]", isSelectable: false))

        let discovered = try await sync.discoverFolders(login: login)

        let byName = Dictionary(uniqueKeysWithValues: discovered.map { ($0.name, $0) })
        XCTAssertEqual(byName["INBOX"]?.role, .inbox)
        XCTAssertEqual(byName["Junk"]?.role, .junk)
        XCTAssertNil(byName["Projects"]?.role)
        XCTAssertEqual(byName["Projects"]?.hierarchyDelimiter, "/")
        XCTAssertNil(byName["[Gmail]"], "a container-only folder holds no mail to browse")
        let cached = try await store.mailboxes(accountID: account.id).map(\.name)
        XCTAssertEqual(Set(cached), Set(discovered.map(\.name)))
    }

    // MARK: Bodies and attachments

    func testLoadConversationFetchesMissingBodiesOnceThenReadsTheCache() async throws {
        await server.add(incoming("Plan", id: "<a@x>", minutes: 0), body: MessageBody(text: "first", hasHTML: false))
        await server.add(incoming("Re: Plan", id: "<b@x>", inReplyTo: "<a@x>", minutes: 5), body: MessageBody(text: "second", hasHTML: false))
        try await sync.syncInbox(login: login)
        let id = try await onlyThread().id

        let firstOpen = try await sync.loadConversation(id: id, login: login)
        let opened = try XCTUnwrap(firstOpen)
        XCTAssertEqual(opened.messages.map(\.bodyText), ["first", "second"])
        let fetchesAfterOpen = await server.calls(.fetchTextBodies)
        XCTAssertEqual(fetchesAfterOpen.last, .fetchTextBodies(mailbox: "INBOX", uids: [1]), "only the body the backfill skipped")

        _ = try await sync.loadConversation(id: id, login: login)
        let fetchesAfterReopen = await server.calls(.fetchTextBodies)
        XCTAssertEqual(fetchesAfterReopen.count, fetchesAfterOpen.count, "a second open is served from the store")

        let unknown = try await sync.loadConversation(id: "nope", login: login)
        XCTAssertNil(unknown)
    }

    func testFetchHTMLBodyCarriesInlineImages() async throws {
        let logo = Data([0x89, 0x50])
        await server.add(
            incoming("Plan", id: "<a@x>"),
            html: HTMLBody(html: "<p>hi</p>", images: [InlineImagePart(contentID: "logo", mimeType: "image/png", data: logo)])
        )
        await server.add(incoming("Plain", id: "<p@x>", minutes: 1))
        try await sync.syncInbox(login: login)

        let fetched = try await sync.fetchHTMLBody(messageID: "mid:<a@x>", login: login)
        let body = try XCTUnwrap(fetched)
        XCTAssertEqual(body.html, "<p>hi</p>")
        XCTAssertEqual(body.inlineImages.map(\.contentID), ["logo"])
        XCTAssertEqual(body.inlineImages.first?.data, logo)

        let plain = try await sync.fetchHTMLBody(messageID: "mid:<p@x>", login: login)
        XCTAssertNil(plain, "a message without HTML yields nothing")
        let unknown = try await sync.fetchHTMLBody(messageID: "mid:<zzz@x>", login: login)
        XCTAssertNil(unknown)
    }

    func testFetchAttachmentPullsThePartOverTheSession() async throws {
        let bytes = Data("hello".utf8)
        let uid = await server.add(incoming("Plan", id: "<a@x>"))
        await server.addAttachment(bytes, to: "INBOX", uid: uid, partID: "2")
        try await sync.syncInbox(login: login)

        let data = try await sync.fetchAttachment(messageID: "mid:<a@x>", partID: "2", login: login)
        XCTAssertEqual(data, bytes)

        do {
            _ = try await sync.fetchAttachment(messageID: "mid:<a@x>", partID: "9", login: login)
            XCTFail("a missing part throws from the engine")
        } catch MailEngineError.partNotFound {}

        let unknown = try await sync.fetchAttachment(messageID: "mid:<zzz@x>", partID: "2", login: login)
        XCTAssertNil(unknown, "an unknown message has nothing to fetch")
    }

    // MARK: Sending

    func testSendFilesALocalCopyAndAServerSentCopy() async throws {
        let draft = newDraft()

        try await sync.send(draft, login: login)

        let delivered = await sender.sent.map(\.messageID)
        XCTAssertEqual(delivered, [draft.messageID])
        let copies = await server.sentCopies.map(\.messageID)
        XCTAssertEqual(copies, [draft.messageID])
        let thread = try await onlyThread()
        XCTAssertEqual(thread.messages.first?.sendState, .sent)
        XCTAssertEqual(thread.subject, "Hello")
        let inbox = try await inboxSummaries()
        XCTAssertTrue(inbox.isEmpty, "a sent-only conversation stays out of the inbox")
    }

    func testSendLeavesSentToAProviderThatFilesItsOwnCopy() async throws {
        let providers = [
            Account(emailAddress: "me@gmail.com", imapHost: "imap.gmail.com", smtpHost: "smtp.gmail.com"),
            Account(emailAddress: "me@contoso.onmicrosoft.com", imapHost: "outlook.office365.com", smtpHost: "smtp.office365.com"),
        ]
        for provider in providers {
            let server = FakeMailServer()
            let sender = FakeMailSender()
            let service = SyncService(account: provider, store: store, engine: server, sender: sender)

            try await service.send(newDraft(), login: login)

            let delivered = await sender.sent
            XCTAssertEqual(delivered.count, 1, provider.imapHost)
            let copies = await server.sentCopies
            XCTAssertTrue(copies.isEmpty, "\(provider.imapHost) files its own copy; a second would show twice elsewhere")
        }
    }

    func testAReplyMarksTheMessageItAnswersAnswered() async throws {
        let uid = await server.add(incoming("Lunch", id: "<ask@x>"))
        try await sync.syncInbox(login: login)
        let reply = OutgoingDraft(
            from: account.me,
            to: [Participant(address: "pat@x.com")],
            subject: "Re: Lunch",
            body: "Noon works.",
            inReplyTo: "<ask@x>",
            references: ["<ask@x>"],
            messageID: "<reply@x>",
            date: Date(timeIntervalSince1970: 6_000)
        )

        try await sync.send(reply, login: login)

        let answered = await server.calls(.setAnswered)
        XCTAssertEqual(answered, [.setAnswered(mailbox: "INBOX", uids: [uid])])
    }

    func testRefusedSendStoresNothing() async throws {
        await sender.failNext()

        do {
            try await sync.send(newDraft(), login: login)
            XCTFail("expected the SMTP failure to propagate")
        } catch is FakeMailSender.ScriptedFailure {}

        let summaries = try await allSummaries()
        XCTAssertTrue(summaries.isEmpty)
        let copies = await server.sentCopies
        XCTAssertTrue(copies.isEmpty, "nothing reaches Sent for mail that never went")
    }

    func testFailedSentCopyKeepsTheLocalCopy() async throws {
        await server.fail(.saveToSent)

        try await sync.send(newDraft(), login: login)

        let thread = try await onlyThread()
        XCTAssertEqual(thread.messages.first?.sendState, .sent, "the mail went; the server copy is a reconciliation detail")
        let copies = await server.sentCopies
        XCTAssertTrue(copies.isEmpty)
    }

    func testASentCopyTheServerRefusedIsSavedAtTheNextSync() async throws {
        await server.fail(.saveToSent)
        try await sync.send(newDraft(), login: login)
        await server.succeed(.saveToSent)

        try await sync.syncInbox(login: login)
        try await sync.syncInbox(login: login)

        let copies = await server.sentCopies
        XCTAssertEqual(copies.count, 1, "saved once, then no longer owed")
    }

    func testRecordLocalFlipsAFailedBubbleToSentInPlace() async throws {
        let draft = newDraft()

        try await sync.recordLocal(draft, state: .failed)
        let failed = try await onlyThread()
        XCTAssertEqual(failed.messages.map(\.sendState), [.failed])

        try await sync.recordLocal(draft, state: .sent)
        let sent = try await onlyThread()
        XCTAssertEqual(sent.messages.map(\.sendState), [.sent], "the same Message-ID upserts one row")
    }

    // MARK: Drafts

    func testSaveDraftReplacesThePriorServerCopyOnEdit() async throws {
        let first = try await sync.saveDraft(savedDraft(body: "v1"), login: login)
        XCTAssertEqual(first, 1)

        let second = try await sync.saveDraft(savedDraft(body: "v2"), login: login)

        XCTAssertEqual(second, 2)
        let appends = await server.calls(.saveToDrafts)
        XCTAssertEqual(appends, [
            .saveToDrafts(messageID: "<draft@x>"),
            .saveToDrafts(messageID: "<draft@x>"),
        ])
        let serverDrafts = await server.uids(in: "Drafts")
        XCTAssertEqual(serverDrafts, [2], "the edit replaced the old copy rather than stacking")
        let local = try await store.threadSummaries(accountID: account.id, mailboxName: "Drafts")
        XCTAssertEqual(local.count, 1)
        let thread = try await onlyThread()
        XCTAssertEqual(thread.messages.first?.bodyText, "v2")
    }

    func testRefusedDraftAppendStoresNothing() async throws {
        await server.fail(.saveToDrafts)

        do {
            try await sync.saveDraft(savedDraft(body: "v1"), login: login)
            XCTFail("expected the APPEND failure to propagate")
        } catch is FakeMailServer.ScriptedFailure {}

        let local = try await store.threadSummaries(accountID: account.id, mailboxName: "Drafts")
        XCTAssertTrue(local.isEmpty)
    }

    func testDeleteDraftExpungesTheServerCopyAndDropsTheThread() async throws {
        try await sync.saveDraft(savedDraft(body: "v1"), login: login)

        try await sync.deleteDraft(DraftContext(messageID: "<draft@x>"), login: login)

        let removed = await server.calls(.removeDraft)
        XCTAssertEqual(removed, [.removeDraft(messageID: "<draft@x>")])
        let serverDrafts = await server.uids(in: "Drafts")
        XCTAssertTrue(serverDrafts.isEmpty)
        let summaries = try await allSummaries()
        XCTAssertTrue(summaries.isEmpty)
    }

    func testDeleteDraftExpungesADraftSyncedFromANamedDraftsFolder() async throws {
        await server.renameFolder("Drafts", to: "[Gmail]/Drafts")
        try await sync.saveDraft(savedDraft(body: "v1"), login: login)
        try await sync.syncFolder(mailbox: "[Gmail]/Drafts", role: .drafts, login: login)

        try await sync.deleteDraft(DraftContext(messageID: "<draft@x>"), login: login)

        let serverDrafts = await server.uids(in: "[Gmail]/Drafts")
        XCTAssertTrue(serverDrafts.isEmpty)
        let summaries = try await allSummaries()
        XCTAssertTrue(summaries.isEmpty)
    }

    func testADraftAlsoListedInAllMailIsEditedAndDeletedWithoutTouchingAnotherDraft() async throws {
        await server.renameFolder("Drafts", to: "[Gmail]/Drafts")
        await server.addFolder(MailboxInfo(name: "[Gmail]/All Mail"))
        await server.add(incoming("Plan", id: "<a@x>"), to: "[Gmail]/All Mail")
        try await sync.saveDraft(savedDraft(body: "v1"), login: login)
        await server.add(incoming("Other", id: "<other@x>"), to: "[Gmail]/Drafts")
        await server.add(incoming("Draft", id: "<draft@x>"), to: "[Gmail]/All Mail")
        try await sync.syncFolder(mailbox: "[Gmail]/All Mail", role: nil, login: login)

        try await sync.saveDraft(savedDraft(body: "v2"), login: login)

        var drafts = await server.messages(in: "[Gmail]/Drafts").compactMap(\.messageID)
        XCTAssertEqual(drafts.sorted(), ["<draft@x>", "<other@x>"], "the edit replaced its own copy and left the other draft")

        try await sync.deleteDraft(DraftContext(messageID: "<draft@x>"), login: login)

        drafts = await server.messages(in: "[Gmail]/Drafts").compactMap(\.messageID)
        XCTAssertEqual(drafts, ["<other@x>"])
    }

    // MARK: Flags

    func testSetReadReachesEveryFolderTheThreadSpans() async throws {
        let thread = try await seedThreadAcrossTwoFolders()

        try await sync.setRead(threadIDs: [thread.id], seen: true, login: login)

        let calls = await server.calls(.setSeen)
        XCTAssertEqual(Set(calls), [
            .setSeen(true, mailbox: "INBOX", uids: [1]),
            .setSeen(true, mailbox: "Archive", uids: [1]),
        ])
        let inboxFlags = await server.messages(in: "INBOX").first?.flags
        XCTAssertEqual(inboxFlags, ["\\Seen"])
        let summary = try await allSummaries().first
        XCTAssertEqual(summary?.isUnread, false)

        try await sync.setRead(threadIDs: [thread.id], seen: false, login: login)
        let reread = try await allSummaries().first
        XCTAssertEqual(reread?.isUnread, true)
    }

    func testMarkUnreadMarksTheNewestMessageSomeoneElseSent() async throws {
        await server.add(incoming("Plan", id: "<a@x>", minutes: 0, flags: ["\\Seen"]))
        await server.add(incoming("Re: Plan", id: "<b@x>", from: "Ben <ben@x.com>", inReplyTo: "<a@x>", minutes: 5, flags: ["\\Seen"]))
        await server.add(incoming("Re: Plan", id: "<c@x>", from: "Me <ME@x.com>", inReplyTo: "<b@x>", minutes: 9, flags: ["\\Seen"]))
        let synced = try await sync.syncInbox(login: login)
        let plan = try XCTUnwrap(synced.first?.id)

        try await sync.setRead(threadIDs: [plan], seen: false, login: login)

        let calls = await server.calls(.setSeen)
        XCTAssertEqual(calls, [.setSeen(false, mailbox: "INBOX", uids: [2])])
        let flags = await server.messages(in: "INBOX").map(\.flags)
        XCTAssertEqual(flags, [["\\Seen"], [], ["\\Seen"]])
        let summary = try await allSummaries().first
        XCTAssertEqual(summary?.isUnread, true)
    }

    func testAReplyGoesToTheReplyToTheSyncStored() async throws {
        var notice = incoming("New submission", id: "<a@x>", from: "Forms <forms@site.example>")
        notice.replyTo = ["Visitor <visitor@x.com>"]
        await server.add(notice)
        let synced = try await sync.syncInbox(login: login)
        let id = try XCTUnwrap(synced.first?.id)

        let loaded = try await sync.loadConversation(id: id, login: login)
        let thread = try XCTUnwrap(loaded)

        let (to, _) = ReplyBuilder.replyAllRecipients(to: thread, as: account, names: .unnamed)
        XCTAssertEqual(to.map(\.address), ["visitor@x.com"])
    }

    func testSetFlaggedReachesEveryFolderTheThreadSpans() async throws {
        let thread = try await seedThreadAcrossTwoFolders()

        try await sync.setFlagged(threadIDs: [thread.id], flagged: true, login: login)

        let calls = await server.calls(.setFlagged)
        XCTAssertEqual(Set(calls), [
            .setFlagged(true, mailbox: "INBOX", uids: [1]),
            .setFlagged(true, mailbox: "Archive", uids: [1]),
        ])
        let archiveFlags = await server.messages(in: "Archive").first?.flags
        XCTAssertEqual(archiveFlags, ["\\Flagged"])
        let summary = try await allSummaries().first
        XCTAssertEqual(summary?.isFlagged, true)
    }

    // MARK: Moves

    func testTrashMovesEveryMessageAndDropsTheThread() async throws {
        let thread = try await seedThreadAcrossTwoFolders()

        try await sync.trash(threadIDs: [thread.id], login: login)

        let inbox = await server.uids(in: "INBOX")
        let archive = await server.uids(in: "Archive")
        let trash = await server.messages(in: "Trash").map(\.subject)
        XCTAssertTrue(inbox.isEmpty)
        XCTAssertTrue(archive.isEmpty)
        XCTAssertEqual(Set(trash), ["Plan", "Re: Plan"])
        let summaries = try await allSummaries()
        XCTAssertTrue(summaries.isEmpty)
    }

    func testArchiveJunkAndMoveFileIntoTheirFolders() async throws {
        await server.add(incoming("A", id: "<a@x>", minutes: 0))
        await server.add(incoming("J", id: "<j@x>", minutes: 1))
        await server.add(incoming("M", id: "<m@x>", minutes: 2))
        let summaries = try await sync.syncInbox(login: login)
        let ids = Dictionary(uniqueKeysWithValues: summaries.map { ($0.subject, $0.id) })

        try await sync.archive(threadIDs: [ids["A"]!], login: login)
        try await sync.junk(threadIDs: [ids["J"]!], login: login)
        try await sync.move(threadIDs: [ids["M"]!], to: "Projects", login: login)

        let archive = await server.messages(in: "Archive").map(\.subject)
        let junk = await server.messages(in: "Junk").map(\.subject)
        let projects = await server.messages(in: "Projects").map(\.subject)
        let inbox = await server.uids(in: "INBOX")
        XCTAssertEqual(archive, ["A"])
        XCTAssertEqual(junk, ["J"])
        XCTAssertEqual(projects, ["M"])
        XCTAssertTrue(inbox.isEmpty)
        let remaining = try await inboxSummaries()
        XCTAssertTrue(remaining.isEmpty)
    }

    func testTrashLeavesAFolderTheServerRenumberedAlone() async throws {
        await server.add(incoming("Plan", id: "<a@x>"))
        await server.add(incoming("Budget", id: "<b@x>", minutes: 1))
        let synced = try await sync.syncInbox(login: login)
        let plan = try XCTUnwrap(synced.first { $0.subject == "Plan" }?.id)
        // Budget takes Plan's old UID 1 once the server renumbers.
        await server.delete(uid: 1)
        await server.renumber()

        try? await sync.trash(threadIDs: [plan], login: login)

        let trash = await server.messages(in: "Trash").map(\.subject)
        XCTAssertTrue(trash.isEmpty, "a cached UID from before the renumber names another message")
        let inbox = await server.messages(in: "INBOX").map(\.subject)
        XCTAssertEqual(inbox, ["Budget"])
    }

    func testOpeningAConversationFetchesNothingFromARenumberedFolder() async throws {
        await server.add(incoming("Zero", id: "<z@x>"), body: MessageBody(text: "zero", hasHTML: false))
        await server.add(incoming("Plan", id: "<a@x>", minutes: 1), body: MessageBody(text: "first", hasHTML: false))
        await server.add(incoming("Re: Plan", id: "<b@x>", inReplyTo: "<a@x>", minutes: 5), body: MessageBody(text: "second", hasHTML: false))
        let synced = try await sync.syncInbox(login: login)
        let plan = try XCTUnwrap(synced.first { $0.subject == "Plan" || $0.subject == "Re: Plan" }?.id)
        // Plan's cached UID 2 names "Re: Plan" once the server renumbers.
        await server.delete(uid: 1)
        await server.renumber()

        let opened = try await sync.loadConversation(id: plan, login: login)

        let first = opened?.messages.first { $0.subject == "Plan" }
        XCTAssertNotEqual(first?.bodyText, "second", "a stale UID fetched another message's body")
    }

    func testMarkingReadLeavesAFolderTheServerRenumberedAlone() async throws {
        await server.add(incoming("Plan", id: "<a@x>"))
        await server.add(incoming("Budget", id: "<b@x>", minutes: 1))
        let synced = try await sync.syncInbox(login: login)
        let plan = try XCTUnwrap(synced.first { $0.subject == "Plan" }?.id)
        await server.delete(uid: 1)
        await server.renumber()

        try? await sync.setRead(threadIDs: [plan], seen: true, login: login)

        let budget = await server.messages(in: "INBOX").first
        XCTAssertEqual(budget?.subject, "Budget")
        XCTAssertFalse(budget?.flags.contains("\\Seen") ?? true)
    }

    func testServerRefusalLeavesTheStoreIntact() async throws {
        await server.add(incoming("Plan", id: "<a@x>"))
        let synced = try await sync.syncInbox(login: login)
        let id = try XCTUnwrap(synced.first?.id)
        await server.fail(.trash)

        do {
            try await sync.trash(threadIDs: [id], login: login)
            XCTFail("expected the server refusal to propagate")
        } catch is FakeMailServer.ScriptedFailure {}

        let summaries = try await inboxSummaries()
        XCTAssertEqual(summaries.map(\.subject), ["Plan"], "the local copy stays until the server agrees")
        let inbox = await server.uids(in: "INBOX")
        XCTAssertEqual(inbox, [1])
    }

    func testASplitThreadDropsLocallyOnlyWhatTheServerAccepted() async throws {
        let thread = try await seedThreadAcrossTwoFolders()
        await server.fail(.trash, in: "Archive")

        do {
            try await sync.trash(threadIDs: [thread.id], login: login)
            XCTFail("expected the Archive refusal to propagate")
        } catch is FakeMailServer.ScriptedFailure {}

        // INBOX's message went to Trash and left the store; Archive's stayed on
        // both sides, so the list agrees with the server.
        let inbox = await server.uids(in: "INBOX")
        XCTAssertTrue(inbox.isEmpty)
        let trash = await server.messages(in: "Trash").map(\.subject)
        XCTAssertEqual(trash, ["Plan"])
        let archive = await server.messages(in: "Archive").map(\.subject)
        XCTAssertEqual(archive, ["Re: Plan"])
        let remaining = try await onlyThread()
        XCTAssertEqual(remaining.messages.map(\.subject), ["Re: Plan"])
        let attempts = await server.calls(.trash)
        XCTAssertEqual(attempts.count, 2, "a refusal in one folder doesn't stop the other")
    }

    func testASplitMoveContinuesPastARefusedFolder() async throws {
        let thread = try await seedThreadAcrossTwoFolders()
        await server.fail(.move, in: "INBOX")

        do {
            try await sync.move(threadIDs: [thread.id], to: "Projects", login: login)
            XCTFail("expected the INBOX refusal to propagate")
        } catch is FakeMailServer.ScriptedFailure {}

        let projects = await server.messages(in: "Projects").map(\.subject)
        XCTAssertEqual(projects, ["Re: Plan"], "the Archive half moved despite INBOX refusing")
        let inbox = await server.messages(in: "INBOX").map(\.subject)
        XCTAssertEqual(inbox, ["Plan"])
        let remaining = try await onlyThread()
        XCTAssertEqual(remaining.messages.map(\.subject), ["Plan"])
    }

    func testLocalOnlyThreadIsDroppedWithoutAServerCall() async throws {
        try await sync.recordLocal(newDraft(), state: .failed)
        let id = try await onlyThread().id

        try await sync.trash(threadIDs: [id], login: login)

        let trashed = await server.calls(.trash)
        XCTAssertTrue(trashed.isEmpty, "a never-delivered bubble has no server copy to move")
        let summaries = try await allSummaries()
        XCTAssertTrue(summaries.isEmpty)
    }

    func testASelectionMovesInOneCallPerFolder() async throws {
        await server.add(incoming("A", id: "<a@x>", minutes: 0))
        await server.add(incoming("B", id: "<b@x>", minutes: 1))
        await server.add(incoming("C", id: "<c@x>", minutes: 2))
        let ids = try await sync.syncInbox(login: login).map(\.id)

        try await sync.trash(threadIDs: ids, login: login)

        let calls = await server.calls(.trash)
        XCTAssertEqual(calls.count, 1, "three conversations in one folder cost one server move")
        let trash = await server.messages(in: "Trash").map(\.subject)
        XCTAssertEqual(Set(trash), ["A", "B", "C"])
        let summaries = try await inboxSummaries()
        XCTAssertTrue(summaries.isEmpty)
    }

    // MARK: Server search

    func testServerSearchCachesMatchesOlderThanTheSyncedWindow() async throws {
        await server.add(incoming("Budget", id: "<old@x>", minutes: 0), body: MessageBody(text: "Q3 numbers", hasHTML: false))
        await server.add(incoming("Plan", id: "<new@x>", minutes: 5))
        try await sync.syncInbox(login: login, limit: 1)
        let before = try await inboxSummaries()
        XCTAssertEqual(before.map(\.subject), ["Plan"], "the older message sits outside the window")

        let ids = try await sync.searchServer("q3", in: "INBOX", login: login)

        XCTAssertEqual(ids, ["mid:<old@x>"])
        let hits = try await store.threadSummaries(containingMessages: ids, accountID: account.id)
        XCTAssertEqual(hits.map(\.subject), ["Budget"])
        XCTAssertEqual(hits.first?.preview, "Q3 numbers", "the hit's body is fetched for its preview")
        let calls = await server.calls(.searchEnvelopes)
        XCTAssertEqual(calls, [.searchEnvelopes(mailbox: "INBOX", text: "q3", limit: 50)])
    }

    func testServerSearchWithNoMatchesLeavesTheStoreAlone() async throws {
        await server.add(incoming("Plan", id: "<a@x>"))
        try await sync.syncInbox(login: login)

        let ids = try await sync.searchServer("budget", in: "INBOX", login: login)

        XCTAssertTrue(ids.isEmpty)
        let summaries = try await allSummaries()
        XCTAssertEqual(summaries.map(\.subject), ["Plan"])
    }

    // MARK: Watching

    func testWatchInboxYieldsOnServerChangesAndEndsWhenStopped() async throws {
        let changes = try await sync.watchInbox(login: login)
        var iterator = changes.makeAsyncIterator()
        let watching = await server.isWatching
        XCTAssertTrue(watching)

        await server.tick()
        let first: Void? = await iterator.next()
        XCTAssertNotNil(first)

        await sync.stopWatching()
        let end: Void? = await iterator.next()
        XCTAssertNil(end, "stopping the watch finishes the stream")
        let stillWatching = await server.isWatching
        XCTAssertFalse(stillWatching)
    }

    func testDisconnectClosesTheSession() async throws {
        try await sync.syncInbox(login: login)
        let before = await server.session
        XCTAssertNotNil(before)

        await sync.disconnect()

        let after = await server.session
        XCTAssertNil(after)
    }
}

extension SyncServiceTests {
    private var meetingAccount: Account {
        Account(emailAddress: "me@example.org", imapHost: "imap.example.org", smtpHost: "smtp.example.org")
    }

    private var meetingSync: SyncService {
        SyncService(account: meetingAccount, store: store, engine: server, sender: sender)
    }

    private func stored(_ messageID: String?) async throws -> Message? {
        let id = try "mid:\(XCTUnwrap(messageID))"
        guard let threadID = try await store.threadID(ofMessage: id, accountID: meetingAccount.id) else { return nil }
        return try await store.thread(id: threadID, accountID: meetingAccount.id)?.messages.first { $0.id == id }
    }

    func testASeenInvitationWhoseBodyIsNeverFetchedHasItsInvite() async throws {
        let fixture = try FixtureMessage.load("outlook-invitation")
        var invitation = fixture.envelope
        invitation.flags = ["\\Seen"]
        await server.add(invitation, body: fixture.body)
        await server.fail(.fetchTextBodies)

        try await meetingSync.syncInbox(login: login)

        let message = try await stored(invitation.messageID)
        XCTAssertEqual(message?.invite?.uid, "xec4d31499df0a0b0")
        XCTAssertNil(message?.bodyText)
    }

    func testASentAnswerBehindItsThreadsNewestHasItsInvite() async throws {
        let (invitation, invitationBody) = try FixtureMessage.load("outlook-invitation")
        let (answer, answerBody) = try FixtureMessage.load("outlook-sent-answer")
        await server.add(invitation, body: invitationBody)
        await server.add(answer, to: "Sent", body: answerBody)
        for (index, minutes) in [20, 30].enumerated() {
            var reply = incoming("Re: Test from Zirbe Test (outlook.com personal)", id: "<follow-\(index)@example.com>", from: "Outlook Organizer <organizer-outlook@example.com>", inReplyTo: invitation.messageID)
            reply.date = answer.date?.addingTimeInterval(TimeInterval(minutes * 60))
            await server.add(reply)
        }
        await server.fail(.fetchTextBodies)

        try await meetingSync.syncInbox(login: login)

        let stored = try await stored(answer.messageID)
        XCTAssertEqual(stored?.invite?.method, .reply)
        let answerThread = try await store.threadID(ofMessage: "mid:\(XCTUnwrap(answer.messageID))", accountID: meetingAccount.id)
        let invitationThread = try await store.threadID(ofMessage: "mid:\(XCTUnwrap(invitation.messageID))", accountID: meetingAccount.id)
        XCTAssertEqual(answerThread, invitationThread)
    }

    func testAHeldCalendarIsNotDownloadedAgain() async throws {
        let answer = try FixtureMessage.load("outlook-sent-answer").envelope
        var received = answer
        received.from = "Pat <pat@example.com>"
        await server.add(received)

        try await meetingSync.syncInbox(login: login)
        try await meetingSync.syncInbox(login: login)

        let downloads = await server.calendarDownloads
        XCTAssertEqual(downloads, 1)
        let message = try await stored(answer.messageID)
        XCTAssertEqual(message?.invite?.method, .reply)
        let arrivals = try await store.unnotifiedInboxArrivals(accountID: meetingAccount.id)
        XCTAssertEqual(arrivals.map(\.kinds), [[.invitationReplies]])
    }

    func testALargeCalendarWaitsForTheBody() async throws {
        let fixture = try FixtureMessage.load("outlook-invitation")
        var invitation = fixture.envelope
        invitation.parts[0].size = 300_000
        await server.add(invitation, body: fixture.body)
        await server.fail(.fetchTextBodies)

        let summaries = try await meetingSync.syncInbox(login: login)
        let before = try await stored(invitation.messageID)
        XCTAssertNil(before?.invite)

        await server.succeed(.fetchTextBodies)
        let thread = try await meetingSync.loadConversation(id: XCTUnwrap(summaries.first?.id), login: login)
        XCTAssertEqual(thread?.messages.first?.invite?.uid, "xec4d31499df0a0b0")
    }
}
