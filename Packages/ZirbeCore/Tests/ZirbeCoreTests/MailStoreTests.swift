// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import XCTest
import GRDB
import ZirbeMail
@testable import ZirbeCore

final class MailStoreTests: XCTestCase {
    private func account() -> Account {
        Account(emailAddress: "me@x.com", imapHost: "imap.x.com", smtpHost: "smtp.x.com")
    }

    private func msg(
        id: String,
        references: [String] = [],
        subject: String?,
        from: String,
        to: [String] = [],
        minutes: Int,
        seen: Bool = true
    ) -> Message {
        Message(
            messageID: id,
            references: references,
            subject: subject,
            from: Participant(address: from),
            to: to.map { Participant(address: $0) },
            date: Date(timeIntervalSince1970: TimeInterval(minutes * 60)),
            flags: seen ? [.seen] : []
        )
    }

    func testPinSortsToTopSurvivesRethreadAndUnpins() async throws {
        let store = try MailStore()
        let acct = account()
        try await store.upsert(acct)

        let older = msg(id: "<a@x>", subject: "Lunch", from: "p@x.com", minutes: 1)
        let newer = msg(id: "<z@x>", subject: "Invoice", from: "r@x.com", minutes: 5)
        try await store.save([older, newer], accountID: acct.id, mailboxName: "INBOX")
        try await store.rethread(accountID: acct.id)

        // By recency the newer Invoice leads.
        var summaries = try await store.threadSummaries(accountID: acct.id)
        XCTAssertEqual(summaries.map(\.subject), ["Invoice", "Lunch"])

        // Pin the older Lunch: it jumps to the top and reads as pinned.
        let lunchID = try XCTUnwrap(summaries.first { $0.subject == "Lunch" }?.id)
        try await store.setPinned(true, threadID: lunchID, accountID: acct.id)
        summaries = try await store.threadSummaries(accountID: acct.id)
        XCTAssertEqual(summaries.map(\.subject), ["Lunch", "Invoice"])
        XCTAssertTrue(summaries.first { $0.subject == "Lunch" }?.isPinned ?? false)
        XCTAssertFalse(summaries.first { $0.subject == "Invoice" }?.isPinned ?? true)

        // The pin is keyed by thread id, not stored on the rebuilt thread row, so
        // it survives a rethread.
        try await store.rethread(accountID: acct.id)
        summaries = try await store.threadSummaries(accountID: acct.id)
        XCTAssertEqual(summaries.map(\.subject), ["Lunch", "Invoice"])

        // Unpin restores recency order.
        try await store.setPinned(false, threadID: lunchID, accountID: acct.id)
        summaries = try await store.threadSummaries(accountID: acct.id)
        XCTAssertEqual(summaries.map(\.subject), ["Invoice", "Lunch"])
        XCTAssertFalse(summaries.contains { $0.isPinned })
    }

    func testAlertIsSetAndCleared() async throws {
        let store = try MailStore()
        let acct = account()
        try await store.upsert(acct)
        try await store.save([msg(id: "<a@x>", subject: "Lunch", from: "p@x.com", minutes: 1)], accountID: acct.id, mailboxName: "INBOX")
        try await store.rethread(accountID: acct.id)
        let listed = try await store.threadSummaries(accountID: acct.id)
        let id = try XCTUnwrap(listed.first?.id)

        try await store.setAlert(.mute, threadID: id, accountID: acct.id)
        var summaries = try await store.threadSummaries(accountID: acct.id)
        XCTAssertEqual(summaries.first?.alert, .mute)

        try await store.setAlert(.always, threadID: id, accountID: acct.id)
        summaries = try await store.threadSummaries(accountID: acct.id)
        XCTAssertEqual(summaries.first?.alert, .always)

        try await store.setAlert(.default, threadID: id, accountID: acct.id)
        summaries = try await store.threadSummaries(accountID: acct.id)
        XCTAssertEqual(summaries.first?.alert, .default)
    }

    func testAlertFollowsARethread() async throws {
        let store = try MailStore()
        let acct = account()
        try await store.upsert(acct)

        let a = msg(id: "<a@x>", subject: "Plan", from: "p@x.com", minutes: 1)
        try await store.save([a], accountID: acct.id, mailboxName: "INBOX")
        try await store.rethread(accountID: acct.id)
        var summaries = try await store.threadSummaries(accountID: acct.id)
        let originalID = try XCTUnwrap(summaries.first?.id)
        try await store.setAlert(.mute, threadID: originalID, accountID: acct.id)

        let b = msg(id: "<b@x>", references: ["<a0@x>", "<a@x>"], subject: "Re: Plan", from: "q@x.com", to: ["p@x.com"], minutes: 2)
        try await store.save([b], accountID: acct.id, mailboxName: "INBOX")
        try await store.rethread(accountID: acct.id)
        summaries = try await store.threadSummaries(accountID: acct.id)
        XCTAssertEqual(summaries.count, 1)
        XCTAssertNotEqual(summaries.first?.id, originalID)
        XCTAssertEqual(summaries.first?.alert, .mute)
    }

    func testAccountRemovalClearsAlerts() async throws {
        let store = try MailStore()
        let acct = account()
        try await store.upsert(acct)
        let a = msg(id: "<a@x>", subject: "Plan", from: "p@x.com", minutes: 1)
        try await store.save([a], accountID: acct.id, mailboxName: "INBOX")
        try await store.rethread(accountID: acct.id)
        let listed = try await store.threadSummaries(accountID: acct.id)
        let id = try XCTUnwrap(listed.first?.id)
        try await store.setAlert(.mute, threadID: id, accountID: acct.id)

        try await store.eraseAccount(acct.id)
        try await store.upsert(acct)
        try await store.save([a], accountID: acct.id, mailboxName: "INBOX")
        try await store.rethread(accountID: acct.id)
        let summaries = try await store.threadSummaries(accountID: acct.id)
        XCTAssertEqual(summaries.first?.id, id)
        XCTAssertEqual(summaries.first?.alert, .default)
    }

    func testAccountRemovalClearsTheInviteRebuildList() async throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("zirbe-erase-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let dbPath = directory.appendingPathComponent("mail.sqlite").path
        let acct = account()
        var a = msg(id: "<a@x>", subject: "Plan", from: "p@x.com", minutes: 1)
        a.uid = 1
        do {
            let store = try MailStore(path: dbPath)
            try await store.upsert(acct)
            try await store.save([a], accountID: acct.id, mailboxName: "INBOX")
        }
        do {
            let database = try DatabaseQueue(path: dbPath)
            try await database.write { db in
                try db.execute(sql: "INSERT INTO inviteRebuild (accountID, id) VALUES (?, ?)", arguments: [acct.id, a.id])
            }
        }

        let store = try MailStore(path: dbPath)
        try await store.eraseAccount(acct.id)
        try await store.upsert(acct)
        try await store.save([a], accountID: acct.id, mailboxName: "INBOX")
        let pending = try await store.invitesToRebuild(accountID: acct.id)
        XCTAssertTrue(pending.isEmpty)
    }

    func testAPrivateReplyIsItsOwnConversationAndLeavesTheOriginalAlone() async throws {
        let store = try MailStore()
        let acct = account()
        try await store.upsert(acct)

        let root = Message(messageID: "<root@x>", uid: 1, subject: "Renewal", from: Participant(address: "relay@x.net"), to: [Participant(address: "me@x.com")], date: Date(timeIntervalSince1970: 60))
        let reply = Message(messageID: "<p@x>", uid: 2, inReplyTo: "<root@x>", references: ["<root@x>"], subject: "Re: Renewal", from: Participant(address: "peter@x.com"), to: [Participant(address: "me@x.com")], date: Date(timeIntervalSince1970: 120))
        try await store.save([root, reply], accountID: acct.id, mailboxName: "INBOX")
        try await store.rethread(accountID: acct.id)

        let summaries = try await store.threadSummaries(accountID: acct.id)
        XCTAssertEqual(Set(summaries.map(\.id)), ["mid:<root@x>", "mid:<root@x>/mid:<p@x>"])
        let loaded = try await store.thread(id: "mid:<root@x>/mid:<p@x>", accountID: acct.id)
        let side = try XCTUnwrap(loaded)
        XCTAssertEqual(side.context?.messageID, "<root@x>")
        XCTAssertEqual(side.messages.map(\.messageID), ["<p@x>"])

        let refs = try await store.messageRefs(threadIDs: [side.id], accountID: acct.id)
        XCTAssertEqual(refs.map(\.uid), [2])
        let needing = try await store.messagesNeedingBodies(threadID: side.id, accountID: acct.id)
        XCTAssertEqual(Set(needing.map(\.uid)), [1, 2])

        try await store.setAliases(["hello@x.com"], accountID: acct.id)
        let stored = try await store.accounts()
        XCTAssertEqual(stored.first?.aliases, ["hello@x.com"])
        XCTAssertTrue(stored.first?.owns("Hello@X.com") == true)
    }

