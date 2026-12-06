// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import XCTest
import GRDB
@testable import ZirbeCore

/// The inbox row's one-line preview. It is derived from the body once, when the
/// body is stored, and read back on each rethread rather than re-derived, so
/// these cover both that it still appears and that it survives the paths which
/// rewrite a message row without its body.
final class MailStoreSnippetTests: XCTestCase {
    private func account() -> Account {
        Account(emailAddress: "me@x.com", imapHost: "imap.x.com", smtpHost: "smtp.x.com")
    }

    /// A synced message. It carries a UID because everything the server hands back
    /// does, and the backfill scan skips rows without one.
    private func msg(id: String, references: [String] = [], from: String, minutes: Int, reaction: String? = nil) -> Message {
        Message(
            messageID: id,
            uid: UInt32(minutes),
            inReplyTo: references.last,
            references: references,
            subject: "Lunch",
            from: Participant(address: from),
            date: Date(timeIntervalSince1970: TimeInterval(minutes * 60)),
            flags: [.seen],
            reaction: reaction
        )
    }

    /// The header-only row has no preview; storing its body gives the thread one.
    func testPreviewAppearsOnceTheBodyIsStored() async throws {
        let store = try MailStore()
        let acct = account()
        try await store.upsert(acct)

        let one = msg(id: "<a@x>", from: "p@x.com", minutes: 1)
        try await store.save([one], accountID: acct.id, mailboxName: "INBOX")
        try await store.rethread(accountID: acct.id)
        var summaries = try await store.threadSummaries(accountID: acct.id)
        XCTAssertNil(summaries.first?.preview, "a synced header carries no body to preview")

        try await store.storeBodies([one.id: (text: "Shall we say one o'clock?", hasHTML: false, attachments: [])], accountID: acct.id)
        try await store.rethread(accountID: acct.id)
        summaries = try await store.threadSummaries(accountID: acct.id)
        XCTAssertEqual(summaries.first?.preview, "Shall we say one o'clock?")
    }

    /// The preview follows the newest chat message as a thread grows.
    func testPreviewTracksTheNewestMessage() async throws {
        let store = try MailStore()
        let acct = account()
        try await store.upsert(acct)

        let first = msg(id: "<a@x>", from: "p@x.com", minutes: 1)
        let second = msg(id: "<b@x>", references: ["<a@x>"], from: "me@x.com", minutes: 5)
        try await store.save([first, second], accountID: acct.id, mailboxName: "INBOX")
        try await store.storeBodies([
            first.id: (text: "Shall we say one o'clock?", hasHTML: false, attachments: []),
            second.id: (text: "One works.", hasHTML: false, attachments: []),
        ], accountID: acct.id)
        try await store.rethread(accountID: acct.id)

        let summaries = try await store.threadSummaries(accountID: acct.id)
        XCTAssertEqual(summaries.count, 1)
        XCTAssertEqual(summaries.first?.preview, "One works.")
    }

    /// A tapback is not a glance: the preview stays on the newest real message.
    func testReactionNeverBecomesThePreview() async throws {
        let store = try MailStore()
        let acct = account()
        try await store.upsert(acct)

        let real = msg(id: "<a@x>", from: "p@x.com", minutes: 1)
        let tapback = msg(id: "<b@x>", references: ["<a@x>"], from: "me@x.com", minutes: 9, reaction: "👍")
        try await store.save([real, tapback], accountID: acct.id, mailboxName: "INBOX")
        try await store.storeBodies([
            real.id: (text: "Shall we say one o'clock?", hasHTML: false, attachments: []),
            tapback.id: (text: "Reacted 👍 to \"Shall we say one o'clock?\"", hasHTML: false, attachments: []),
        ], accountID: acct.id)
        try await store.rethread(accountID: acct.id)

        let summaries = try await store.threadSummaries(accountID: acct.id)
        XCTAssertEqual(summaries.first?.preview, "Shall we say one o'clock?")
    }