    func testBlockedSenderRefsAndListManagement() async throws {
        let store = try MailStore()
        let acct = account()
        try await store.upsert(acct)

        // Two INBOX messages, one from the sender we'll block (stored mixed-case
        // to prove matching folds case) and one from someone else, plus a message
        // in another folder from the blocked sender that must be left untouched.
        let blocked = Message(messageID: "<b1@x>", uid: 10, subject: "Spam", from: Participant(address: "Spammer@X.com"), date: Date(timeIntervalSince1970: 60))
        let keep = Message(messageID: "<k1@x>", uid: 11, subject: "Hi", from: Participant(address: "friend@x.com"), date: Date(timeIntervalSince1970: 120))
        let elsewhere = Message(messageID: "<e1@x>", uid: 12, subject: "Old spam", from: Participant(address: "spammer@x.com"), date: Date(timeIntervalSince1970: 30))
        try await store.save([blocked, keep], accountID: acct.id, mailboxName: "INBOX")
        try await store.save([elsewhere], accountID: acct.id, mailboxName: "Archive")

        // Nothing blocked yet: no refs, empty list.
        var refs = try await store.blockedInboxRefs(accountID: acct.id)
        XCTAssertTrue(refs.isEmpty)
        var list = try await store.blockedSenders(accountID: acct.id)
        XCTAssertTrue(list.isEmpty)

        // Block the sender, typed in yet another case than stored or queried.
        try await store.setBlocked(true, address: "SPAMMER@x.com", accountID: acct.id)
        list = try await store.blockedSenders(accountID: acct.id)
        XCTAssertEqual(list, ["spammer@x.com"])

        // Only the blocked sender's INBOX message is returned: the friend's INBOX
        // message and the blocked sender's Archive message are left out.
        refs = try await store.blockedInboxRefs(accountID: acct.id)
        XCTAssertEqual(refs.map(\.uid), [10])
        XCTAssertEqual(refs.map(\.id), [blocked.id])

        // Dropping those locally clears the refs; the Archive copy still stands.
        try await store.deleteMessages(ids: refs.map(\.id), accountID: acct.id)
        refs = try await store.blockedInboxRefs(accountID: acct.id)
        XCTAssertTrue(refs.isEmpty)

        // Unblock empties the list.
        try await store.setBlocked(false, address: "spammer@x.com", accountID: acct.id)
        list = try await store.blockedSenders(accountID: acct.id)
        XCTAssertTrue(list.isEmpty)
    }

    func testSaveRethreadAndQuery() async throws {
        let store = try MailStore()
        let acct = account()
        try await store.upsert(acct)

        let a = msg(id: "<a@x>", subject: "Lunch", from: "p@x.com", minutes: 0)
        let b = msg(id: "<b@x>", references: ["<a@x>"], subject: "Re: Lunch", from: "q@x.com", to: ["p@x.com"], minutes: 1, seen: false)
        let z = msg(id: "<z@x>", subject: "Invoice", from: "r@x.com", minutes: 5)
        try await store.save([a, b, z], accountID: acct.id, mailboxName: "INBOX")
        try await store.rethread(accountID: acct.id)

        let summaries = try await store.threadSummaries(accountID: acct.id)
        XCTAssertEqual(summaries.count, 2)
        // Invoice (minute 5) is more recent than Lunch (minute 1), so it sorts first.
        XCTAssertEqual(summaries.map(\.subject), ["Invoice", "Lunch"])

        let lunch = try XCTUnwrap(summaries.first { $0.subject == "Lunch" })
        XCTAssertTrue(lunch.isUnread)            // reply b is unseen
        XCTAssertEqual(lunch.messageCount, 2)
        XCTAssertEqual(Set(lunch.participants.map(\.address)), ["p@x.com", "q@x.com"])

        let convo = try await store.thread(id: lunch.id, accountID: acct.id)
        XCTAssertEqual(convo?.messages.map(\.messageID), ["<a@x>", "<b@x>"])
    }

    func testAConversationKeepsTheFolderOrderForMessagesOfEqualDate() async throws {
        let store = try MailStore()
        let acct = account()
        try await store.upsert(acct)
        try await store.upsert(Mailbox(accountID: acct.id, name: "Sent Items", role: .sent))
        let root = msg(id: "<a@x>", subject: "Lunch", from: "p@x.com", minutes: 0)
        func reply(_ id: String, uid: UInt32) -> Message {
            var message = msg(id: id, references: ["<a@x>"], subject: "Re: Lunch", from: "p@x.com", to: ["me@x.com"], minutes: 1)
            message.uid = uid
            return message
        }
        try await store.save([reply("<archived@x>", uid: 1)], accountID: acct.id, mailboxName: "Archive")
        try await store.save([reply("<sent@x>", uid: 1)], accountID: acct.id, mailboxName: "Sent Items")
        try await store.save([root, reply("<inbox@x>", uid: 2)], accountID: acct.id, mailboxName: "INBOX")
        try await store.rethread(accountID: acct.id)

        let convo = try await store.thread(id: "mid:<a@x>", accountID: acct.id)
        XCTAssertEqual(convo?.messages.map(\.messageID), ["<a@x>", "<inbox@x>", "<sent@x>", "<archived@x>"])
    }

    func testReSavingIsIdempotent() async throws {
        let store = try MailStore()
        let acct = account()
        try await store.upsert(acct)

        let a = msg(id: "<a@x>", subject: "Hi", from: "p@x.com", minutes: 0)
        try await store.save([a], accountID: acct.id, mailboxName: "INBOX")
        try await store.save([a], accountID: acct.id, mailboxName: "INBOX") // same message again
        try await store.rethread(accountID: acct.id)

        let summaries = try await store.threadSummaries(accountID: acct.id)
        XCTAssertEqual(summaries.count, 1)
        XCTAssertEqual(summaries.first?.messageCount, 1)
    }

    func testFlagUpdateOnReSyncFlipsUnread() async throws {
        let store = try MailStore()
        let acct = account()
        try await store.upsert(acct)

        let unseen = msg(id: "<a@x>", subject: "Ping", from: "p@x.com", minutes: 0, seen: false)
        try await store.save([unseen], accountID: acct.id, mailboxName: "INBOX")
        try await store.rethread(accountID: acct.id)
        var summaries = try await store.threadSummaries(accountID: acct.id)
        XCTAssertEqual(summaries.first?.isUnread, true)

        // Re-fetch shows it read now: same id, updated flags.
        let seen = msg(id: "<a@x>", subject: "Ping", from: "p@x.com", minutes: 0, seen: true)
        try await store.save([seen], accountID: acct.id, mailboxName: "INBOX")
        try await store.rethread(accountID: acct.id)
        summaries = try await store.threadSummaries(accountID: acct.id)
        XCTAssertEqual(summaries.first?.isUnread, false)
    }

    func testASummaryCountsItsUnreadMessagesAndNotReactions() async throws {
        let store = try MailStore()
        let acct = account()
        try await store.upsert(acct)

        let first = msg(id: "<a@x>", subject: "Ping", from: "p@x.com", to: ["me@x.com"], minutes: 0, seen: false)
        let read = msg(id: "<b@x>", references: ["<a@x>"], subject: "Re: Ping", from: "me@x.com", to: ["p@x.com"], minutes: 1)
        let second = msg(id: "<c@x>", references: ["<a@x>", "<b@x>"], subject: "Re: Ping", from: "p@x.com", to: ["me@x.com"], minutes: 2, seen: false)
        var reaction = msg(id: "<d@x>", references: ["<a@x>"], subject: "Re: Ping", from: "p@x.com", to: ["me@x.com"], minutes: 3, seen: false)
        reaction.inReplyTo = "<a@x>"
        reaction.reaction = "👍"
        try await store.save([first, read, second, reaction], accountID: acct.id, mailboxName: "INBOX")
        try await store.rethread(accountID: acct.id)

        var summaries = try await store.threadSummaries(accountID: acct.id)
        XCTAssertEqual(summaries.count, 1)
        XCTAssertEqual(summaries.first?.unreadCount, 2)

        let id = try XCTUnwrap(summaries.first?.id)
        try await store.setSeen(true, threadIDs: [id], accountID: acct.id)
        try await store.rethread(accountID: acct.id)
        summaries = try await store.threadSummaries(accountID: acct.id)
        XCTAssertEqual(summaries.first?.unreadCount, 0)
        XCTAssertEqual(summaries.first?.isUnread, false)
    }

    func testPersistsAcrossReopen() async throws {
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("zirbe-test-\(UUID().uuidString).sqlite").path
        defer { try? FileManager.default.removeItem(atPath: path) }
        let acct = account()

        do {
            let store = try MailStore(path: path)
            try await store.upsert(acct)
            let a = msg(id: "<a@x>", subject: "Persist", from: "p@x.com", minutes: 0)
            try await store.save([a], accountID: acct.id, mailboxName: "INBOX")
            try await store.rethread(accountID: acct.id)
        }

        let reopened = try MailStore(path: path)
        let summaries = try await reopened.threadSummaries(accountID: acct.id)
        XCTAssertEqual(summaries.count, 1)
        XCTAssertEqual(summaries.first?.subject, "Persist")
    }

    func testThreadIdentityStableWhenMissingRootArrivesLater() async throws {
        let store = try MailStore()
        let acct = account()
        try await store.upsert(acct)

        // Only a reply arrives first; its root <a@x> is referenced but absent.
        let reply = msg(id: "<b@x>", references: ["<a@x>"], subject: "Re: Plan", from: "q@x.com", to: ["p@x.com"], minutes: 1)
        try await store.save([reply], accountID: acct.id, mailboxName: "INBOX")
        try await store.rethread(accountID: acct.id)
        let firstID = try await store.threadSummaries(accountID: acct.id).first?.id
        XCTAssertEqual(firstID, "mid:<a@x>")

        // The root arrives in a later sync; the thread id must not change.
        let root = msg(id: "<a@x>", subject: "Plan", from: "p@x.com", minutes: 0)
        try await store.save([root], accountID: acct.id, mailboxName: "INBOX")
        try await store.rethread(accountID: acct.id)
        let summaries = try await store.threadSummaries(accountID: acct.id)
        XCTAssertEqual(summaries.count, 1)
        XCTAssertEqual(summaries.first?.id, firstID)
        XCTAssertEqual(summaries.first?.messageCount, 2)
    }

    func testPinFollowsThreadAcrossReRoot() async throws {
        let store = try MailStore()
        let acct = account()
        try await store.upsert(acct)

        // A standalone message with no references: its thread id is its own id.
        let a = msg(id: "<a@x>", subject: "Plan", from: "p@x.com", minutes: 1)
        try await store.save([a], accountID: acct.id, mailboxName: "INBOX")
        try await store.rethread(accountID: acct.id)
        var summaries = try await store.threadSummaries(accountID: acct.id)
        let originalID = try XCTUnwrap(summaries.first?.id)
        XCTAssertEqual(originalID, "mid:<a@x>")

        // Pin it.
        try await store.setPinned(true, threadID: originalID, accountID: acct.id)

        // A reply arrives referencing an earlier, previously-unseen ancestor,
        // which re-roots the tree so the thread id changes.
        let b = msg(id: "<b@x>", references: ["<a0@x>", "<a@x>"], subject: "Re: Plan", from: "q@x.com", to: ["p@x.com"], minutes: 2)
        try await store.save([b], accountID: acct.id, mailboxName: "INBOX")
        try await store.rethread(accountID: acct.id)
        summaries = try await store.threadSummaries(accountID: acct.id)
        XCTAssertEqual(summaries.count, 1)
        let newID = try XCTUnwrap(summaries.first?.id)
        XCTAssertNotEqual(newID, originalID)   // the id really did change

        // The pin followed the thread to its new id rather than being orphaned.
        XCTAssertTrue(summaries.first?.isPinned ?? false)
    }

    func testBodyCachingAndPreservation() async throws {
        let store = try MailStore()
        let acct = account()
        try await store.upsert(acct)

        // A header-only message with a server UID and no body yet.
        let header = Message(
            messageID: "<a@x>",
            uid: 42,
            subject: "Body test",
            from: Participant(address: "p@x.com"),
            date: Date(timeIntervalSince1970: 0),
            flags: [.seen]
        )
        try await store.save([header], accountID: acct.id, mailboxName: "INBOX")
        try await store.rethread(accountID: acct.id)

        let summaries = try await store.threadSummaries(accountID: acct.id)
        let threadID = try XCTUnwrap(summaries.first?.id)

        // It reports needing a body, with the UID and mailbox to fetch from.
        let needs = try await store.messagesNeedingBodies(threadID: threadID, accountID: acct.id)
        XCTAssertEqual(needs.map(\.uid), [42])
        XCTAssertEqual(needs.first?.mailbox, "INBOX")

        // Cache the fetched body: it no longer needs one and the conversation
        // shows it, with the HTML-original flag and the attachments recorded
        // alongside the text.
        let attachment = MessageAttachment(filename: "report.pdf", mimeType: "application/pdf", partID: "2")
        try await store.storeBodies([header.id: (text: "Hello there", hasHTML: true, attachments: [attachment])], accountID: acct.id)
        let afterCache = try await store.messagesNeedingBodies(threadID: threadID, accountID: acct.id)
        XCTAssertTrue(afterCache.isEmpty)
        var convo = try await store.thread(id: threadID, accountID: acct.id)
        XCTAssertEqual(convo?.messages.first?.bodyText, "Hello there")
        XCTAssertEqual(convo?.messages.first?.hasHTML, true)
        XCTAssertEqual(convo?.messages.first?.attachments, [attachment])

        // A later header re-sync carries no body; the cached body, its HTML flag,
        // and its attachments must all survive it, not reset to nil/false/empty.
        try await store.save([header], accountID: acct.id, mailboxName: "INBOX")
        try await store.rethread(accountID: acct.id)
        convo = try await store.thread(id: threadID, accountID: acct.id)
        XCTAssertEqual(convo?.messages.first?.bodyText, "Hello there")
        XCTAssertEqual(convo?.messages.first?.hasHTML, true)
        XCTAssertEqual(convo?.messages.first?.attachments, [attachment])
    }

    func testMessageRefResolvesUIDAndMailbox() async throws {
        let store = try MailStore()
        let acct = account()
        try await store.upsert(acct)

        // A server message has a ref; a local-only copy (no UID) resolves to nil.
        let server = uidMsg(id: "<a@x>", uid: 88, subject: "Has original", minutes: 0)
        let local = msg(id: "<b@x>", subject: "Local only", from: "me@x.com", minutes: 1)
        try await store.save([server], accountID: acct.id, mailboxName: "INBOX")
        try await store.save([local], accountID: acct.id, mailboxName: "Sent")

        let ref = try await store.messageRef(id: server.id, accountID: acct.id)
        XCTAssertEqual(ref?.uid, 88)
        XCTAssertEqual(ref?.mailbox, "INBOX")

        let localRef = try await store.messageRef(id: local.id, accountID: acct.id)
        XCTAssertNil(localRef)

        let unknownRef = try await store.messageRef(id: "mid:<nope@x>", accountID: acct.id)
        XCTAssertNil(unknownRef)
    }

    // MARK: - Sync reconciliation

    private func uidMsg(id: String, uid: UInt32, subject: String, minutes: Int) -> Message {
        Message(
            messageID: id,
            uid: uid,
            subject: subject,
            from: Participant(address: "p@x.com"),
            date: Date(timeIntervalSince1970: TimeInterval(minutes * 60)),
            flags: [.seen]
        )
    }