    /// A later sync re-saves the same message as headers only, keeping the cached
    /// body. The preview is derived from that body, so it has to be kept with it or
    /// the row would silently go blank on the next sync.
    func testPreviewSurvivesAHeaderOnlyResave() async throws {
        let store = try MailStore()
        let acct = account()
        try await store.upsert(acct)

        let one = msg(id: "<a@x>", from: "p@x.com", minutes: 1)
        try await store.save([one], accountID: acct.id, mailboxName: "INBOX")
        try await store.storeBodies([one.id: (text: "Shall we say one o'clock?", hasHTML: false, attachments: [])], accountID: acct.id)
        try await store.rethread(accountID: acct.id)
        var summaries = try await store.threadSummaries(accountID: acct.id)
        XCTAssertEqual(summaries.first?.preview, "Shall we say one o'clock?")

        // What a sync does: the same envelope again, with no body attached.
        try await store.save([one], accountID: acct.id, mailboxName: "INBOX")
        try await store.rethread(accountID: acct.id)
        summaries = try await store.threadSummaries(accountID: acct.id)
        XCTAssertEqual(summaries.first?.preview, "Shall we say one o'clock?")
    }

    /// A re-save refreshes the headers, so read state changed in another client
    /// lands here — while the cached body and its preview stay put. The two halves
    /// pull against each other: the columns a sync must overwrite and the columns it
    /// must not are the same statement, so they're worth asserting together.
    func testResyncRefreshesFlagsAndKeepsTheBody() async throws {
        let store = try MailStore()
        let acct = account()
        try await store.upsert(acct)

        var one = msg(id: "<a@x>", from: "p@x.com", minutes: 1)
        one.flags = []
        try await store.save([one], accountID: acct.id, mailboxName: "INBOX")
        try await store.storeBodies([one.id: (text: "Shall we say one o'clock?", hasHTML: false, attachments: [])], accountID: acct.id)
        try await store.rethread(accountID: acct.id)

        var summaries = try await store.threadSummaries(accountID: acct.id)
        XCTAssertTrue(summaries.first?.isUnread ?? false)
        XCTAssertEqual(summaries.first?.preview, "Shall we say one o'clock?")

        // The same message again, now read on the server, still header-only.
        one.flags = [.seen]
        try await store.save([one], accountID: acct.id, mailboxName: "INBOX")
        try await store.rethread(accountID: acct.id)

        summaries = try await store.threadSummaries(accountID: acct.id)
        XCTAssertFalse(summaries.first?.isUnread ?? true, "a flag change on the server reaches the cache")
        XCTAssertEqual(summaries.first?.preview, "Shall we say one o'clock?", "and the body it doesn't carry is left alone")
    }

    /// The sync's body backfill moves the row's preview into place on its own, so
    /// the second full rethread it used to need is gone. Deliberately never
    /// rethreads after storing the body: if the preview shows up here, it got there
    /// by the targeted update and nothing else.
    func testBackfilledBodyUpdatesThePreviewWithoutARethread() async throws {
        let store = try MailStore()
        let acct = account()
        try await store.upsert(acct)

        let first = msg(id: "<a@x>", from: "p@x.com", minutes: 1)
        let latest = msg(id: "<b@x>", references: ["<a@x>"], from: "p@x.com", minutes: 5)
        try await store.save([first, latest], accountID: acct.id, mailboxName: "INBOX")
        try await store.rethread(accountID: acct.id)

        var summaries = try await store.threadSummaries(accountID: acct.id)
        XCTAssertNil(summaries.first?.preview, "no body yet, so no preview")

        // What the sync does: fetch the one message per thread the row previews.
        let needing = try await store.latestMessagesNeedingBodies(accountID: acct.id)
        XCTAssertEqual(needing.map(\.id), [latest.id], "the backfill targets the newest message")

        try await store.storeBodies([latest.id: (text: "One works.", hasHTML: false, attachments: [])], accountID: acct.id)
        try await store.refreshThreadSnippets(fromLatestMessages: [latest.id], accountID: acct.id)

        summaries = try await store.threadSummaries(accountID: acct.id)
        XCTAssertEqual(summaries.first?.preview, "One works.")
    }