    func testPruneRemovesServerDeletedMessages() async throws {
        let store = try MailStore()
        let acct = account()
        try await store.upsert(acct)
        try await store.upsert(Mailbox(accountID: acct.id, name: "INBOX", role: .inbox))

        let a = uidMsg(id: "<a@x>", uid: 1, subject: "Alpha", minutes: 0)
        let b = uidMsg(id: "<b@x>", uid: 2, subject: "Bravo", minutes: 1)
        let c = uidMsg(id: "<c@x>", uid: 3, subject: "Charlie", minutes: 2)
        try await store.save([a, b, c], accountID: acct.id, mailboxName: "INBOX")

        // The server now reports only UIDs 1 and 3; UID 2 was deleted elsewhere.
        let pruned = try await store.pruneMessages(accountID: acct.id, mailboxName: "INBOX", keepingUIDs: [1, 3])
        XCTAssertEqual(pruned, 1)
        try await store.rethread(accountID: acct.id)

        let subjects = try await store.threadSummaries(accountID: acct.id).map(\.subject)
        XCTAssertEqual(Set(subjects), ["Alpha", "Charlie"])
    }

    func testPruneIsScopedToMailbox() async throws {
        let store = try MailStore()
        let acct = account()
        try await store.upsert(acct)

        // The same UID can exist in two mailboxes; pruning INBOX must not reach Sent.
        let inbox = uidMsg(id: "<i@x>", uid: 1, subject: "Inbox item", minutes: 0)
        let sent = uidMsg(id: "<s@x>", uid: 1, subject: "Sent item", minutes: 1)
        try await store.save([inbox], accountID: acct.id, mailboxName: "INBOX")
        try await store.save([sent], accountID: acct.id, mailboxName: "Sent")

        let pruned = try await store.pruneMessages(accountID: acct.id, mailboxName: "INBOX", keepingUIDs: [])
        XCTAssertEqual(pruned, 1)
        try await store.rethread(accountID: acct.id)

        let subjects = try await store.threadSummaries(accountID: acct.id).map(\.subject)
        XCTAssertEqual(subjects, ["Sent item"])
    }

    func testPrunePreservesMessagesWithoutUID() async throws {
        let store = try MailStore()
        let acct = account()
        try await store.upsert(acct)

        // A locally-composed copy has no server UID and is not the server's to delete.
        let local = msg(id: "<local@x>", subject: "Draft reply", from: "me@x.com", minutes: 0)
        try await store.save([local], accountID: acct.id, mailboxName: "INBOX")

        let pruned = try await store.pruneMessages(accountID: acct.id, mailboxName: "INBOX", keepingUIDs: [])
        XCTAssertEqual(pruned, 0)
        try await store.rethread(accountID: acct.id)
        let remaining = try await store.threadSummaries(accountID: acct.id).count
        XCTAssertEqual(remaining, 1)
    }

    func testClearMessagesIsScopedToMailbox() async throws {
        let store = try MailStore()
        let acct = account()
        try await store.upsert(acct)

        let inbox = uidMsg(id: "<i@x>", uid: 1, subject: "Inbox item", minutes: 0)
        let sent = uidMsg(id: "<s@x>", uid: 9, subject: "Sent item", minutes: 1)
        try await store.save([inbox], accountID: acct.id, mailboxName: "INBOX")
        try await store.save([sent], accountID: acct.id, mailboxName: "Sent")

        try await store.clearMessages(accountID: acct.id, mailboxName: "INBOX")
        try await store.rethread(accountID: acct.id)

        let subjects = try await store.threadSummaries(accountID: acct.id).map(\.subject)
        XCTAssertEqual(subjects, ["Sent item"])
    }

    func testSetSeenFlipsThreadUnread() async throws {
        let store = try MailStore()
        let acct = account()
        try await store.upsert(acct)

        let unseen = msg(id: "<a@x>", subject: "Ping", from: "p@x.com", minutes: 0, seen: false)
        try await store.save([unseen], accountID: acct.id, mailboxName: "INBOX")
        try await store.rethread(accountID: acct.id)
        let initial = try await store.threadSummaries(accountID: acct.id)
        let threadID = try XCTUnwrap(initial.first?.id)

        try await store.setSeen(true, threadIDs: [threadID], accountID: acct.id)
        try await store.rethread(accountID: acct.id)
        var summaries = try await store.threadSummaries(accountID: acct.id)
        XCTAssertEqual(summaries.first?.isUnread, false)

        try await store.setSeen(false, threadIDs: [threadID], accountID: acct.id)
        try await store.rethread(accountID: acct.id)
        summaries = try await store.threadSummaries(accountID: acct.id)
        XCTAssertEqual(summaries.first?.isUnread, true)
    }

    func testSetFlaggedFlipsThreadFlagged() async throws {
        let store = try MailStore()
        let acct = account()
        try await store.upsert(acct)

        let m = msg(id: "<a@x>", subject: "Ping", from: "p@x.com", minutes: 0)
        try await store.save([m], accountID: acct.id, mailboxName: "INBOX")
        try await store.rethread(accountID: acct.id)
        let initial = try await store.threadSummaries(accountID: acct.id)
        let threadID = try XCTUnwrap(initial.first?.id)
        XCTAssertEqual(initial.first?.isFlagged, false)

        try await store.setFlagged(true, threadIDs: [threadID], accountID: acct.id)
        try await store.rethread(accountID: acct.id)
        var summaries = try await store.threadSummaries(accountID: acct.id)
        XCTAssertEqual(summaries.first?.isFlagged, true)

        try await store.setFlagged(false, threadIDs: [threadID], accountID: acct.id)
        try await store.rethread(accountID: acct.id)
        summaries = try await store.threadSummaries(accountID: acct.id)
        XCTAssertEqual(summaries.first?.isFlagged, false)
    }

    func testFlaggedAndUnreadAreIndependent() async throws {
        let store = try MailStore()
        let acct = account()
        try await store.upsert(acct)

        // A read, unflagged message: flagging it must not make it unread, and
        // marking it unread must not flag it.
        let m = msg(id: "<a@x>", subject: "Ping", from: "p@x.com", minutes: 0, seen: true)
        try await store.save([m], accountID: acct.id, mailboxName: "INBOX")
        try await store.rethread(accountID: acct.id)
        let initial = try await store.threadSummaries(accountID: acct.id)
        let threadID = try XCTUnwrap(initial.first?.id)

        try await store.setFlagged(true, threadIDs: [threadID], accountID: acct.id)
        try await store.rethread(accountID: acct.id)
        let flagged = try await store.threadSummaries(accountID: acct.id)
        XCTAssertEqual(flagged.first?.isFlagged, true)
        XCTAssertEqual(flagged.first?.isUnread, false)

        try await store.setSeen(false, threadIDs: [threadID], accountID: acct.id)
        try await store.rethread(accountID: acct.id)
        let unread = try await store.threadSummaries(accountID: acct.id)
        XCTAssertEqual(unread.first?.isUnread, true)
        XCTAssertEqual(unread.first?.isFlagged, true)
    }

    func testSetFlaggedMarksEveryMessageInThread() async throws {
        let store = try MailStore()
        let acct = account()
        try await store.upsert(acct)

        let a = msg(id: "<a@x>", subject: "Lunch", from: "p@x.com", minutes: 0)
        let b = msg(id: "<b@x>", references: ["<a@x>"], subject: "Re: Lunch", from: "q@x.com", to: ["p@x.com"], minutes: 1)
        try await store.save([a, b], accountID: acct.id, mailboxName: "INBOX")
        try await store.rethread(accountID: acct.id)
        let summaries = try await store.threadSummaries(accountID: acct.id)
        let threadID = try XCTUnwrap(summaries.first?.id)

        try await store.setFlagged(true, threadIDs: [threadID], accountID: acct.id)
        let loaded = try await store.thread(id: threadID, accountID: acct.id)
        let thread = try XCTUnwrap(loaded)
        XCTAssertEqual(thread.messages.count, 2)
        XCTAssertTrue(thread.messages.allSatisfy(\.isFlagged))
        XCTAssertTrue(thread.isFlagged)
    }

    func testDeleteThreadRemovesOnlyThatThread() async throws {
        let store = try MailStore()
        let acct = account()
        try await store.upsert(acct)

        let keep = msg(id: "<a@x>", subject: "Keep", from: "p@x.com", minutes: 0)
        let drop = msg(id: "<b@x>", subject: "Drop", from: "q@x.com", minutes: 1)
        try await store.save([keep, drop], accountID: acct.id, mailboxName: "INBOX")
        try await store.rethread(accountID: acct.id)
        let beforeDelete = try await store.threadSummaries(accountID: acct.id)
        let dropID = try XCTUnwrap(beforeDelete.first { $0.subject == "Drop" }?.id)

        try await store.deleteThreads(threadIDs: [dropID], accountID: acct.id)
        try await store.rethread(accountID: acct.id)

        let subjects = try await store.threadSummaries(accountID: acct.id).map(\.subject)
        XCTAssertEqual(subjects, ["Keep"])
    }

    func testMessageRefsReturnsOnlyUIDBackedMessages() async throws {
        let store = try MailStore()
        let acct = account()
        try await store.upsert(acct)

        // One server message (UID 7 in INBOX) and one local-only copy (no UID),
        // threaded together.
        let server = uidMsg(id: "<a@x>", uid: 7, subject: "Plan", minutes: 0)
        let local = Message(
            messageID: "<b@x>",
            references: ["<a@x>"],
            subject: "Re: Plan",
            from: Participant(address: "me@x.com"),
            date: Date(timeIntervalSince1970: 60),
            flags: [.seen]
        )
        try await store.save([server], accountID: acct.id, mailboxName: "INBOX")
        try await store.save([local], accountID: acct.id, mailboxName: "Sent")
        try await store.rethread(accountID: acct.id)
        let threaded = try await store.threadSummaries(accountID: acct.id)
        let threadID = try XCTUnwrap(threaded.first?.id)

        let refs = try await store.messageRefs(threadIDs: [threadID], accountID: acct.id)
        XCTAssertEqual(refs.count, 1)
        XCTAssertEqual(refs.first?.uid, 7)
        XCTAssertEqual(refs.first?.mailbox, "INBOX")
    }

    func testUIDValidityRoundTrips() async throws {
        let store = try MailStore()
        let acct = account()
        try await store.upsert(acct)

        // No mailbox row yet, then a row whose validity column is still unset.
        let none = try await store.uidValidity(accountID: acct.id, mailboxName: "INBOX")
        XCTAssertNil(none)
        try await store.upsert(Mailbox(accountID: acct.id, name: "INBOX", role: .inbox))
        let unset = try await store.uidValidity(accountID: acct.id, mailboxName: "INBOX")
        XCTAssertNil(unset)

        try await store.setUIDValidity(123456, accountID: acct.id, mailboxName: "INBOX")
        let stored = try await store.uidValidity(accountID: acct.id, mailboxName: "INBOX")
        XCTAssertEqual(stored, 123456)

        // Re-upserting the mailbox row must not clobber the recorded validity.
        try await store.upsert(Mailbox(accountID: acct.id, name: "INBOX", role: .inbox))
        let afterUpsert = try await store.uidValidity(accountID: acct.id, mailboxName: "INBOX")
        XCTAssertEqual(afterUpsert, 123456)
    }

    func testCcPersistsAndJoinsParticipants() async throws {
        let store = try MailStore()
        let acct = account()
        try await store.upsert(acct)

        // A message addressed To one person and Cc'ing two others.
        let m = Message(
            messageID: "<a@x>",
            subject: "Kickoff",
            from: Participant(address: "p@x.com"),
            to: [Participant(address: "q@x.com")],
            cc: [Participant(address: "r@x.com"), Participant(address: "s@x.com")],
            date: Date(timeIntervalSince1970: 0),
            flags: [.seen]
        )
        try await store.save([m], accountID: acct.id, mailboxName: "INBOX")
        try await store.rethread(accountID: acct.id)

        // Cc survives the store round-trip, kept distinct from To.
        let summaries = try await store.threadSummaries(accountID: acct.id)
        let threadID = try XCTUnwrap(summaries.first?.id)
        let convo = try await store.thread(id: threadID, accountID: acct.id)
        let stored = try XCTUnwrap(convo?.messages.first)
        XCTAssertEqual(stored.to.map(\.address), ["q@x.com"])
        XCTAssertEqual(stored.cc.map(\.address), ["r@x.com", "s@x.com"])

        // Cc recipients count as conversation participants alongside From/To.
        let participants = try XCTUnwrap(convo?.participants)
        XCTAssertEqual(Set(participants.map(\.address)), ["p@x.com", "q@x.com", "r@x.com", "s@x.com"])
    }

    // MARK: - Search

    /// Seed three distinct conversations and return the store. Each carries a
    /// different searchable field so a query can target one in isolation: a
    /// subject, a named sender, a cached body, and a Cc'd recipient.
    private func searchStore() async throws -> (MailStore, Account) {
        let store = try MailStore()
        let acct = account()
        try await store.upsert(acct)

        let budget = Message(
            messageID: "<budget@x>", subject: "Q3 Budget",
            from: Participant(address: "fin@x.com", claimedName: "Dana Finance"),
            to: [Participant(address: "me@x.com")],
            date: Date(timeIntervalSince1970: 300), flags: [.seen],
            bodyText: "The forecast spreadsheet is attached for review."
        )
        let lunch = Message(
            messageID: "<lunch@x>", subject: "Lunch Thursday",
            from: Participant(address: "pat@x.com", claimedName: "Pat"),
            to: [Participant(address: "me@x.com")],
            cc: [Participant(address: "sam@x.com", claimedName: "Sam Rivera")],
            date: Date(timeIntervalSince1970: 200), flags: [.seen],
            bodyText: "Want to grab tacos?"
        )
        let invoice = Message(
            messageID: "<invoice@x>", subject: "Invoice 50% off",
            from: Participant(address: "sales@x.com", claimedName: "Acme"),
            to: [Participant(address: "me@x.com")],
            date: Date(timeIntervalSince1970: 100), flags: [.seen],
            bodyText: "Pay within 30 days."
        )
        try await store.save([budget, lunch, invoice], accountID: acct.id, mailboxName: "INBOX")
        try await store.rethread(accountID: acct.id)
        return (store, acct)
    }

    func testSearchMatchesSubject() async throws {
        let (store, acct) = try await searchStore()
        let hits = try await store.searchThreads(accountID: acct.id, query: "budget")
        XCTAssertEqual(hits.map(\.subject), ["Q3 Budget"])
    }

    func testSearchResultsCarryTheConversationsAlertAndPin() async throws {
        let (store, acct) = try await searchStore()
        let found = try await store.searchThreads(accountID: acct.id, query: "budget")
        let id = try XCTUnwrap(found.first?.id)
        try await store.setAlert(.mute, threadID: id, accountID: acct.id)
        try await store.setPinned(true, threadID: id, accountID: acct.id)

        let refound = try await store.searchThreads(accountID: acct.id, query: "budget")
        let hit = try XCTUnwrap(refound.first)
        XCTAssertEqual(hit.alert, .mute)
        XCTAssertTrue(hit.isPinned)
    }

    func testSearchMatchesSenderNameAndAddress() async throws {
        let (store, acct) = try await searchStore()
        let byName = try await store.searchThreads(accountID: acct.id, query: "dana")
        XCTAssertEqual(byName.map(\.subject), ["Q3 Budget"])
        let byAddress = try await store.searchThreads(accountID: acct.id, query: "pat@x.com")
        XCTAssertEqual(byAddress.map(\.subject), ["Lunch Thursday"])
    }

    func testSearchMatchesCachedBody() async throws {
        let (store, acct) = try await searchStore()
        let hits = try await store.searchThreads(accountID: acct.id, query: "tacos")
        XCTAssertEqual(hits.map(\.subject), ["Lunch Thursday"])
    }

    func testSearchMatchesRecipient() async throws {
        let (store, acct) = try await searchStore()
        let hits = try await store.searchThreads(accountID: acct.id, query: "sam rivera")
        XCTAssertEqual(hits.map(\.subject), ["Lunch Thursday"])
    }

    func testSearchIsCaseInsensitive() async throws {
        let (store, acct) = try await searchStore()
        let hits = try await store.searchThreads(accountID: acct.id, query: "FORECAST")
        XCTAssertEqual(hits.map(\.subject), ["Q3 Budget"])
    }