    /// The targeted update touches the thread the message belongs to and no other.
    func testTheRefreshLeavesOtherThreadsAlone() async throws {
        let store = try MailStore()
        let acct = account()
        try await store.upsert(acct)

        let mine = msg(id: "<a@x>", from: "p@x.com", minutes: 1)
        let other = msg(id: "<z@x>", from: "r@x.com", minutes: 5)
        try await store.save([mine, other], accountID: acct.id, mailboxName: "INBOX")
        try await store.storeBodies([
            mine.id: (text: "One works.", hasHTML: false, attachments: []),
            other.id: (text: "Different conversation.", hasHTML: false, attachments: []),
        ], accountID: acct.id)
        try await store.rethread(accountID: acct.id)
        try await store.refreshThreadSnippets(fromLatestMessages: [mine.id], accountID: acct.id)

        let summaries = try await store.threadSummaries(accountID: acct.id)
        XCTAssertEqual(summaries.count, 2)
        XCTAssertEqual(summaries.first { $0.id.contains("a@x") }?.preview, "One works.")
        XCTAssertEqual(
            summaries.first { $0.id.contains("z@x") }?.preview,
            "Different conversation.",
            "the other thread keeps the preview the rethread gave it"
        )
    }

    /// The preview shows the sender's own words, not the quoted history under them.
    func testPreviewFoldsTheQuoteTrailer() async throws {
        let store = try MailStore()
        let acct = account()
        try await store.upsert(acct)

        let reply = msg(id: "<a@x>", from: "p@x.com", minutes: 1)
        try await store.save([reply], accountID: acct.id, mailboxName: "INBOX")
        try await store.storeBodies([reply.id: (
            text: "One works.\n\nOn Monday, p@x.com wrote:\n> Shall we say one o'clock?\n",
            hasHTML: false,
            attachments: []
        )], accountID: acct.id)
        try await store.rethread(accountID: acct.id)

        let summaries = try await store.threadSummaries(accountID: acct.id)
        let preview = try XCTUnwrap(summaries.first?.preview)
        XCTAssertEqual(preview, "One works.")
    }
}

/// The v17 upgrade. A database that predates the stored preview holds bodies but
/// no previews; the migration has to derive them, or every conversation already
/// synced would show a blank inbox row until its body happened to be fetched again.
final class MessageSnippetMigrationTests: XCTestCase {
    func testUpgradeBackfillsPreviewsFromCachedBodies() throws {
        let dbQueue = try DatabaseQueue()

        // A store as it stood before the preview column existed.
        try MailStore.migrator.migrate(dbQueue, upTo: "v16-message-mailbox-index")
        try dbQueue.write { db in
            try db.execute(
                sql: """
                    INSERT INTO message
                        (id, accountID, mailboxName, referenceIDs, toParticipants, ccParticipants,
                         flags, bodyText, hasHTML, attachments, sendState)
                    VALUES (?, ?, ?, '[]', '[]', '[]', '[]', ?, 0, '[]', 'sent')
                    """,
                arguments: [
                    "<a@x>", "acct", "INBOX",
                    "One works.\n\nOn Monday, p@x.com wrote:\n> Shall we say one o'clock?\n",
                ]
            )
            // And a header-only row, which has nothing to derive from.
            try db.execute(
                sql: """
                    INSERT INTO message
                        (id, accountID, mailboxName, referenceIDs, toParticipants, ccParticipants,
                         flags, hasHTML, attachments, sendState)
                    VALUES (?, ?, ?, '[]', '[]', '[]', '[]', 0, '[]', 'sent')
                    """,
                arguments: ["<b@x>", "acct", "INBOX"]
            )
        }

        try MailStore.migrator.migrate(dbQueue)

        try dbQueue.read { db in
            let withBody = try String.fetchOne(db, sql: "SELECT snippet FROM message WHERE id = '<a@x>'")
            XCTAssertEqual(withBody, "One works.", "a cached body is previewed, quote folded")
            let headerOnly = try String.fetchOne(db, sql: "SELECT snippet FROM message WHERE id = '<b@x>'")
            XCTAssertNil(headerOnly, "a header-only row has no body to preview")
        }
    }
}