    func testSearchOrdersByActivityAndIsThreadLevel() async throws {
        let (store, acct) = try await searchStore()
        // All three bodies/subjects contain a period-free word? Use a token in
        // every message: each subject is distinct, but "me@x.com" is on every
        // message's To, so the query returns all three threads, newest first.
        let hits = try await store.searchThreads(accountID: acct.id, query: "me@x.com")
        XCTAssertEqual(hits.map(\.subject), ["Q3 Budget", "Lunch Thursday", "Invoice 50% off"])
    }

    func testSearchTreatsWildcardCharactersLiterally() async throws {
        let (store, acct) = try await searchStore()
        // The literal "50%" must match only the invoice, not act as a LIKE
        // wildcard that matches everything.
        let hits = try await store.searchThreads(accountID: acct.id, query: "50%")
        XCTAssertEqual(hits.map(\.subject), ["Invoice 50% off"])
    }

    func testSearchEmptyQueryReturnsNothing() async throws {
        let (store, acct) = try await searchStore()
        let blank = try await store.searchThreads(accountID: acct.id, query: "   ")
        XCTAssertTrue(blank.isEmpty)
    }

    func testSearchIsScopedToTheAccount() async throws {
        let (store, acct) = try await searchStore()
        // A second account with its own matching mail must not leak into the first
        // account's results.
        let other = Account(emailAddress: "other@y.com", imapHost: "imap.y.com", smtpHost: "smtp.y.com")
        try await store.upsert(other)
        let theirs = Message(
            messageID: "<o@y>", subject: "Budget secrets",
            from: Participant(address: "z@y.com"),
            date: Date(timeIntervalSince1970: 999), flags: [.seen]
        )
        try await store.save([theirs], accountID: other.id, mailboxName: "INBOX")
        try await store.rethread(accountID: other.id)

        let hits = try await store.searchThreads(accountID: acct.id, query: "budget")
        XCTAssertEqual(hits.map(\.subject), ["Q3 Budget"])
    }

    // MARK: Folders

    func testMailboxesReadBackCarriesRoles() async throws {
        let store = try MailStore()
        let acct = account()
        try await store.upsert(acct)
        try await store.upsert(Mailbox(accountID: acct.id, name: "INBOX", role: .inbox))
        try await store.upsert(Mailbox(accountID: acct.id, name: "Archive", role: .archive))
        try await store.upsert(Mailbox(accountID: acct.id, name: "Projects", role: nil))

        let mailboxes = try await store.mailboxes(accountID: acct.id)
        // Returned alphabetically by name; roles survive the round trip, nil and all.
        XCTAssertEqual(mailboxes.map(\.name), ["Archive", "INBOX", "Projects"])
        XCTAssertEqual(mailboxes.first { $0.name == "INBOX" }?.role, .inbox)
        XCTAssertEqual(mailboxes.first { $0.name == "Archive" }?.role, .archive)
        XCTAssertNil(mailboxes.first { $0.name == "Projects" }?.role)
    }

    func testUpsertKeepsAKnownDelimiterAndRole() async throws {
        let store = try MailStore()
        let acct = account()
        try await store.upsert(acct)
        try await store.upsert(Mailbox(accountID: acct.id, name: "[Gmail]/Drafts", role: .drafts, hierarchyDelimiter: "/"))

        try await store.upsert(Mailbox(accountID: acct.id, name: "[Gmail]/Drafts", role: nil))

        let drafts = try await store.mailboxes(accountID: acct.id).first
        XCTAssertEqual(drafts?.hierarchyDelimiter, "/")
        XCTAssertEqual(drafts?.role, .drafts)
        XCTAssertEqual(drafts?.displayName, "Drafts")
    }

    func testScopedSummariesReturnOnlyThreadsInThatFolder() async throws {
        let store = try MailStore()
        let acct = account()
        try await store.upsert(acct)

        let inboxMsg = msg(id: "<i@x>", subject: "Inbox thread", from: "p@x.com", minutes: 0)
        let archived = msg(id: "<a@x>", subject: "Archived thread", from: "q@x.com", minutes: 1)
        try await store.save([inboxMsg], accountID: acct.id, mailboxName: "INBOX")
        try await store.save([archived], accountID: acct.id, mailboxName: "Archive")
        try await store.rethread(accountID: acct.id)

        let archiveOnly = try await store.threadSummaries(accountID: acct.id, mailboxName: "Archive")
        XCTAssertEqual(archiveOnly.map(\.subject), ["Archived thread"])

        // The unscoped home view still shows everything, both folders.
        let all = try await store.threadSummaries(accountID: acct.id).map(\.subject)
        XCTAssertEqual(Set(all), ["Inbox thread", "Archived thread"])
    }

    func testScopedSummariesIncludeAThreadSpanningFolders() async throws {
        let store = try MailStore()
        let acct = account()
        try await store.upsert(acct)

        // One conversation: the original in INBOX, the reply you sent now in Sent.
        let original = msg(id: "<a@x>", subject: "Lunch", from: "p@x.com", minutes: 0)
        let reply = msg(id: "<b@x>", references: ["<a@x>"], subject: "Re: Lunch", from: "me@x.com", minutes: 1)
        try await store.save([original], accountID: acct.id, mailboxName: "INBOX")
        try await store.save([reply], accountID: acct.id, mailboxName: "Sent")
        try await store.rethread(accountID: acct.id)

        // Threading stays on, so the conversation surfaces in each folder it touches.
        let inSent = try await store.threadSummaries(accountID: acct.id, mailboxName: "Sent")
        XCTAssertEqual(inSent.map(\.subject), ["Lunch"])
        XCTAssertEqual(inSent.first?.messageCount, 2)
        let inInbox = try await store.threadSummaries(accountID: acct.id, mailboxName: "INBOX")
        XCTAssertEqual(inInbox.first?.id, inSent.first?.id)
    }

    func testUnreadCountsPerFolder() async throws {
        let store = try MailStore()
        let acct = account()
        try await store.upsert(acct)

        let i1 = msg(id: "<i1@x>", subject: "A", from: "p@x.com", minutes: 0, seen: false)
        let i2 = msg(id: "<i2@x>", subject: "B", from: "p@x.com", minutes: 1, seen: false)
        let i3 = msg(id: "<i3@x>", subject: "C", from: "p@x.com", minutes: 2, seen: true)
        let a1 = msg(id: "<a1@x>", subject: "D", from: "q@x.com", minutes: 3, seen: false)
        try await store.save([i1, i2, i3], accountID: acct.id, mailboxName: "INBOX")
        try await store.save([a1], accountID: acct.id, mailboxName: "Archive")

        let counts = try await store.unreadCounts(accountID: acct.id)
        XCTAssertEqual(counts["INBOX"], 2)   // two unseen, one read
        XCTAssertEqual(counts["Archive"], 1)
        // A folder with no unread mail has no entry, not a zero.
        XCTAssertNil(counts["Sent"])
    }

    func testAMailingListsMessagesStoreAndThreadAsOneConversation() async throws {
        let store = try MailStore()
        let acct = account()
        try await store.upsert(acct)
        let list = MailingList(id: "news.example.com", name: "Weekly News", post: nil)
        var first = msg(id: "<n1@x>", subject: "Issue 1", from: "news@example.com", minutes: 1)
        var second = msg(id: "<n2@x>", subject: "Issue 2", from: "news@example.com", minutes: 2)
        first.mailingList = list
        second.mailingList = list
        try await store.save([first, second], accountID: acct.id, mailboxName: "INBOX")
        try await store.rethread(accountID: acct.id)

        let summaries = try await store.threadSummaries(accountID: acct.id)
        XCTAssertEqual(summaries.map(\.subject), ["Weekly News"])
        let thread = try await store.thread(id: try XCTUnwrap(summaries.first?.id), accountID: acct.id)
        XCTAssertEqual(thread?.messages.count, 2)
        XCTAssertEqual(thread?.mailingList, list)
    }
}


extension MailStoreTests {
    private static let oldShapeInvite = #"{"uid":"xec4d31499df0a0b0","sequence":1,"method":{"request":{}},"summary":"Test from Zirbe Test (outlook.com personal)","start":1796144400000,"end":1796146200000,"isAllDay":false,"timeZoneID":"America/Chicago","organizer":{"name":"Outlook Organizer","address":"organizer-outlook@example.com","status":{"needsAction":{}}},"attendees":[{"address":"me@example.org","status":{"other":{"_0":"ACCEPTED"}}}],"isCancelled":false}"#

    func testAnInviteStoredInTheOldShapeIsRebuiltByTheNextSync() async throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("zirbe-invite-shape-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let dbPath = directory.appendingPathComponent("mail.sqlite").path
        let account = Account(emailAddress: "me@example.org", imapHost: "imap.example.org", smtpHost: "smtp.example.org")
        let server = FakeMailServer()
        let (envelope, body) = try FixtureMessage.load("outlook-invitation")
        await server.add(envelope, body: body)

        do {
            let store = try MailStore(path: dbPath)
            try await store.upsert(account)
            _ = try await SyncService(account: account, store: store, engine: server, sender: FakeMailSender()).syncInbox(login: .password("pw"))
        }
        do {
            let database = try DatabaseQueue(path: dbPath)
            try await database.write { db in
                try db.execute(sql: "UPDATE message SET invite = ?", arguments: [Self.oldShapeInvite])
                try db.execute(sql: "DELETE FROM grdb_migrations WHERE identifier = 'v32-invite-moments'")
            }
        }

        let bodyFetches = await server.calls(.fetchTextBodies).count
        let upgraded = try MailStore(path: dbPath)
        _ = try await upgraded.threadSummaries(accountID: account.id)
        let upgradedSync = SyncService(account: account, store: upgraded, engine: server, sender: FakeMailSender())
        let summaries = try await upgradedSync.syncInbox(login: .password("pw"))
        try await upgradedSync.syncInbox(login: .password("pw"))
        let thread = try await upgraded.thread(id: XCTUnwrap(summaries.first?.id), accountID: account.id)
        let invite = thread?.messages.first?.invite
        XCTAssertEqual(invite?.start, .at(Date(timeIntervalSince1970: 1_796_144_400)))
        XCTAssertEqual(invite?.ics.isEmpty, false)
        let refetches = await server.calls(.fetchTextBodies).count - bodyFetches
        XCTAssertEqual(refetches, 0, "the envelope rebuilt it, so it leaves the rebuild list unfetched")
        let pending = try await upgraded.invitesToRebuild(accountID: account.id)
        XCTAssertTrue(pending.isEmpty)
    }

    func testAHeldInvitationOutsideTheWindowIsRebuiltOnceByTheNextSync() async throws {
        try await assertRebuiltOutsideTheWindow(clearingKinds: false)
    }

    func testAnInvitationStoredWithoutKindsIsRebuiltOutsideTheWindow() async throws {
        try await assertRebuiltOutsideTheWindow(clearingKinds: true)
    }

    func testARecordedCalendarThatDoesNotParseIsFetchedOnce() async throws {
        let calendar = "BEGIN:VCALENDAR\r\nBEGIN:VTODO\r\nUID:task-1\r\nEND:VTODO\r\nEND:VCALENDAR\r\n"
        let envelope = MailEnvelope(
            subject: "Task", from: "Pat <pat@example.com>", to: ["me@example.org"], date: Date(timeIntervalSince1970: 0), messageID: "<task@example.com>",
            parts: [EnvelopePart(mimeType: "text/calendar", calendar: calendar)]
        )
        try await assertRecordedRowIsFetchedOnce(
            envelope: envelope,
            body: MessageBody(text: "", hasHTML: false, calendar: calendar),
            recording: Self.oldShapeInvite,
            clearingKinds: false
        ) { invite in XCTAssertNil(invite) }
    }

    private func assertRebuiltOutsideTheWindow(clearingKinds: Bool, line: UInt = #line) async throws {
        let (envelope, body) = try FixtureMessage.load("outlook-invitation")
        try await assertRecordedRowIsFetchedOnce(envelope: envelope, body: body, recording: nil, clearingKinds: clearingKinds) { invite in
            XCTAssertEqual(invite?.uid, "xec4d31499df0a0b0", line: line)
        }
    }

    private func assertRecordedRowIsFetchedOnce(
        envelope: MailEnvelope,
        body: MessageBody,
        recording invite: String?,
        clearingKinds: Bool,
        line: UInt = #line,
        check: (Invite?) -> Void
    ) async throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("zirbe-invite-window-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let dbPath = directory.appendingPathComponent("mail.sqlite").path
        let account = Account(emailAddress: "me@example.org", imapHost: "imap.example.org", smtpHost: "smtp.example.org")
        let server = FakeMailServer()
        let uid = await server.add(envelope, body: body)
        await server.add(
            MailEnvelope(subject: "Later", from: "Pat <pat@example.com>", to: ["me@example.org"], date: envelope.date?.addingTimeInterval(3_600), messageID: "<later@example.com>"),
            body: MessageBody(text: "Later", hasHTML: false)
        )
        func fetchesOfTheRecordedRow() async -> Int {
            await server.calls(.fetchTextBodies).filter {
                if case .fetchTextBodies(_, let uids) = $0 { return uids.contains(uid) }
                return false
            }.count
        }
        let id = try "mid:\(XCTUnwrap(envelope.messageID))"

        do {
            let store = try MailStore(path: dbPath)
            try await store.upsert(account)
            _ = try await SyncService(account: account, store: store, engine: server, sender: FakeMailSender()).syncInbox(login: .password("pw"))
        }
        let database = try DatabaseQueue(path: dbPath)
        try await database.write { db in
            if let invite { try db.execute(sql: "UPDATE message SET invite = ? WHERE id = ?", arguments: [invite, id]) }
            if clearingKinds { try db.execute(sql: "UPDATE message SET kinds = NULL") }
            try db.execute(sql: "DELETE FROM grdb_migrations WHERE identifier = 'v32-invite-moments'")
        }
        let before = await fetchesOfTheRecordedRow()

        let store = try MailStore(path: dbPath)
        let sync = SyncService(account: account, store: store, engine: server, sender: FakeMailSender())
        _ = try await sync.syncInbox(login: .password("pw"), limit: 1)
        _ = try await sync.syncInbox(login: .password("pw"), limit: 1)
        _ = try await sync.syncInbox(login: .password("pw"), limit: 1)

        let threadID = try await store.threadID(ofMessage: id, accountID: account.id)
        let thread = try await store.thread(id: XCTUnwrap(threadID), accountID: account.id)
        check(thread?.messages.first { $0.id == id }?.invite)
        let after = await fetchesOfTheRecordedRow()
        XCTAssertEqual(after - before, 1, "one fetch after the migration, whatever it read", line: line)
    }

    private struct ArchivedInvitation {
        let account: Account
        let server: FakeMailServer
        let store: MailStore
        let sync: SyncService
        let id: String
        let uid: UInt32
        let fetchesBefore: Int

        func fetches() async -> Int {
            await Self.fetchCount(of: uid, on: server) - fetchesBefore
        }

        static func fetchCount(of uid: UInt32, on server: FakeMailServer) async -> Int {
            await server.calls(.fetchTextBodies).filter {
                if case .fetchTextBodies("Archive", let uids) = $0 { return uids.contains(uid) }
                return false
            }.count
        }

        func invite() async throws -> Invite? {
            let threadID = try await store.threadID(ofMessage: id, accountID: account.id)
            let thread = try await store.thread(id: XCTUnwrap(threadID), accountID: account.id)
            return thread?.messages.first { $0.id == id }?.invite
        }
    }