extension MailStoreSnippetTests {
    private func meetingMessage(from: String, invite: Invite) -> Message {
        Message(
            messageID: "<m@x>", uid: 1, subject: "Lunch", from: Participant(address: from, claimedName: from == "me@x.com" ? nil : "Ana"),
            date: Date(timeIntervalSince1970: 60), flags: [.seen], bodyText: "", invite: invite
        )
    }

    private func preview(_ message: Message) async throws -> String? {
        let store = try MailStore()
        let acct = account()
        try await store.upsert(acct)
        try await store.save([message], accountID: acct.id, mailboxName: "INBOX")
        try await store.rethread(accountID: acct.id)
        return try await store.threadSummaries(accountID: acct.id).first?.preview
    }

    private func answer(_ method: Invite.Method, _ status: Invite.ParticipationStatus, _ address: String) -> Invite {
        Invite(uid: "lunch@x", method: method, summary: "Lunch", attendees: [.init(claimedName: "Ana", address: address, status: status)])
    }

    func testATextLessMeetingMessagePreviewsAsItsLine() async throws {
        let own = try await preview(meetingMessage(from: "me@x.com", invite: answer(.reply, .accepted, "me@x.com")))
        XCTAssertEqual(own, "You accepted Lunch")
        let theirs = try await preview(meetingMessage(from: "ana@x.com", invite: answer(.reply, .declined, "ana@x.com")))
        XCTAssertEqual(theirs, "ana@x.com declined Lunch")
        let counter = try await preview(meetingMessage(from: "ana@x.com", invite: answer(.counter, .tentative, "ana@x.com")))
        XCTAssertEqual(counter, "ana@x.com proposed a new time for Lunch")
        let request = Invite(uid: "lunch@x", summary: "Lunch")
        let invited = try await preview(meetingMessage(from: "ana@x.com", invite: request))
        XCTAssertEqual(invited, "Lunch")
        var cancel = request
        cancel.method = .cancel
        let cancelled = try await preview(meetingMessage(from: "ana@x.com", invite: cancel))
        XCTAssertEqual(cancelled, "Cancelled: Lunch")
    }

    func testAnAnswerPreviewsWithItsMeetingsTitle() async throws {
        let store = try MailStore()
        let acct = account()
        try await store.upsert(acct)
        let request = Message(
            messageID: "<a@x>", uid: 1, subject: "Lunch", from: Participant(address: "ana@x.com"),
            date: Date(timeIntervalSince1970: 60), bodyText: "", invite: Invite(uid: "lunch@x", summary: "Lunch", organizer: .init(address: "ana@x.com"), attendees: [.init(address: "ben@x.com")])
        )
        let reply = Message(
            messageID: "<b@x>", uid: 2, subject: "Declined: Lunch", from: Participant(address: "ben@x.com", claimedName: "Ben"),
            date: Date(timeIntervalSince1970: 120), bodyText: "",
            invite: Invite(uid: "lunch@x", method: .reply, summary: "Declined: Lunch", organizer: .init(address: "ana@x.com"),
                           attendees: [.init(claimedName: "Ben", address: "ben@x.com", status: .declined)])
        )
        try await store.save([request, reply], accountID: acct.id, mailboxName: "INBOX")
        try await store.rethread(accountID: acct.id)
        let summaries = try await store.threadSummaries(accountID: acct.id)
        XCTAssertEqual(summaries.map(\.preview), ["ben@x.com declined Lunch"])
    }