    private func archivedInvitationRecordedForRebuild() async throws -> ArchivedInvitation {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("zirbe-invite-folder-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let dbPath = directory.appendingPathComponent("mail.sqlite").path
        let account = Account(emailAddress: "me@example.org", imapHost: "imap.example.org", smtpHost: "smtp.example.org")
        let server = FakeMailServer()
        let (envelope, body) = try FixtureMessage.load("outlook-invitation")
        let uid = await server.add(envelope, to: "Archive", body: body)

        do {
            let store = try MailStore(path: dbPath)
            try await store.upsert(account)
            _ = try await SyncService(account: account, store: store, engine: server, sender: FakeMailSender())
                .syncFolder(mailbox: "Archive", role: .archive, login: .password("pw"))
        }
        let database = try DatabaseQueue(path: dbPath)
        try await database.write { db in
            try db.execute(sql: "DELETE FROM grdb_migrations WHERE identifier = 'v32-invite-moments'")
        }
        let store = try MailStore(path: dbPath)
        return ArchivedInvitation(
            account: account, server: server, store: store,
            sync: SyncService(account: account, store: store, engine: server, sender: FakeMailSender()),
            id: try "mid:\(XCTUnwrap(envelope.messageID))", uid: uid,
            fetchesBefore: await ArchivedInvitation.fetchCount(of: uid, on: server)
        )
    }

    func testARecordedInvitationInAFolderNotSyncedIsRebuiltOnceByAnInboxSync() async throws {
        let archived = try await archivedInvitationRecordedForRebuild()

        try await archived.sync.syncInbox(login: .password("pw"))
        try await archived.sync.syncInbox(login: .password("pw"))

        let invite = try await archived.invite()
        XCTAssertEqual(invite?.uid, "xec4d31499df0a0b0")
        let fetches = await archived.fetches()
        XCTAssertEqual(fetches, 1)
    }

    func testAFailedRebuildFetchIsTriedAgainByTheNextSync() async throws {
        let archived = try await archivedInvitationRecordedForRebuild()

        await archived.server.failNext(.fetchTextBodies)
        try await archived.sync.syncInbox(login: .password("pw"))
        let missing = try await archived.invite()
        XCTAssertNil(missing)
        try await archived.sync.syncInbox(login: .password("pw"))

        let invite = try await archived.invite()
        XCTAssertEqual(invite?.uid, "xec4d31499df0a0b0")
    }

    func testARebuildInAFolderNoLongerListedIsDropped() async throws {
        let archived = try await archivedInvitationRecordedForRebuild()
        await archived.server.removeFolder("Archive")

        try await archived.sync.discoverFolders(login: .password("pw"))
        try await archived.sync.syncInbox(login: .password("pw"))
        try await archived.sync.syncInbox(login: .password("pw"))

        let fetches = await archived.fetches()
        XCTAssertEqual(fetches, 0)
        let pending = try await archived.store.invitesToRebuild(accountID: archived.account.id)
        XCTAssertTrue(pending.isEmpty)
    }

    func testARebuildInAFolderTheServerNoLongerHasIsTriedOnce() async throws {
        let archived = try await archivedInvitationRecordedForRebuild()
        await archived.server.removeFolder("Archive")

        try await archived.sync.syncInbox(login: .password("pw"))
        try await archived.sync.syncInbox(login: .password("pw"))

        let fetches = await archived.fetches()
        XCTAssertEqual(fetches, 1)
        let pending = try await archived.store.invitesToRebuild(accountID: archived.account.id)
        XCTAssertTrue(pending.isEmpty)
    }

    func testARebuildOfAMessageTheServerNoLongerHasIsTriedOnce() async throws {
        let archived = try await archivedInvitationRecordedForRebuild()
        await archived.server.removeMessage(uid: archived.uid, from: "Archive")

        try await archived.sync.syncInbox(login: .password("pw"))
        try await archived.sync.syncInbox(login: .password("pw"))

        let fetches = await archived.fetches()
        XCTAssertEqual(fetches, 1)
        let pending = try await archived.store.invitesToRebuild(accountID: archived.account.id)
        XCTAssertTrue(pending.isEmpty)
    }

    func testAnInviteThatNoLongerDecodesReadsAsNone() async throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("zirbe-invite-unreadable-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let dbPath = directory.appendingPathComponent("mail.sqlite").path
        let account = account()
        let (envelope, _) = try FixtureMessage.load("outlook-invitation")
        do {
            let store = try MailStore(path: dbPath)
            try await store.upsert(account)
            try await store.save([Message(envelope, in: "INBOX"), msg(id: "<other@x>", subject: "Other", from: "pat@x.com", minutes: 1)], accountID: account.id, mailboxName: "INBOX")
        }
        let id = try "mid:\(XCTUnwrap(envelope.messageID))"
        let database = try DatabaseQueue(path: dbPath)
        try await database.write { db in
            try db.execute(sql: #"UPDATE message SET invite = '{"shape":"from a later version"}' WHERE id = ?"#, arguments: [id])
        }

        let store = try MailStore(path: dbPath)
        try await store.rethread(accountID: account.id)
        let summaries = try await store.threadSummaries(accountID: account.id)
        XCTAssertEqual(summaries.count, 2)
        let threadID = try await store.threadID(ofMessage: id, accountID: account.id)
        let thread = try await store.thread(id: XCTUnwrap(threadID), accountID: account.id)
        XCTAssertNotNil(thread?.messages.first { $0.id == id })
        XCTAssertNil(thread?.messages.first { $0.id == id }?.invite)
    }

    func testAHeaderReSaveWritesANewInviteAndKeepsAHeldOne() async throws {
        let store = try MailStore()
        let account = account()
        try await store.upsert(account)
        let (envelope, body) = try FixtureMessage.load("outlook-invitation")
        let invite = try XCTUnwrap(InviteParser.parse(iCalendar: XCTUnwrap(body.calendar)))
        var header = Message(envelope, in: "INBOX")
        header.invite = nil
        var withInvite = header
        withInvite.invite = invite

        try await store.save([header], accountID: account.id, mailboxName: "INBOX")
        try await store.save([withInvite], accountID: account.id, mailboxName: "INBOX")
        try await store.save([header], accountID: account.id, mailboxName: "INBOX")
        try await store.rethread(accountID: account.id)

        let threadID = try await store.threadID(ofMessage: header.id, accountID: account.id)
        let thread = try await store.thread(id: XCTUnwrap(threadID), accountID: account.id)
        XCTAssertEqual(thread?.messages.first?.invite, invite)
    }

    func testAHeaderReSaveLeavesAHeldInviteAsStored() async throws {
        let store = try MailStore()
        let account = account()
        try await store.upsert(account)
        let (envelope, body) = try FixtureMessage.load("outlook-invitation")
        let invite = try XCTUnwrap(InviteParser.parse(iCalendar: XCTUnwrap(body.calendar)))
        var held = Message(envelope, in: "INBOX")
        held.invite = invite
        var reparsed = held
        reparsed.invite?.summary = "Parsed again"

        try await store.save([held], accountID: account.id, mailboxName: "INBOX")
        try await store.save([reparsed], accountID: account.id, mailboxName: "INBOX")
        try await store.rethread(accountID: account.id)

        let threadID = try await store.threadID(ofMessage: held.id, accountID: account.id)
        let thread = try await store.thread(id: XCTUnwrap(threadID), accountID: account.id)
        XCTAssertEqual(thread?.messages.first?.invite, invite)
    }

    func testThePeopleAStoreWasGivenSurviveReopeningIt() async throws {
        let dbPath = NSTemporaryDirectory() + "people-\(UUID().uuidString).sqlite"
        defer { try? FileManager.default.removeItem(atPath: dbPath) }
        let first = try MailStore(path: dbPath)
        try await first.setPeople(["ana@example.com", "bob@example.com"])

        let reopened = try MailStore(path: dbPath)

        let people = try await reopened.knownPeople()
        XCTAssertEqual(people, ["ana@example.com", "bob@example.com"])
    }

    func testARethreadAfterSettingPeopleGroupsByTheNewSet() async throws {
        let store = try MailStore()
        let account = Account(emailAddress: "me@x.com", imapHost: "imap.x.com", smtpHost: "smtp.x.com")
        try await store.upsert(account)
        let claimed = MailingList(id: "evil.example", name: "Evil", post: "carol@example.com")
        try await store.save([
            Message(messageID: "<e@x>", subject: "join", from: Participant(address: "evil@example.net"),
                    to: [Participant(address: "me@x.com")], date: Date(timeIntervalSince1970: 60), mailingList: claimed),
            Message(messageID: "<d@x>", subject: "hello", from: Participant(address: "dan@example.net"),
                    to: [Participant(address: "carol@example.com")], date: Date(timeIntervalSince1970: 120)),
        ], accountID: account.id, mailboxName: "INBOX")
        try await store.rethread(accountID: account.id)
        let before = try await store.threadSummaries(accountID: account.id).count

        try await store.setPeople(["carol@example.com"])
        try await store.rethread(accountID: account.id)

        let after = try await store.threadSummaries(accountID: account.id).count
        XCTAssertEqual([before, after], [1, 2])
    }
}