    func testAHeaderResaveThatBringsAnInviteRefreshesThePreviewAndTheSearch() async throws {
        let store = try MailStore()
        let acct = account()
        try await store.upsert(acct)
        var header = Message(messageID: "<a@x>", uid: 1, subject: "Plans", from: Participant(address: "ana@x.com"), date: Date(timeIntervalSince1970: 60))
        try await store.save([header], accountID: acct.id, mailboxName: "INBOX")
        try await store.rethread(accountID: acct.id)
        var summaries = try await store.threadSummaries(accountID: acct.id)
        XCTAssertNil(summaries.first?.preview)

        header.invite = Invite(uid: "picnic@x", summary: "Picnic", location: "Riverside")
        try await store.save([header], accountID: acct.id, mailboxName: "INBOX")
        try await store.rethread(accountID: acct.id)
        summaries = try await store.threadSummaries(accountID: acct.id)
        XCTAssertEqual(summaries.first?.preview, "Picnic")
        let hits = try await store.searchThreads(accountID: acct.id, query: "riverside")
        XCTAssertEqual(hits.count, 1, "the meeting's words are searchable once the envelope brings it")
    }

    func testAnEmptyBackfilledBodyKeepsTheMeetingLine() async throws {
        let store = try MailStore()
        let acct = account()
        try await store.upsert(acct)
        let header = Message(
            messageID: "<a@x>", uid: 1, subject: "Lunch", from: Participant(address: "ana@x.com"),
            date: Date(timeIntervalSince1970: 60), invite: Invite(uid: "lunch@x", summary: "Lunch")
        )
        try await store.save([header], accountID: acct.id, mailboxName: "INBOX")
        try await store.rethread(accountID: acct.id)
        try await store.storeBodies([header.id: FetchedBody(text: "", hasHTML: false, invite: header.invite)], accountID: acct.id)
        try await store.refreshThreadSnippets(fromLatestMessages: [header.id], accountID: acct.id)
        let summaries = try await store.threadSummaries(accountID: acct.id)
        XCTAssertEqual(summaries.first?.preview, "Lunch")
    }
}

final class MeetingSnippetMigrationTests: XCTestCase {
    func testUpgradeDropsTheOldMeetingGlance() throws {
        let dbQueue = try DatabaseQueue()
        try MailStore.migrator.migrate(dbQueue, upTo: "v31-thread-alert")
        try dbQueue.write { db in
            for (id, body, snippet, invite) in [
                ("<invite@x>", "", "Invitation: Lunch", "{}"),
                ("<update@x>", "Moved to 1pm", "Moved to 1pm", "{}"),
                ("<plain@x>", "Hello", "Hello", nil),
            ] as [(String, String, String, String?)] {
                try db.execute(
                    sql: """
                        INSERT INTO message
                            (id, accountID, mailboxName, referenceIDs, toParticipants, ccParticipants,
                             flags, bodyText, hasHTML, attachments, sendState, snippet, invite, media)
                        VALUES (?, 'acct', 'INBOX', '[]', '[]', '[]', '[]', ?, 0, '[]', 'sent', ?, ?, 0)
                        """,
                    arguments: [id, body, snippet, invite]
                )
            }
        }

        try MailStore.migrator.migrate(dbQueue)

        try dbQueue.read { db in
            XCTAssertNil(try String.fetchOne(db, sql: "SELECT snippet FROM message WHERE id = '<invite@x>'"))
            XCTAssertEqual(try String.fetchOne(db, sql: "SELECT snippet FROM message WHERE id = '<update@x>'"), "Moved to 1pm")
            XCTAssertEqual(try String.fetchOne(db, sql: "SELECT snippet FROM message WHERE id = '<plain@x>'"), "Hello")
        }
    }
}
