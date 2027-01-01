// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)
//
// The offline source of truth: a GRDB/SQLite store of accounts, mailboxes,
// messages, and threads. The network syncs into it; the UI only ever reads
// from it, so the app never blocks on a server. Threading is recomputed on
// each sync (cheap at this scale) and the result is persisted, so the inbox is
// a single ordered query rather than a graph walk.

import Foundation
import GRDB
import ZirbeTrust

// MARK: - Stored records

/// One persisted message row. JSON-backed columns (referenceIDs,
/// toParticipants, flags) are stored automatically by GRDB's Codable support.
struct MessageRow: Codable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "message"

    var id: String
    var accountID: String
    var mailboxName: String
    var uid: Int64?
    var messageID: String?
    var inReplyTo: String?
    var referenceIDs: [String]
    var subject: String?
    var fromAddress: String?
    var fromName: String?
    var toParticipants: [Participant]
    var ccParticipants: [Participant]
    var date: Date?
    var flags: [Flag]
    var bodyText: String?
    var hasHTML: Bool
    var attachments: [MessageAttachment]
    var threadID: String?
    /// Delivery state, persisted so a failed-to-send bubble survives a relaunch.
    /// Stored as the `SendState` raw value; defaults to `sent` for every row that
    /// predates the column and every message that came from the server.
    var sendState: String
    /// A reaction emoji when this message is a tapback rather than a chat message,
    /// else nil. Persisted so a received or sent reaction shows as a badge without
    /// re-reading the header, and so the unread and notification queries can filter
    /// reactions out at the database.
    var reaction: String?
    var snippet: String?
    @Readable var invite: Invite?
    var transcript: String?
    var media: Int
    /// The mailing list the message came through, as JSON, from its `List-Id`.
    var mailingList: MailingList?
    /// The `List-Unsubscribe` links, as JSON; nil on rows stored before they were kept.
    var unsubscribe: [String]?
    /// The message's kinds as raw values in `MessageKind` order; nil when it has none.
    var kinds: [String]?
    /// `Reply-To`, as JSON; nil when the message names none.
    var replyTo: [Participant]?
    /// The UID of the message's copy in Sent while the row is filed in another
    /// folder, 0 while that copy has no UID yet. The row's content is that copy's.
    var sentUID: Int64?
    /// Whether the message has a `List-Id` or `List-Unsubscribe` header; nil
    /// while its headers are owed a reread from the server.
    var listMail: Bool?
    /// The junk filter's tokens, as JSON; nil until the message's text part is read.
    var junkTokens: [String]?
    /// Whether the message's HTML body is laid out as designed mail; nil until it is judged.
    var designed: Bool?
    var arrived: Date?
    /// The message's `Receipt` raw value; nil when its headers do not say.
    var receipt: String?

    init(_ message: Message, accountID: String, mailboxName: String) {
        var filed = message
        filed.mailboxName = mailboxName
        self.id = filed.id
        self.accountID = accountID
        self.mailboxName = mailboxName
        self.uid = message.uid.map(Int64.init)
        self.messageID = message.messageID
        self.inReplyTo = message.inReplyTo
        self.referenceIDs = message.references
        self.subject = message.subject
        self.fromAddress = message.from?.address
        self.fromName = message.from?.claimedName
        self.toParticipants = message.to
        self.ccParticipants = message.cc
        self.date = message.date
        self.flags = Array(message.flags)
        self.bodyText = message.bodyText
        self.hasHTML = message.hasHTML
        self.attachments = message.attachments
        self.threadID = nil
        self.sendState = message.sendState.rawValue
        self.reaction = message.reaction
        self.invite = message.invite
        self.transcript = message.transcript
        self.media = message.media.rawValue
        self.mailingList = message.mailingList
        self.unsubscribe = message.unsubscribe.isEmpty ? nil : message.unsubscribe
        self.kinds = message.kinds.isEmpty ? nil : MessageKind.allCases.filter(message.kinds.contains).map(\.rawValue)
        self.replyTo = message.replyTo.isEmpty ? nil : message.replyTo
        self.listMail = message.isListMail
        self.junkTokens = message.junkTokens.isEmpty ? nil : message.junkTokens
        self.designed = message.designed ? true : nil
        self.arrived = message.arrived
        self.receipt = message.receipt?.rawValue
        self.snippet = message.bodyText.flatMap(Self.preview(of:))
            ?? message.transcript.flatMap(Self.preview(of:))
    }

    /// The stored preview for a body, or nil when it reduces to nothing.
    static func preview(of body: String) -> String? {
        let glance = QuotedText.snippet(body)
        return glance.isEmpty ? nil : glance
    }

    /// The columns a fetched body owns. A synced envelope carries none of them, so
    /// a re-save of an already-cached message must leave them alone.
    static let bodyColumns: Set<String> = ["bodyText", "hasHTML", "attachments", "snippet", "transcript", "designed"]

    static let filingColumns = ["mailboxName", "uid", "flags"]

    /// Every other column: what a sync refreshes on a row it already has. Read off
    /// the table itself rather than listed by hand, so a column added in a later
    /// migration can't quietly go un-updated. The primary key is excluded — it's the
    /// row being addressed, not a value to write.
    static func headerColumns(in db: Database) throws -> [String] {
        try db.columns(in: databaseTableName)
            .map(\.name)
            .filter { $0 != "id" && $0 != "accountID" && $0 != "media" && $0 != "invite" && $0 != "sentUID" && $0 != "junkTokens" && !bodyColumns.contains($0) }
    }

    static func mergeMedia(_ media: Int, id: String, accountID: String, in db: Database) throws {
        try db.execute(
            sql: "UPDATE message SET media = media | ? WHERE accountID = ? AND id = ?",
            arguments: [media, accountID, id]
        )
    }

    static func key(id: String, accountID: String) -> [String: (any DatabaseValueConvertible)?] {
        ["accountID": accountID, "id": id]
    }

    var message: Message {
        Message(
            messageID: messageID,
            uid: uid.map { UInt32(truncatingIfNeeded: $0) },
            inReplyTo: inReplyTo,
            references: referenceIDs,
            subject: subject,
            from: fromAddress.map { Participant(address: $0, claimedName: fromName) },
            replyTo: replyTo ?? [],
            to: toParticipants,
            cc: ccParticipants,
            date: date,
            flags: Set(flags),
            bodyText: bodyText,
            hasHTML: hasHTML,
            attachments: attachments,
            sendState: SendState(rawValue: sendState) ?? .sent,
            reaction: reaction,
            invite: invite,
            transcript: transcript,
            media: MessageMedia(rawValue: media),
            mailingList: mailingList,
            unsubscribe: unsubscribe ?? [],
            isListMail: listMail ?? false,
            designed: designed ?? false,
            mailboxName: mailboxName,
            junkTokens: junkTokens ?? [],
            arrived: arrived,
            receipt: receipt.flatMap(Receipt.init(rawValue:))
        )
    }
}

/// A two-column projection of `message` for the unread-count read: just the
/// mailbox and the flags JSON, so counting unseen mail never decodes a full
/// `MessageRow` (body text, participant and attachment blobs). GRDB decodes the
/// `flags` column the same way `MessageRow` does.
private struct UnreadProbe: Decodable, FetchableRecord {
    var mailboxName: String
    var flags: [Flag]
}

/// The columns a notification and the app badge judge an inbox message by,
/// leaving out the body and the participant and attachment blobs.
private struct ArrivalProbe: Decodable, FetchableRecord {
    var threadID: String?
    var fromName: String?
    var fromAddress: String?
    var subject: String?
    var kinds: [String]?
    var reaction: String?
    var flags: [Flag]

    /// The stored kinds with unknown raw values dropped; `anythingElse` when none remain.
    var arrivalKinds: Set<MessageKind> {
        let known = Set((kinds ?? []).compactMap(MessageKind.init(rawValue:)))
        return known.isEmpty ? [.anythingElse] : known
    }
}

/// What a save needs to know of the row a message already has.
private struct HeldRow: Decodable, FetchableRecord {
    var mailboxName: String
    var uid: Int64?
    var sentUID: Int64?
    var date: Date?
    var inviteMissing: Bool
}

/// The reads behind `trustFacts`: a row per message, a row per person on a
/// message's headers and invitation, and a row per thread member.
private enum TrustRead {
    static let messages = """
        SELECT rowid, id, uid, messageID, subject, fromAddress, fromName, date, reaction IS NOT NULL,
            json_extract(mailingList, '$.id'), json_extract(mailingList, '$.name'), json_extract(mailingList, '$.post'),
            unsubscribe IS NOT NULL AND unsubscribe != '[]', mailboxName, sentUID IS NOT NULL, threadID,
            invite IS NOT NULL AND json_valid(invite), listMail,
            arrived, receipt,
            EXISTS (SELECT 1 FROM json_each(\(array("flags"))) WHERE json_extract(value, '$.seen') IS NOT NULL)
        FROM message WHERE accountID = ?
        """

    enum Field: Int {
        case to, cc, replyTo, organizer, attendees
    }

    static let people = """
        SELECT message.rowid, 0, json_extract(value, '$.address'), json_extract(value, '$.displayName')
            FROM message, json_each(\(array("toParticipants"))) WHERE accountID = ?1
        UNION ALL SELECT message.rowid, 1, json_extract(value, '$.address'), json_extract(value, '$.displayName')
            FROM message, json_each(\(array("ccParticipants"))) WHERE accountID = ?1
        UNION ALL SELECT message.rowid, 2, json_extract(value, '$.address'), json_extract(value, '$.displayName')
            FROM message, json_each(\(array("replyTo"))) WHERE accountID = ?1
        UNION ALL SELECT rowid, 3, json_extract(invite, '$.organizer.address'), json_extract(invite, '$.organizer.name')
            FROM message WHERE accountID = ?1 AND json_valid(invite)
        UNION ALL SELECT message.rowid, 4, json_extract(value, '$.address'), json_extract(value, '$.name')
            FROM message, json_each(\(array("json_extract(invite, '$.attendees')", valid: "invite"))) WHERE accountID = ?1
        """

    static let threads = """
        SELECT thread.id, contextMessageID, json_extract(value, '$.address'), json_extract(value, '$.displayName')
        FROM thread LEFT JOIN json_each(\(array("participants"))) WHERE accountID = ? ORDER BY thread.id
        """

    private static func array(_ value: String, valid column: String? = nil) -> String {
        "CASE WHEN json_valid(\(column ?? value)) AND json_type(\(value)) = 'array' THEN \(value) ELSE '[]' END"
    }
}

/// A body-free projection of `message` for the rethread. Threading needs the
/// headers, and a thread row needs the flags, participants, and dates; neither
/// needs `bodyText`, which is the one KB-scale column and by far the most
/// expensive to read — reading it for every message is most of what a rethread
/// costs. Only the newest message of each thread has its body read after, for the
/// preview snippet. `attachments` is dropped for the same reason (nothing a
/// thread row shows comes from it) and rebuilt empty.
private struct ThreadingProbe: Decodable, FetchableRecord {
    var id: String
    var uid: Int64?
    var messageID: String?
    var inReplyTo: String?
    var referenceIDs: [String]
    var subject: String?
    var fromAddress: String?
    var fromName: String?
    var toParticipants: [Participant]
    var ccParticipants: [Participant]
    var date: Date?
    var flags: [Flag]
    var hasHTML: Bool
    var threadID: String?
    var sendState: String
    var reaction: String?
    var snippet: String?
    /// Read for the meeting UID an invitation threads by; nil on ordinary mail.
    @Readable var invite: Invite?
    var media: Int
    var mailboxName: String
    var sentUID: Int64?
    /// Read so a mailing list's messages thread as one conversation.
    var mailingList: MailingList?
    /// Read so a thread row knows whether it holds written text.
    var kinds: [String]?
    var designed: Bool?
    var listMail: Bool?

    /// The columns to select, in one place so the SQL and the decoder can't drift.
    static let columns = "id, uid, messageID, inReplyTo, referenceIDs, subject, fromAddress, fromName, toParticipants, ccParticipants, date, flags, hasHTML, threadID, sendState, reaction, snippet, invite, media, mailboxName, sentUID, mailingList, kinds, designed, listMail"

    /// The domain message, with an empty body and no attachments. Enough to thread
    /// and to build a thread row, and never written back.
    var message: Message {
        Message(
            messageID: messageID,
            uid: uid.map { UInt32(truncatingIfNeeded: $0) },
            inReplyTo: inReplyTo,
            references: referenceIDs,
            subject: subject,
            from: fromAddress.map { Participant(address: $0, claimedName: fromName) },
            to: toParticipants,
            cc: ccParticipants,
            date: date,
            flags: Set(flags),
            bodyText: nil,
            hasHTML: hasHTML,
            attachments: [],
            sendState: SendState(rawValue: sendState) ?? .sent,
            reaction: reaction,
            invite: invite,
            media: MessageMedia(rawValue: media),
            mailingList: mailingList,
            isListMail: listMail ?? false,
            kinds: Set((kinds ?? []).compactMap(MessageKind.init(rawValue:))),
            designed: designed ?? false,
            mailboxName: mailboxName,
            inSent: sentUID != nil
        )
    }
}

/// One persisted thread row, carrying everything the inbox list shows so the
/// list never has to load messages.
struct ThreadRow: Codable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "thread"

    var id: String
    var accountID: String
    var subject: String
    var lastActivity: Date?
    var isUnread: Bool
    var isFlagged: Bool
    var messageCount: Int
    var participants: [Participant]
    var snippet: String?
    /// The id of the message a split-off conversation answers, shown above its
    /// own messages. That message belongs to another conversation.
    var contextMessageID: String?
    var media: Int
    var hasTextMessage: Bool

    init(_ thread: Thread, accountID: String, snippet: String?) {
        self.id = thread.id
        self.accountID = accountID
        self.subject = thread.subject
        self.lastActivity = thread.lastActivity
        self.isUnread = thread.isUnread
        self.isFlagged = thread.isFlagged
        self.messageCount = thread.messageCount
        self.participants = thread.participants
        self.snippet = snippet
        self.contextMessageID = thread.context?.id
        self.media = thread.conversationMessages.reduce(MessageMedia()) { $0.union($1.media) }.rawValue
        self.hasTextMessage = thread.conversationMessages.contains(where: \.isTextMessage)
    }

    static func snippetSource(of thread: Thread) -> Message? {
        thread.messages.filter { !$0.isReaction }.max {
            ($0.date ?? .distantPast) < ($1.date ?? .distantPast)
        }
    }

    var summary: ThreadSummary {
        ThreadSummary(
            id: id,
            accountID: accountID,
            subject: subject,
            participants: participants,
            lastActivity: lastActivity,
            isUnread: isUnread,
            isFlagged: isFlagged,
            messageCount: messageCount,
            preview: snippet,
            media: MessageMedia(rawValue: media),
            hasTextMessage: hasTextMessage
        )
    }
}

/// One persisted mailbox row. Keyed by (accountID, name) since a folder name is
/// only unique within an account.
struct MailboxRow: Codable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "mailbox"

    var accountID: String
    var name: String
    var role: String?
    var hierarchyDelimiter: String?

    init(_ mailbox: Mailbox) {
        self.accountID = mailbox.accountID
        self.name = mailbox.name
        self.role = mailbox.role?.rawValue
        self.hierarchyDelimiter = mailbox.hierarchyDelimiter
    }

    var mailbox: Mailbox {
        Mailbox(
            accountID: accountID,
            name: name,
            role: role.flatMap(MailboxRole.init(rawValue:)),
            hierarchyDelimiter: hierarchyDelimiter
        )
    }
}

// Account persists as itself; its stored `id` is the primary key.
extension Account: FetchableRecord, PersistableRecord {
    public static var databaseTableName: String { "account" }
}

// MARK: - Search index

/// The full-text index over cached messages.
///
/// Search used to be six `LIKE '%query%'` comparisons per message row. A leading
/// wildcard means no index can be used, so every search read every message in the
/// account — including the KB-scale `bodyText` of each — and compared it six ways.
/// FTS5 inverts that: the words are indexed, so a search looks up the term rather
/// than scanning the mail.
///
/// The index is a standalone table rather than an external-content one over
/// `message`, because what it should hold isn't what `message` stores. Recipients
/// live there as JSON, and indexing that verbatim would make the keys searchable
/// too — "display" would match every message ever received. Here they are
/// flattened to names and addresses, so the tokens are only ever things a person
/// would search for.
///
/// Deletions are handled by a trigger rather than by hand. Messages leave the
/// cache from four places (a trashed thread, a blocked sender, a prune, a
/// UIDVALIDITY rebuild), three of which delete by predicate and never know which
/// ids they removed; a trigger can't be forgotten by a fifth. Writes stay in Swift,
/// where the flattening lives.
enum SearchIndex {
    static let tableName = "messageSearch"

    /// Everyone on the message as plain text: names and addresses, never the JSON
    /// keys they are stored under.
    static func participantText(to: [Participant], cc: [Participant]) -> String {
        (to + cc)
            .flatMap { [$0.claimedName, $0.address].compactMap { $0 } }
            .joined(separator: " ")
    }

    /// The sender as plain text: display name and address together, so either finds
    /// the message.
    static func senderText(name: String?, address: String?) -> String {
        [name, address].compactMap { $0 }.joined(separator: " ")
    }

    /// Index a message, replacing whatever was held for it.
    static func index(
        messageID: String,
        accountID: String,
        subject: String?,
        sender: String,
        participants: String,
        body: String?,
        in db: Database
    ) throws {
        try db.execute(
            sql: "DELETE FROM \(tableName) WHERE accountID = ? AND messageID = ?",
            arguments: [accountID, messageID]
        )
        try db.execute(
            sql: """
                INSERT INTO \(tableName) (accountID, messageID, subject, sender, participants, body)
                VALUES (?, ?, ?, ?, ?, ?)
                """,
            arguments: [accountID, messageID, subject, sender, participants, body]
        )
    }

    /// Index a row whole, body included.
    static func index(_ row: MessageRow, in db: Database) throws {
        try index(
            messageID: row.id,
            accountID: row.accountID,
            subject: row.subject,
            sender: senderText(name: row.fromName, address: row.fromAddress),
            participants: participantText(to: row.toParticipants, cc: row.ccParticipants),
            body: bodyText(row.bodyText, invite: row.invite, transcript: row.transcript),
            in: db
        )
    }

    /// Refresh a message's header text and leave its body text alone — the mirror
    /// of a header-only re-save, which carries no body to index. Falls back to a
    /// whole write if the message somehow isn't indexed yet, so a gap can't persist.
    static func indexHeaders(_ row: MessageRow, in db: Database) throws {
        try db.execute(
            sql: """
                UPDATE \(tableName) SET subject = ?, sender = ?, participants = ?
                WHERE accountID = ? AND messageID = ?
                """,
            arguments: [
                row.subject,
                senderText(name: row.fromName, address: row.fromAddress),
                participantText(to: row.toParticipants, cc: row.ccParticipants),
                row.accountID,
                row.id,
            ]
        )
        if db.changesCount == 0 { try index(row, in: db) }
    }

    static func indexInvite(_ row: MessageRow, in db: Database) throws {
        guard row.invite != nil else { return }
        let stored = try Row.fetchOne(
            db,
            sql: "SELECT bodyText, transcript FROM message WHERE accountID = ? AND id = ?",
            arguments: [row.accountID, row.id]
        )
        let body = bodyText(stored?["bodyText"], invite: row.invite, transcript: stored?["transcript"])
        try indexBody(body, messageID: row.id, accountID: row.accountID, in: db)
    }

    static func bodyText(_ body: String?, invite: Invite?, transcript: String?) -> String {
        let text = (body?.isEmpty ?? true) ? (invite?.searchText ?? "") : (body ?? "")
        return [text, transcript ?? ""].filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// Update the body text of an already-indexed message.
    static func indexBody(_ body: String, messageID: String, accountID: String, in db: Database) throws {
        try db.execute(
            sql: "UPDATE \(tableName) SET body = ? WHERE accountID = ? AND messageID = ?",
            arguments: [body, accountID, messageID]
        )
    }

    /// Turn what someone typed into an FTS5 MATCH expression.
    ///
    /// Each word is quoted, so punctuation in an address or a subject can't be read
    /// as query syntax, and prefix-matched, so results narrow as they keep typing
    /// rather than appearing only once a word is finished. Words are ANDed: more
    /// typing means fewer hits, which is what a search box should do. A word that
    /// starts a word of a name in `names` also matches mail from or to that
    /// name's address, so a person is found by the name shown for them as well as
    /// by the name their mail claims, which the index holds.
    ///
    /// This is where search stops being a substring match. `LIKE '%udge%'` found
    /// "budget"; a term index matches whole words and the starts of words, so
    /// "budge" finds it and "udget" no longer does. Terms with nothing alphanumeric
    /// in them are dropped, since they tokenize to nothing and FTS5 rejects an
    /// empty prefix. Returns nil when nothing searchable is left.
    static func matchExpression(for query: String, names: [(address: String, name: String)] = []) -> String? {
        let terms = query
            .split(whereSeparator: \.isWhitespace)
            .filter { $0.contains(where: { $0.isLetter || $0.isNumber }) }
            .map(String.init)
        guard !terms.isEmpty else { return nil }
        return terms.map { term in
            let typed = "\(quoted(term))*"
            var addresses: [String] = []
            for named in names where startsAWord(of: named.name, with: term) && !addresses.contains(named.address) {
                addresses.append(named.address)
            }
            guard !addresses.isEmpty else { return typed }
            let people = addresses.map { "{sender participants} : \(quoted($0))" }
            return "(" + ([typed] + people).joined(separator: " OR ") + ")"
        }
        .joined(separator: " AND ")
    }

    private static func quoted(_ text: String) -> String {
        "\"\(text.replacingOccurrences(of: "\"", with: "\"\""))\""
    }

    private static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }

    static func startsAWord(of name: String, with term: String) -> Bool {
        let typed = words(term)
        let held = words(name)
        guard let last = typed.last, held.count >= typed.count else { return false }
        return (0...(held.count - typed.count)).contains { start in
            zip(typed.dropLast(), held[start...]).allSatisfy { $0 == $1 }
                && held[start + typed.count - 1].hasPrefix(last)
        }
    }
}

// MARK: - Store

/// The mail store. Thread-safe; wraps a GRDB database and exposes an async API.
public final class MailStore: @unchecked Sendable {
    /// The database. A `DatabasePool` on disk and a `DatabaseQueue` in memory, so
    /// the type is the protocol both satisfy.
    private let database: any DatabaseWriter

    /// Open (or create) a store. Pass a file path for the app's persistent
    /// database, or omit it for an in-memory store (tests, previews).
    ///
    /// The on-disk store is a pool, which means WAL: readers no longer queue behind
    /// the writer. A `DatabaseQueue` serializes everything through one connection,
    /// so opening a conversation or typing a search while a sync was writing waited
    /// on that whole write — a rethread and a prune — before it could read a row.
    /// It also matters that two connections exist: the background refresh opens its
    /// own store against the same file, and WAL is what lets those two coexist
    /// rather than collide. The busy timeout covers the moment they overlap, at
    /// backgrounding, when both could want the writer.
    public init(path: String? = nil) throws {
        if let path {
            var configuration = Configuration()
            configuration.busyMode = .timeout(5)
            database = try DatabasePool(path: path, configuration: configuration)
        } else {
            // An in-memory database has no file for a second connection to open, so
            // there is nothing for a pool to do; a queue is the only option.
            database = try DatabaseQueue()
        }
        try Self.migrator.migrate(database)
    }

    // MARK: Writes

    public func upsert(_ account: Account) async throws {
        try await database.write { db in
            try db.execute(
                sql: """
                    INSERT INTO account
                        (id, emailAddress, displayName, imapHost, imapPort, smtpHost, smtpPort, username, label, color)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(id) DO UPDATE SET
                        emailAddress = excluded.emailAddress,
                        displayName = excluded.displayName,
                        imapHost = excluded.imapHost,
                        imapPort = excluded.imapPort,
                        smtpHost = excluded.smtpHost,
                        smtpPort = excluded.smtpPort,
                        username = excluded.username
                    """,
                arguments: [
                    account.id, account.emailAddress, account.displayName, account.imapHost, account.imapPort,
                    account.smtpHost, account.smtpPort, account.username, account.label, account.color.rawValue,
                ]
            )
        }
    }

    public func setAppearance(label: String?, color: AccountColor, accountID: String) async throws {
        try await database.write { db in
            try db.execute(
                sql: "UPDATE account SET label = ?, color = ? WHERE id = ?",
                arguments: [label, color.rawValue, accountID]
            )
        }
    }

    public func setAliases(_ aliases: [String], accountID: String) async throws {
        let json = String(decoding: try JSONEncoder().encode(aliases), as: UTF8.self)
        try await database.write { db in
            try db.execute(sql: "UPDATE account SET aliases = ? WHERE id = ?", arguments: [json, accountID])
        }
    }

    /// Every persisted account, in the order they were added, for restoring the
    /// sessions on launch.
    public func accounts() async throws -> [Account] {
        try await database.read { db in try Account.order(Column.rowID).fetchAll(db) }
    }

    /// Every folder discovered for an account, for the mailbox switcher. Returns
    /// the cached rows only; an unvisited folder is still listed (folder discovery
    /// upserts every name) even before its messages are synced. Names sort
    /// alphabetically here; role-based ordering ("Inbox" first) is the UI's job.
    public func mailboxes(accountID: String) async throws -> [Mailbox] {
        try await database.read { db in
            try MailboxRow
                .filter(Column("accountID") == accountID)
                .order(Column("name"))
                .fetchAll(db)
                .map(\.mailbox)
        }
    }

    /// Wipe the whole store back to an empty, migrated state. Used on sign-out,
    /// where the privacy posture calls for leaving no cached mail behind.
    public func eraseAll() async throws {
        try await database.erase()
        try Self.migrator.migrate(database)
    }

    public func eraseAccount(_ accountID: String) async throws {
        try await database.write { db in
            for table in ["message", "thread", "mailbox", "syncState", "pinnedThread", "threadAlert", "blockedSender", "inviteRebuild", "sentCopySearch"] {
                try db.execute(sql: "DELETE FROM \(table) WHERE accountID = ?", arguments: [accountID])
            }
            try db.execute(sql: "DELETE FROM account WHERE id = ?", arguments: [accountID])
        }
        try await database.writeWithoutTransaction { db in
            try db.execute(sql: "VACUUM")
        }
    }

    public func upsert(_ mailbox: Mailbox) async throws {
        try await database.write { db in
            var row = MailboxRow(mailbox)
            if let stored = try MailboxRow.fetchOne(db, key: ["accountID": mailbox.accountID, "name": mailbox.name]) {
                row.role = row.role ?? stored.role
                row.hierarchyDelimiter = row.hierarchyDelimiter ?? stored.hierarchyDelimiter
            }
            try row.save(db)
        }
    }

    public func pruneMailboxes(accountID: String, keeping names: Set<String>) async throws {
        try await database.write { db in
            _ = try MailboxRow
                .filter(Column("accountID") == accountID && !names.contains(Column("name")))
                .deleteAll(db)
        }
    }

    /// Insert or update the given messages. Existing rows (matched by id) are
    /// refreshed, so re-fetching the same mail is idempotent. A re-synced header
    /// carries no body, so a body already cached for that message (its text, its
    /// `hasHTML` flag, and its attachments, all set together when the body was
    /// fetched) is preserved rather than reset.
    ///
    /// Copies of one message share one row, whose content is the Sent copy's
    /// when there is one (zirbe-desktop's CONVERSATIONS.md); another folder's
    /// copy only files the row, and never gives it a list.
    public func save(_ messages: [Message], accountID: String, mailboxName: String) async throws {
        try await database.write { db in
            // Read the schema once, not once per message.
            let headerColumns = try MessageRow.headerColumns(in: db)
            let sent = try Self.mailboxName(role: .sent, in: db, accountID: accountID)
            let toSent = mailboxName == sent
            for message in messages {
                var row = MessageRow(message, accountID: accountID, mailboxName: mailboxName)
                guard let held = try HeldRow.fetchOne(
                    db,
                    sql: "SELECT mailboxName, uid, sentUID, date, invite IS NULL AS inviteMissing FROM message WHERE accountID = ? AND id = ?",
                    arguments: [accountID, row.id]
                ) else {
                    row.date = row.date ?? Date()
                    try row.save(db)
                    try SearchIndex.index(row, in: db)
                    continue
                }
                row.date = row.date ?? held.date ?? Date()
                let heldSent = held.mailboxName == sent
                if toSent, !heldSent {
                    row.sentUID = row.uid ?? 0
                    let takesOver = held.sentUID == nil || row.bodyText != nil
                    let content = takesOver ? Array(MessageRow.bodyColumns) + ["media", "invite"] : []
                    let fillsInvite = !takesOver && held.inviteMissing && row.invite != nil
                    let columns = headerColumns.filter { !MessageRow.filingColumns.contains($0) }
                        + ["sentUID"] + content + (fillsInvite ? ["invite"] : [])
                    try row.update(db, columns: columns)
                    if takesOver {
                        try SearchIndex.index(row, in: db)
                    } else {
                        try MessageRow.mergeMedia(row.media, id: row.id, accountID: accountID, in: db)
                        try SearchIndex.indexHeaders(row, in: db)
                        if fillsInvite { try SearchIndex.indexInvite(row, in: db) }
                    }
                } else if !toSent, heldSent || held.sentUID != nil {
                    row.sentUID = heldSent ? held.uid ?? 0 : held.sentUID
                    try row.update(db, columns: MessageRow.filingColumns + ["sentUID"])
                } else if row.bodyText == nil {
                    // A synced envelope carries headers and no body. When the row is
                    // already cached, write just the header columns: the body, its
                    // derived preview, and its attachments stay as they are, untouched
                    // rather than read out and written straight back. That read was a
                    // whole row per message per sync, decoding the KB-scale bodyText of
                    // every conversation already opened only to hand it back unchanged.
                    let fillsInvite = held.inviteMissing && row.invite != nil
                    try row.update(db, columns: fillsInvite ? headerColumns + ["invite"] : headerColumns)
                    try MessageRow.mergeMedia(row.media, id: row.id, accountID: accountID, in: db)
                    try SearchIndex.indexHeaders(row, in: db)
                    if fillsInvite { try SearchIndex.indexInvite(row, in: db) }
                } else {
                    try row.save(db)
                    try SearchIndex.index(row, in: db)
                }
            }
        }
    }

    /// The ids among `ids` whose junk tokens have not been read yet.
    public func messageIDsLackingJunkTokens(_ ids: [String], accountID: String) async throws -> Set<String> {
        try await database.read { db in
            var lacking: Set<String> = []
            for start in stride(from: 0, to: ids.count, by: 200) {
                let batch = Array(ids[start..<min(start + 200, ids.count)])
                lacking.formUnion(try String.fetchAll(db, sql: """
                    SELECT id FROM message
                    WHERE accountID = ? AND junkTokens IS NULL AND id IN (\(databaseQuestionMarks(count: batch.count)))
                    """, arguments: StatementArguments([accountID] + batch)))
            }
            return lacking
        }
    }

    /// Record whether each message's HTML body was found laid out as designed mail.
    public func setDesigned(_ verdicts: [String: Bool], accountID: String) async throws {
        guard !verdicts.isEmpty else { return }
        try await database.write { db in
            for (id, designed) in verdicts {
                try db.execute(sql: "UPDATE message SET designed = ? WHERE accountID = ? AND id = ?", arguments: [designed, accountID, id])
            }
            try Self.refreshTextMessage(ofThreadsHolding: Array(verdicts.keys), accountID: accountID, in: db)
        }
    }

    /// The inbox messages whose design is still to be judged, newest first, up to `limit`.
    /// Those with no HTML body are settled here, and list mail is left out.
    public func designedToJudge(accountID: String, limit: Int) async throws -> [(id: String, uid: UInt32, from: String?)] {
        try await database.write { db in
            try db.execute(sql: """
                UPDATE message SET designed = 0
                WHERE accountID = ? AND designed IS NULL AND kinds IS NOT NULL
                    AND NOT EXISTS (SELECT 1 FROM json_each(message.kinds) WHERE value = 'formattedText')
                """, arguments: [accountID])
            return try Row.fetchAll(db, sql: """
                SELECT id, uid, fromAddress FROM message
                WHERE accountID = ? AND mailboxName = ? AND designed IS NULL AND uid IS NOT NULL AND listMail = 0
                    AND NOT EXISTS (SELECT 1 FROM json_each(message.kinds) WHERE value = 'newsletters')
                ORDER BY date DESC LIMIT ?
                """, arguments: [accountID, Self.inboxMailbox, limit]).map { row in
                (id: row["id"], uid: UInt32(truncatingIfNeeded: row["uid"] as Int64), from: row["fromAddress"])
            }
        }
    }

    private static func refreshTextMessage(ofThreadsHolding ids: [String], accountID: String, in db: Database) throws {
        for start in stride(from: 0, to: ids.count, by: 200) {
            let batch = Array(ids[start..<min(start + 200, ids.count)])
            try db.execute(sql: """
                UPDATE thread SET hasTextMessage = \(holdsTextMessage)
                WHERE accountID = ? AND id IN (
                    SELECT threadID FROM message WHERE accountID = ? AND id IN (\(databaseQuestionMarks(count: batch.count))))
                """, arguments: StatementArguments([accountID, accountID] + batch))
        }
    }

    public func setJunkTokens(_ tokens: [String: [String]], accountID: String) async throws {
        guard !tokens.isEmpty else { return }
        try await database.write { db in
            for (id, words) in tokens {
                try db.execute(
                    sql: "UPDATE message SET junkTokens = ? WHERE accountID = ? AND id = ?",
                    arguments: [try String(data: JSONEncoder().encode(words), encoding: .utf8), accountID, id]
                )
            }
        }
    }

    /// The server-backed messages of the given threads, with the tokens they hold.
    public func junkSamples(threadIDs: [String], accountID: String) async throws -> [Message] {
        guard !threadIDs.isEmpty else { return [] }
        return try await database.read { db in
            try MessageRow
                .filter(Column("accountID") == accountID && threadIDs.contains(Column("threadID")) && Column("uid") != nil)
                .fetchAll(db)
                .map(\.message)
        }
    }

    public func isJunkTrained(accountID: String) async throws -> Bool {
        try await database.read { db in
            try Bool.fetchOne(db, sql: "SELECT junkTrained FROM account WHERE id = ?", arguments: [accountID]) ?? false
        }
    }

    public func setJunkTrained(_ trained: Bool, accountID: String) async throws {
        try await database.write { db in
            try db.execute(sql: "UPDATE account SET junkTrained = ? WHERE id = ?", arguments: [trained, accountID])
        }
    }

    public func clearJunkTrained() async throws {
        try await database.write { db in
            try db.execute(sql: "UPDATE account SET junkTrained = 0")
        }
    }

    /// The ids among `ids` whose message is filed in `mailboxName`.
    public func messageIDs(_ ids: [String], filedIn mailboxName: String, accountID: String) async throws -> Set<String> {
        guard !ids.isEmpty else { return [] }
        return try await database.read { db in
            try String.fetchSet(
                db,
                MessageRow
                    .select(Column("id"))
                    .filter(Column("accountID") == accountID && Column("mailboxName") == mailboxName && ids.contains(Column("id")))
            )
        }
    }

    /// Prune the cached messages for one mailbox down to what the server still
    /// holds: delete every row in (accountID, mailboxName) whose UID is not in
    /// `keepingUIDs`. Rows with no UID are left alone (a locally-composed Sent
    /// copy has none and is not the server's to delete), and the prune is scoped
    /// to the one mailbox so syncing INBOX never touches Sent. Returns the number
    /// of rows deleted. A pruned Sent leaves the rows filed elsewhere whose Sent
    /// copy is gone to their own folder's copy. Call `rethread` after, so threads
    /// emptied by the prune drop out of the inbox.
    @discardableResult
    public func pruneMessages(accountID: String, mailboxName: String, keepingUIDs: Set<Int64>) async throws -> Int {
        try await database.write { db in
            if try Self.mailboxName(role: .sent, in: db, accountID: accountID) == mailboxName {
                try Self.releaseSentCopies(accountID: accountID, keeping: keepingUIDs, in: db)
            }
            // Read only id + uid to decide what's stale, so a prune (every sync)
            // never decodes bodyText or the JSON blobs of rows it's just testing.
            // The keep-set can be large, so the membership test stays in Swift;
            // only the small stale set is bound into the delete.
            let candidates = try Row.fetchAll(
                db,
                sql: "SELECT id, uid FROM message WHERE accountID = ? AND mailboxName = ? AND uid IS NOT NULL",
                arguments: [accountID, mailboxName]
            )
            let staleIDs = candidates.compactMap { row -> String? in
                keepingUIDs.contains(row["uid"] as Int64) ? nil : row["id"]
            }
            guard !staleIDs.isEmpty else { return 0 }
            try Self.drop(MessageRow.filter(Column("accountID") == accountID && staleIDs.contains(Column("id"))), accountID: accountID, in: db)
            return staleIDs.count
        }
    }

    /// Drop every cached message in one mailbox. Used when the server's
    /// UIDVALIDITY changes, which invalidates every UID we hold for it, so the
    /// cache must be rebuilt from scratch rather than reconciled.
    public func clearMessages(accountID: String, mailboxName: String) async throws {
        try await database.write { db in
            if try Self.mailboxName(role: .sent, in: db, accountID: accountID) == mailboxName {
                try Self.releaseSentCopies(accountID: accountID, keeping: [], in: db)
            }
            try Self.drop(MessageRow.filter(Column("accountID") == accountID && Column("mailboxName") == mailboxName), accountID: accountID, in: db)
        }
    }

    /// Deletes the rows, except that a row holding a Sent copy is filed in Sent
    /// by that copy, which the server still has.
    private static func drop(_ rows: QueryInterfaceRequest<MessageRow>, accountID: String, in db: Database) throws {
        guard let sent = try mailboxName(role: .sent, in: db, accountID: accountID) else {
            try rows.deleteAll(db)
            return
        }
        try rows.filter(Column("sentUID") == nil).deleteAll(db)
        let kept = try rows.select(Column("id"), as: String.self).fetchAll(db)
        guard !kept.isEmpty else { return }
        try db.execute(
            sql: """
                UPDATE message SET mailboxName = ?, uid = NULLIF(sentUID, 0), sentUID = NULL
                WHERE accountID = ? AND id IN (\(databaseQuestionMarks(count: kept.count)))
                """,
            arguments: StatementArguments([sent, accountID] + kept)
        )
    }

    /// Hands each row whose Sent copy is gone back to the copy it is filed by:
    /// its body is fetched again and its headers are owed a reread.
    private static func releaseSentCopies(accountID: String, keeping: Set<Int64>, in db: Database) throws {
        let released = try Row.fetchAll(
            db,
            sql: "SELECT id, sentUID FROM message WHERE accountID = ? AND sentUID > 0",
            arguments: [accountID]
        ).compactMap { row -> String? in keeping.contains(row["sentUID"] as Int64) ? nil : row["id"] }
        for id in released {
            try db.execute(sql: """
                UPDATE message SET sentUID = NULL, listMail = NULL, bodyText = NULL, hasHTML = 0,
                    attachments = '[]', snippet = NULL, transcript = NULL
                WHERE accountID = ? AND id = ?
                """, arguments: [accountID, id])
            try SearchIndex.indexBody("", messageID: id, accountID: accountID, in: db)
        }
    }

    /// The server references (UID and mailbox) of the given threads' messages that
    /// have a UID, so the sync can mark or move them on the server, each with its
    /// local id so the sync can drop exactly the rows the server acted on. A
    /// locally-composed copy with no UID is omitted; it has nothing to act on
    /// server-side.
    public func messageRefs(threadIDs: [String], accountID: String) async throws -> [(id: String, uid: UInt32, mailbox: String, threadID: String)] {
        guard !threadIDs.isEmpty else { return [] }
        return try await database.read { db in
            try Row.fetchAll(db, sql: """
                SELECT id, uid, mailboxName, threadID FROM message
                WHERE accountID = ? AND threadID IN (\(databaseQuestionMarks(count: threadIDs.count))) AND uid IS NOT NULL
                """, arguments: StatementArguments([accountID] + threadIDs))
                .map { (id: $0["id"], uid: UInt32(truncatingIfNeeded: $0["uid"] as Int64), mailbox: $0["mailboxName"], threadID: $0["threadID"]) }
        }
    }

    /// Each thread's newest message, by date, from someone other than
    /// `account`, reactions aside: the one Mark Unread marks.
    public func newestFromOthers(
        threadIDs: [String],
        accountID: String,
        account: TrustAccount
    ) async throws -> [(id: String, uid: UInt32?, mailbox: String)] {
        guard !threadIDs.isEmpty else { return [] }
        typealias Message = (id: String, uid: UInt32?, mailbox: String, thread: String?, from: String?, date: Date)
        let messages: [Message] = try await database.read { db in
            try Row.fetchAll(db, sql: """
                SELECT id, uid, mailboxName, threadID, fromAddress, date FROM message
                WHERE accountID = ? AND threadID IN (\(databaseQuestionMarks(count: threadIDs.count))) AND reaction IS NULL
                """, arguments: StatementArguments([accountID] + threadIDs))
                .map { row in
                    (id: row["id"], uid: (row["uid"] as Int64?).map { UInt32(truncatingIfNeeded: $0) }, mailbox: row["mailboxName"],
                     thread: row["threadID"], from: row["fromAddress"], date: row["date"] ?? .distantPast)
                }
        }
        var newest: [String: Message] = [:]
        for message in messages {
            guard let from = message.from, !account.owns(from), let thread = message.thread else { continue }
            if let known = newest[thread], known.date >= message.date { continue }
            newest[thread] = message
        }
        return newest.values.map { (id: $0.id, uid: $0.uid, mailbox: $0.mailbox) }
    }

    /// Set or clear the `\Seen` flag on every message in the given threads,
    /// locally. The caller rethreads after, so each thread's unread state (derived
    /// from its messages) updates. The server is told separately by the sync.
    public func setSeen(_ seen: Bool, threadIDs: [String], accountID: String) async throws {
        try await setFlag(.seen, seen, threadIDs: threadIDs, accountID: accountID)
    }

    /// Set or clear `\Seen` on the given messages alone, by message id, so a
    /// conversation can be read message by message as each comes into view.
    public func setSeen(_ seen: Bool, messageIDs: [String], accountID: String) async throws {
        guard !messageIDs.isEmpty else { return }
        try await database.write { db in
            let rows = try MessageRow
                .filter(Column("accountID") == accountID && messageIDs.contains(Column("id")))
                .fetchAll(db)
            for var row in rows {
                var flags = Set(row.flags)
                if seen { flags.insert(.seen) } else { flags.remove(.seen) }
                row.flags = Array(flags)
                try row.save(db)
            }
        }
    }

    /// Set or clear the `\Flagged` flag on every message in the given threads,
    /// locally, mirroring `setSeen`.
    public func setFlagged(_ flagged: Bool, threadIDs: [String], accountID: String) async throws {
        try await setFlag(.flagged, flagged, threadIDs: threadIDs, accountID: accountID)
    }

    private func setFlag(_ flag: Flag, _ on: Bool, threadIDs: [String], accountID: String) async throws {
        guard !threadIDs.isEmpty else { return }
        try await database.write { db in
            let rows = try MessageRow
                .filter(Column("accountID") == accountID && threadIDs.contains(Column("threadID")))
                .fetchAll(db)
            for var row in rows {
                var flags = Set(row.flags)
                if on { flags.insert(flag) } else { flags.remove(flag) }
                row.flags = Array(flags)
                try row.save(db)
            }
        }
    }

    /// Pin or unpin a conversation. Purely local, keyed by thread id within the
    /// account: a row present means pinned. The reads sort pinned threads to the
    /// top. Survives a rethread (which the thread rows don't), since this table is
    /// keyed by the stable thread id rather than rebuilt from messages.
    public func setPinned(_ pinned: Bool, threadID: String, accountID: String) async throws {
        try await database.write { db in
            if pinned {
                try db.execute(
                    sql: "INSERT OR IGNORE INTO pinnedThread (accountID, threadID) VALUES (?, ?)",
                    arguments: [accountID, threadID]
                )
            } else {
                try db.execute(
                    sql: "DELETE FROM pinnedThread WHERE accountID = ? AND threadID = ?",
                    arguments: [accountID, threadID]
                )
            }
        }
    }

    /// Set a conversation's notification override. Local app state keyed by thread
    /// id within the account, kept the way a pin is: `.default` is the absence of a
    /// row, so setting it deletes the row.
    public func setAlert(_ alert: ConversationAlert, threadID: String, accountID: String) async throws {
        try await database.write { db in
            if alert == .default {
                try db.execute(
                    sql: "DELETE FROM threadAlert WHERE accountID = ? AND threadID = ?",
                    arguments: [accountID, threadID]
                )
            } else {
                try db.execute(
                    sql: "INSERT OR REPLACE INTO threadAlert (accountID, threadID, alert) VALUES (?, ?, ?)",
                    arguments: [accountID, threadID, alert.rawValue]
                )
            }
        }
    }

    /// Delete every message in the given threads, locally, except the messages in
    /// `keeping`. Used when
    /// conversations are trashed or moved: after the server move, the local copies
    /// go too. The caller rethreads after, which drops the now-empty threads from
    /// the list.
    public func deleteThreads(threadIDs: [String], keeping: [String] = [], accountID: String) async throws {
        guard !threadIDs.isEmpty else { return }
        try await database.write { db in
            let rows = MessageRow.filter(
                Column("accountID") == accountID && threadIDs.contains(Column("threadID")) && !keeping.contains(Column("id"))
            )
            try Self.drop(rows, accountID: accountID, in: db)
        }
    }

    /// Delete specific messages by id, locally. Used after the sync moves a
    /// blocked sender's INBOX mail to Junk on the server: the local copies go
    /// too, so blocked mail leaves the inbox. The caller rethreads after.
    public func deleteMessages(ids: [String], accountID: String) async throws {
        guard !ids.isEmpty else { return }
        try await database.write { db in
            try Self.drop(MessageRow.filter(Column("accountID") == accountID && ids.contains(Column("id"))), accountID: accountID, in: db)
        }
    }

    /// Block or unblock a sender for an account: a row present means the address
    /// is blocked. Purely local app state, keyed by the normalized (lowercased)
    /// address within the account. The sync consults it to auto-junk that
    /// sender's INBOX mail. Survives a rethread, since it hangs off the address
    /// rather than a message or thread row.
    public func setBlocked(_ blocked: Bool, address: String, accountID: String) async throws {
        let normalized = address.lowercased()
        try await database.write { db in
            if blocked {
                try db.execute(
                    sql: "INSERT OR IGNORE INTO blockedSender (accountID, address) VALUES (?, ?)",
                    arguments: [accountID, normalized]
                )
            } else {
                try db.execute(
                    sql: "DELETE FROM blockedSender WHERE accountID = ? AND address = ?",
                    arguments: [accountID, normalized]
                )
            }
        }
    }

    /// The blocked sender addresses for an account, normalized and sorted, for
    /// the management list. Empty when nothing is blocked.
    public func blockedSenders(accountID: String) async throws -> [String] {
        try await database.read { db in
            try String.fetchAll(
                db,
                sql: "SELECT address FROM blockedSender WHERE accountID = ? ORDER BY address",
                arguments: [accountID]
            )
        }
    }

    /// The server references (id and UID) of the account's INBOX messages whose
    /// sender is blocked, so the sync can move them to Junk and then drop the
    /// local copies. Address matching is case-insensitive, mirroring how the
    /// blocklist is stored normalized. A locally-composed copy with no UID is
    /// omitted; it has nothing to act on server-side.
    public func blockedInboxRefs(accountID: String) async throws -> [(id: String, uid: UInt32)] {
        try await database.read { db in
            let blocked = try String.fetchAll(
                db,
                sql: "SELECT address FROM blockedSender WHERE accountID = ?",
                arguments: [accountID]
            )
            guard !blocked.isEmpty else { return [] }
            // Filter to blocked senders in SQL and read only id + uid, so the INBOX
            // isn't fully decoded every sync just to find a handful of blocked
            // rows. Addresses are stored normalized, so a lowercased column match
            // is exact; the blocklist is small, so the IN list is well within
            // SQLite's parameter limit.
            let placeholders = databaseQuestionMarks(count: blocked.count)
            let rows = try Row.fetchAll(db, sql: """
                SELECT id, uid FROM message
                WHERE accountID = ? AND mailboxName = ? AND uid IS NOT NULL
                  AND LOWER(fromAddress) IN (\(placeholders))
                """, arguments: StatementArguments([accountID, Self.inboxMailbox] + blocked))
            return rows.map { (id: $0["id"], uid: UInt32(truncatingIfNeeded: $0["uid"] as Int64)) }
        }
    }

    /// The UID-validity last recorded for a mailbox, or nil if none is stored yet
    /// (a mailbox never synced). Compared against the server's current value to
    /// decide whether the cache can be reconciled or must be rebuilt.
    public func uidValidity(accountID: String, mailboxName: String) async throws -> Int64? {
        try await database.read { db in
            try Int64.fetchOne(
                db,
                sql: "SELECT uidValidity FROM mailbox WHERE accountID = ? AND name = ?",
                arguments: [accountID, mailboxName]
            )
        }
    }

    /// Record the server's current UID-validity for a mailbox. The mailbox row
    /// must already exist (sync upserts it first); this only stamps the value,
    /// rather than going through `upsert(Mailbox)`, because the domain `Mailbox`
    /// type intentionally carries no IMAP bookkeeping.
    public func setUIDValidity(_ validity: Int64, accountID: String, mailboxName: String) async throws {
        try await database.write { db in
            try db.execute(
                sql: "UPDATE mailbox SET uidValidity = ? WHERE accountID = ? AND name = ?",
                arguments: [validity, accountID, mailboxName]
            )
        }
    }

    /// Advance the new-mail notification high-water mark to the highest INBOX UID
    /// now cached, marking everything up to it as "already known". Called after
    /// every sync the user is present for (a foreground refresh or the IDLE watch)
    /// and after the background poll has read its new arrivals, so a later poll
    /// only notifies for UIDs above this. Seeds to the current top on the first
    /// sync, so a freshly connected account doesn't notify for its whole inbox.
    public func markNotificationWatermark(accountID: String) async throws {
        try await database.write { db in
            let maxUID = try Int64.fetchOne(
                db,
                sql: "SELECT MAX(uid) FROM message WHERE accountID = ? AND mailboxName = ?",
                arguments: [accountID, Self.inboxMailbox]
            ) ?? 0
            try Self.setNotificationWatermark(maxUID, accountID: accountID, in: db)
        }
    }

    public func markNotificationWatermark(accountID: String, at uid: Int64) async throws {
        try await database.write { db in
            try Self.setNotificationWatermark(uid, accountID: accountID, in: db)
        }
    }

    private static func setNotificationWatermark(_ uid: Int64, accountID: String, in db: Database) throws {
        try db.execute(sql: """
            INSERT INTO syncState (accountID, lastNotifiedUID) VALUES (?, ?)
            ON CONFLICT(accountID) DO UPDATE SET lastNotifiedUID = excluded.lastNotifiedUID
            """, arguments: [accountID, uid])
    }


    /// Persist fetched bodies, keyed by message id: the display text, whether an
    /// HTML version exists, and the user-facing attachments. Used by the lazy-body
    /// path when a conversation is opened, so the bodies are cached and the next
    /// open is offline. Attachments are stored as JSON in the same row, matching
    /// how `MessageRow` reads them back.
    public func storeBodies(_ bodiesByMessageID: [String: (text: String, hasHTML: Bool, attachments: [MessageAttachment])], accountID: String) async throws {
        try await storeBodies(
            bodiesByMessageID.mapValues { FetchedBody(text: $0.text, hasHTML: $0.hasHTML, attachments: $0.attachments) },
            accountID: accountID
        )
    }

    /// Persist fetched bodies, keyed by message id. The invitation, when the
    /// message carries one, is stored beside the text as JSON; an invite with no
    /// text takes its preview and its search text from the invitation.
    @discardableResult
    public func storeBodies(_ bodiesByMessageID: [String: FetchedBody], accountID: String) async throws -> Bool {
        guard !bodiesByMessageID.isEmpty else { return false }
        // The record's own encoders, so a column reads back through `MessageRow`
        // the way it was written: GRDB's JSON keeps dates as milliseconds since 1970.
        let attachmentsEncoder = MessageRow.databaseJSONEncoder(for: "attachments")
        let inviteEncoder = MessageRow.databaseJSONEncoder(for: "invite")
        return try await database.write { db in
            let ids = Array(bodiesByMessageID.keys)
            var transcripts: [String: String] = [:]
            var holdingInvites: Set<String> = []
            for row in try Row.fetchAll(
                db,
                MessageRow
                    .select(Column("id"), Column("transcript"), Column("invite") != nil)
                    .filter(Column("accountID") == accountID && ids.contains(Column("id")))
            ) {
                transcripts[row["id"]] = row["transcript"]
                if row[2] as Bool { holdingInvites.insert(row["id"]) }
            }
            var storedNewInvite = false
            for (id, body) in bodiesByMessageID {
                let attachmentsJSON = String(decoding: try attachmentsEncoder.encode(body.attachments), as: UTF8.self)
                let inviteJSON = try body.invite.map { String(decoding: try inviteEncoder.encode($0), as: UTF8.self) }
                let transcript = transcripts[id]
                let snippet = MessageRow.preview(of: body.text)
                    ?? transcript.flatMap(MessageRow.preview(of:))
                try db.execute(
                    sql: "UPDATE message SET bodyText = ?, hasHTML = ?, attachments = ?, snippet = COALESCE(?, snippet), invite = COALESCE(?, invite), designed = COALESCE(?, designed) WHERE accountID = ? AND id = ?",
                    arguments: [body.text, body.hasHTML, attachmentsJSON, snippet, inviteJSON, body.designed, accountID, id]
                )
                if body.invite != nil, !holdingInvites.contains(id), db.changesCount > 0 { storedNewInvite = true }
                try MessageRow.mergeMedia(
                    MessageMedia(mimeTypes: body.attachments.map(\.mimeType)).rawValue,
                    id: id, accountID: accountID, in: db
                )
                let searchable = SearchIndex.bodyText(body.text, invite: body.invite, transcript: transcript)
                try SearchIndex.indexBody(searchable, messageID: id, accountID: accountID, in: db)
            }
            try Self.refreshTextMessage(ofThreadsHolding: ids, accountID: accountID, in: db)
            return storedNewInvite
        }
    }

    public func heldCalendars(accountID: String, mailboxName: String) async throws -> [UInt32: String] {
        try await database.read { db in
            var calendars: [UInt32: String] = [:]
            let sent = try Self.mailboxName(role: .sent, in: db, accountID: accountID) == mailboxName
            for row in try Row.fetchAll(db, sql: """
                SELECT uid, ics FROM (
                    SELECT CASE WHEN mailboxName = ? THEN uid ELSE sentUID END AS uid,
                        CASE WHEN json_valid(invite) THEN json_extract(invite, '$.ics') END AS ics
                    FROM message WHERE accountID = ? AND invite IS NOT NULL
                        AND ((mailboxName = ? AND uid IS NOT NULL) OR (? AND sentUID > 0))
                ) WHERE typeof(ics) = 'text' AND ics != ''
                """, arguments: [mailboxName, accountID, mailboxName, sent]) {
                calendars[UInt32(truncatingIfNeeded: row["uid"] as Int64)] = row["ics"]
            }
            return calendars
        }
    }

    public func invitesToRebuild(accountID: String) async throws -> [(id: String, uid: UInt32, mailbox: String)] {
        try await database.write { db in
            try db.execute(sql: """
                DELETE FROM inviteRebuild WHERE accountID = ? AND NOT EXISTS (
                    SELECT 1 FROM message
                    WHERE message.accountID = inviteRebuild.accountID AND message.id = inviteRebuild.id
                      AND message.invite IS NULL AND message.uid IS NOT NULL
                      AND EXISTS (
                          SELECT 1 FROM mailbox
                          WHERE mailbox.accountID = message.accountID AND mailbox.name = message.mailboxName
                      )
                )
                """, arguments: [accountID])
            let sent = try Self.mailboxName(role: .sent, in: db, accountID: accountID)
            return try Row.fetchAll(db, sql: """
                SELECT message.id, message.uid, message.sentUID, message.mailboxName FROM message
                JOIN inviteRebuild ON inviteRebuild.accountID = message.accountID AND inviteRebuild.id = message.id
                WHERE message.accountID = ?
                """, arguments: [accountID])
                .compactMap { row in
                    Self.contentRef(row, sent: sent).map { (id: row["id"], uid: $0.uid, mailbox: $0.mailbox) }
                }
        }
    }

    /// The rows whose Sent copy is still to be looked for: messages from one of
    /// the account's addresses, filed outside Sent with no Sent copy, newest
    /// first. Rows that no longer qualify leave the search.
    public func sentCopiesToSeek(accountID: String) async throws -> [(id: String, messageID: String)] {
        try await database.write { db in
            let sent = try Self.mailboxName(role: .sent, in: db, accountID: accountID)
            let own = try Account.fetchOne(db, key: accountID)?.trustAccount ?? .nobody
            var seek: [(id: String, messageID: String)] = []
            var settled: [String] = []
            for row in try Row.fetchAll(db, sql: """
                SELECT sentCopySearch.id, message.messageID, message.fromAddress, message.mailboxName, message.sentUID
                FROM sentCopySearch LEFT JOIN message
                    ON message.accountID = sentCopySearch.accountID AND message.id = sentCopySearch.id
                WHERE sentCopySearch.accountID = ?
                ORDER BY message.date DESC
                """, arguments: [accountID]) {
                let id: String = row["id"]
                let from: String? = row["fromAddress"]
                if let messageID = row["messageID"] as String?, !messageID.isEmpty,
                   row["mailboxName"] as String? != sent, row["sentUID"] as Int64? == nil,
                   let from, own.owns(from) {
                    seek.append((id: id, messageID: messageID))
                } else {
                    settled.append(id)
                }
            }
            try Self.sentCopiesSought(settled, accountID: accountID, in: db)
            return seek
        }
    }

    public func sentCopiesSought(_ ids: [String], accountID: String) async throws {
        try await database.write { db in
            try Self.sentCopiesSought(ids, accountID: accountID, in: db)
        }
    }

    private static func sentCopiesSought(_ ids: [String], accountID: String, in db: Database) throws {
        guard !ids.isEmpty else { return }
        try db.execute(
            sql: "DELETE FROM sentCopySearch WHERE accountID = ? AND id IN (\(databaseQuestionMarks(count: ids.count)))",
            arguments: StatementArguments([accountID] + ids)
        )
    }

    public func invitesRebuilt(_ ids: [String], accountID: String) async throws {
        guard !ids.isEmpty else { return }
        try await database.write { db in
            try db.execute(
                sql: "DELETE FROM inviteRebuild WHERE accountID = ? AND id IN (\(databaseQuestionMarks(count: ids.count)))",
                arguments: StatementArguments([accountID] + ids)
            )
        }
    }

    @discardableResult
    public func storeTranscript(_ transcript: String, messageID id: String, accountID: String) async throws -> Bool {
        try await database.write { db in
            guard let row = try MessageRow.fetchOne(db, key: MessageRow.key(id: id, accountID: accountID)) else { return false }
            let snippet = row.snippet ?? MessageRow.preview(of: transcript)
            try db.execute(
                sql: "UPDATE message SET transcript = ?, snippet = ? WHERE accountID = ? AND id = ?",
                arguments: [transcript, snippet, accountID, id]
            )
            let searchable = SearchIndex.bodyText(row.bodyText, invite: row.invite, transcript: transcript)
            try SearchIndex.indexBody(searchable, messageID: id, accountID: accountID, in: db)
            return snippet != row.snippet
        }
    }

    /// The thread a message currently belongs to, or nil if unknown. Used after
    /// a rethread merged invitations by UID, so a conversation opened under one
    /// id can be found under the id it moved to.
    public func threadID(ofMessage id: String, accountID: String) async throws -> String? {
        try await database.read { db in
            try String.fetchOne(
                db,
                sql: "SELECT threadID FROM message WHERE accountID = ? AND id = ?",
                arguments: [accountID, id]
            )
        }
    }

    /// Point each named message's thread row at the preview now stored on it.
    ///
    /// The sync's body backfill fetches exactly one message per thread — that
    /// thread's newest chat message, the one the inbox row previews — so once its
    /// body and preview are stored, the snippet is the only thing on the thread row
    /// that has gone stale. Setting it directly saves the second full rethread the
    /// sync used to run: a rebuild of every thread in the account to move one
    /// column on a handful of rows. Nothing else the backfill writes reaches a
    /// thread row, so nothing else needs recomputing.
    public func refreshThreadSnippets(fromLatestMessages ids: [String], accountID: String) async throws {
        guard !ids.isEmpty else { return }
        try await database.write { db in
            for id in ids {
                try db.execute(
                    sql: """
                        UPDATE thread
                        SET snippet = COALESCE((SELECT snippet FROM message WHERE accountID = :acct AND id = :id), snippet)
                        WHERE accountID = :acct
                          AND id = (SELECT threadID FROM message WHERE accountID = :acct AND id = :id)
                        """,
                    arguments: ["id": id, "acct": accountID]
                )
            }
        }
    }

    /// The server reference (UID and mailbox) of one message, for the lazy Web
    /// View fetch. Nil when the message is unknown or has no UID (a purely local
    /// copy, which has no server-side HTML to open).
    public func messageRef(id: String, accountID: String) async throws -> (uid: UInt32, mailbox: String)? {
        try await database.read { db in
            guard let row = try MessageRow.fetchOne(db, key: MessageRow.key(id: id, accountID: accountID)),
                  let uid = row.uid else { return nil }
            return (uid: UInt32(truncatingIfNeeded: uid), mailbox: row.mailboxName)
        }
    }

    /// The server copy a message's content comes from; nil for a local copy.
    public func contentRef(id: String, accountID: String) async throws -> (uid: UInt32, mailbox: String)? {
        try await database.read { db in
            guard let row = try Row.fetchOne(
                db,
                sql: "SELECT mailboxName, uid, sentUID FROM message WHERE accountID = ? AND id = ?",
                arguments: [accountID, id]
            ) else { return nil }
            return Self.contentRef(row, sent: try Self.mailboxName(role: .sent, in: db, accountID: accountID))
        }
    }

    private static func contentRef(_ row: Row, sent: String?) -> (uid: UInt32, mailbox: String)? {
        if let sent, let sentUID = row["sentUID"] as Int64?, sentUID > 0 {
            return (uid: UInt32(truncatingIfNeeded: sentUID), mailbox: sent)
        }
        guard let uid = row["uid"] as Int64? else { return nil }
        return (uid: UInt32(truncatingIfNeeded: uid), mailbox: row["mailboxName"])
    }

    /// The addresses the user knows, lowercased, kept with the mail so every
    /// `rethread`, from launch or a sync, groups by the last set applied. No list
    /// can claim one as its posting address.
    public func setPeople(_ people: Set<String>) async throws {
        try await database.write { db in
            try db.execute(sql: "DELETE FROM knownPerson")
            for address in people {
                try db.execute(sql: "INSERT INTO knownPerson (address) VALUES (?)", arguments: [address])
            }
        }
    }

    public func knownPeople() async throws -> Set<String> {
        try await database.read { db in try Self.knownPeople(in: db) }
    }

    private static func knownPeople(in db: Database) throws -> Set<String> {
        Set(try String.fetchAll(db, sql: "SELECT address FROM knownPerson"))
    }

    /// Recompute the conversation grouping for an account from all its stored
    /// messages and persist the result: rewrite the thread rows and stamp each
    /// message with its thread id. A full recompute is correct (a new message
    /// can bridge two previously separate threads) and fast at this scale.
    public func rethread(accountID: String) async throws {
        try await database.write { db in
            let people = try Self.knownPeople(in: db)
            // Headers and stored previews only. A rethread never needs a body: the
            // threading pass reads the RFC 5322 headers, a thread row reads flags,
            // participants, and dates, and the preview was already derived when the
            // body was stored. Reading and re-parsing every body here is what a
            // rethread used to spend most of its time on, three times per sync, for
            // an answer that hadn't changed.
            let rows = try ThreadingProbe.fetchAll(
                db,
                sql: "SELECT \(ThreadingProbe.columns) FROM message WHERE accountID = ?",
                arguments: [accountID]
            )
            let account = try Account.fetchOne(db, key: accountID)
            let threads = Threader.thread(
                rows.map(\.message),
                sentMailbox: try Self.mailboxName(role: .sent, in: db, accountID: accountID),
                account: account?.trustAccount ?? .nobody,
                people: people
            )
            var snippetByMessage: [String: String] = [:]
            for row in rows where row.snippet != nil { snippetByMessage[row.id] = row.snippet }

            try ThreadRow.filter(Column("accountID") == accountID).deleteAll(db)

            var threadByMessage: [String: String] = [:]
            for thread in threads {
                let snippet = ThreadRow.snippetSource(of: thread).flatMap { source in
                    snippetByMessage[source.id] ?? MeetingCards.line(
                        for: source,
                        title: MeetingCards.title(of: source, in: thread.messages),
                        mine: source.from.map { account?.owns($0.address) ?? false } ?? true,
                        names: Trust(lists: TrustLists(), book: [], accounts: [])
                    )
                }
                try ThreadRow(thread, accountID: accountID, snippet: snippet).insert(db)
                for message in thread.messages { threadByMessage[message.id] = thread.id }
            }
            // A thread's id is its root Message-ID, which changes when a late-
            // arriving earlier ancestor re-roots the tree. Track the old→new id of
            // each re-rooted thread (a changed row still carries its prior thread id
            // here) so local-only state keyed by thread id can be moved with it.
            var oldToNew: [String: String] = [:]
            let threadIDs = Set(threads.map(\.id))
            for row in rows where row.threadID != threadByMessage[row.id] {
                let newID = threadByMessage[row.id]
                try db.execute(
                    sql: "UPDATE message SET threadID = ? WHERE accountID = ? AND id = ?",
                    arguments: [newID, accountID, row.id]
                )
                if let old = row.threadID, let newID, !threadIDs.contains(old) { oldToNew[old] = newID }
            }
            // Follow pins and alerts across the re-root, so a conversation keeps
            // them instead of silently dropping out of the pinned group or losing
            // its override. Nothing else is keyed by thread id (read/flag/reaction
            // ride on message rows).
            try Self.moveThreadState(across: oldToNew, in: db, accountID: accountID)
        }
    }

    public func mailboxName(role: MailboxRole, accountID: String) async throws -> String? {
        try await database.read { db in try Self.mailboxName(role: role, in: db, accountID: accountID) }
    }

    private static func mailboxName(role: MailboxRole, in db: Database, accountID: String) throws -> String? {
        try String.fetchOne(
            db,
            sql: "SELECT name FROM mailbox WHERE accountID = ? AND role = ? ORDER BY name",
            arguments: [accountID, role.rawValue]
        )
    }

    /// Rewrite `pinnedThread` and `threadAlert` rows whose thread id changed in a
    /// rethread, moving each row from the old id to the new one. When a row is
    /// already at the new id it is kept and the old one dropped. A no-op when
    /// nothing re-rooted.
    private static func moveThreadState(across oldToNew: [String: String], in db: Database, accountID: String) throws {
        for table in ["pinnedThread", "threadAlert"] {
            for (old, new) in oldToNew.sorted(by: { $0.key < $1.key }) where new != old {
                try db.execute(
                    sql: "UPDATE OR IGNORE \(table) SET threadID = ? WHERE accountID = ? AND threadID = ?",
                    arguments: [new, accountID, old]
                )
                try db.execute(
                    sql: "DELETE FROM \(table) WHERE accountID = ? AND threadID = ?",
                    arguments: [accountID, old]
                )
            }
        }
    }

    // MARK: Outbox

    /// Keep a reply whose send failed, so its Retry survives a relaunch and the
    /// next sync can try it again. Keyed by its Message-ID, so holding it twice
    /// replaces the earlier copy.
    public func holdForRetry(_ draft: OutgoingDraft, accountID: String) async throws {
        let data = try JSONEncoder().encode(draft)
        try await database.write { db in
            try db.execute(
                sql: "INSERT OR REPLACE INTO outbox (accountID, messageID, draft) VALUES (?, ?, ?)",
                arguments: [accountID, draft.messageID, data]
            )
        }
    }

    /// Drop a held reply once it has gone.
    public func releaseFromRetry(messageID: String, accountID: String) async throws {
        try await database.write { db in
            try db.execute(
                sql: "DELETE FROM outbox WHERE accountID = ? AND messageID = ?",
                arguments: [accountID, messageID]
            )
        }
    }

    /// The replies held for retry, oldest first.
    public func heldForRetry(accountID: String) async throws -> [OutgoingDraft] {
        try await database.read { db in
            try Data.fetchAll(db, sql: "SELECT draft FROM outbox WHERE accountID = ?", arguments: [accountID])
                .compactMap { try? JSONDecoder().decode(OutgoingDraft.self, from: $0) }
                .sorted { $0.date < $1.date }
        }
    }

    // MARK: Sent copies owed

    /// Keep a sent message until its copy is saved in the server's Sent folder,
    /// so the next sync can save it if this attempt does not. Keyed by its
    /// Message-ID.
    public func holdForSent(_ draft: OutgoingDraft, accountID: String) async throws {
        let data = try JSONEncoder().encode(draft)
        try await database.write { db in
            try db.execute(
                sql: "INSERT OR REPLACE INTO owedToSent (accountID, messageID, draft) VALUES (?, ?, ?)",
                arguments: [accountID, draft.messageID, data]
            )
        }
    }

    /// Drop a sent message once its copy is in the Sent folder.
    public func releaseFromSent(messageID: String, accountID: String) async throws {
        try await database.write { db in
            try db.execute(
                sql: "DELETE FROM owedToSent WHERE accountID = ? AND messageID = ?",
                arguments: [accountID, messageID]
            )
        }
    }

    /// The sent messages whose copy the Sent folder does not hold yet, oldest first.
    public func heldForSent(accountID: String) async throws -> [OutgoingDraft] {
        try await database.read { db in
            try Data.fetchAll(db, sql: "SELECT draft FROM owedToSent WHERE accountID = ?", arguments: [accountID])
                .compactMap { try? JSONDecoder().decode(OutgoingDraft.self, from: $0) }
                .sorted { $0.date < $1.date }
        }
    }

    // MARK: Reads

    /// The inbox: thread summaries for an account, pinned conversations first and
    /// the rest by most recent activity.
    public func threadSummaries(accountID: String) async throws -> [ThreadSummary] {
        try await database.read { db in
            let rows = try ThreadRow.filter(Column("accountID") == accountID).fetchAll(db)
            return try Self.ordered(rows, stateIn: db, accountID: accountID)
        }
    }

    /// One folder's view: the thread summaries of every conversation that has a
    /// message filed in `mailboxName`, most recent activity first. Threading stays
    /// on, so a conversation that spans folders (a reply you sent now also living
    /// in Sent) appears in each folder it touches, carrying its whole thread. The
    /// inbox home view passes `INBOX` here, so it shows every INBOX conversation
    /// (the Messages-style list) without pulling in junk-only or sent-only threads.
    public func threadSummaries(accountID: String, mailboxName: String) async throws -> [ThreadSummary] {
        try await database.read { db in
            let threadIDs = try String.fetchSet(db, sql: """
                SELECT DISTINCT threadID FROM message
                WHERE accountID = ? AND mailboxName = ? AND threadID IS NOT NULL
                """, arguments: [accountID, mailboxName])
            guard !threadIDs.isEmpty else { return [] }
            let rows = try ThreadRow
                .filter(Column("accountID") == accountID && threadIDs.contains(Column("id")))
                .fetchAll(db)
            return try Self.ordered(rows, stateIn: db, accountID: accountID)
        }
    }

    /// Turn thread rows into summaries carrying their pin and alert, and sort
    /// pinned conversations to the top, each group by most recent activity.
    /// Shared by the inbox and per-folder reads so both order the same way.
    /// Search results keep recency order, so they use `summaries(of:stateIn:accountID:)`.
    private static func ordered(_ rows: [ThreadRow], stateIn db: Database, accountID: String) throws -> [ThreadSummary] {
        try summaries(of: rows, stateIn: db, accountID: accountID)
            .sorted { lhs, rhs in
                if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
                return (lhs.lastActivity ?? .distantPast) > (rhs.lastActivity ?? .distantPast)
            }
    }

    /// Thread rows as summaries, in row order, with each one's pin from the
    /// `pinnedThread` table and alert from `threadAlert`.
    private static func summaries(of rows: [ThreadRow], stateIn db: Database, accountID: String) throws -> [ThreadSummary] {
        let pinned = try String.fetchSet(
            db,
            sql: "SELECT threadID FROM pinnedThread WHERE accountID = ?",
            arguments: [accountID]
        )
        let alerts = try Self.alerts(in: db, accountID: accountID)
        let signatures = try Self.threadSignatures(in: db, accountID: accountID)
        let unread = try Self.unreadByThread(in: db, accountID: accountID)
        return rows.map { row in
            var summary = row.summary
            summary.isPinned = pinned.contains(row.id)
            summary.alert = alerts[row.id] ?? .default
            summary.signature = signatures[row.id]
            summary.unreadCount = unread[row.id] ?? 0
            return summary
        }
    }

    private static func unreadByThread(in db: Database, accountID: String) throws -> [String: Int] {
        var counts: [String: Int] = [:]
        let rows = try Row.fetchCursor(db, sql: """
            SELECT threadID, COUNT(*) FROM message
            WHERE accountID = ? AND threadID IS NOT NULL AND reaction IS NULL
            AND NOT EXISTS (SELECT 1 FROM json_each(message.flags) WHERE json_extract(value, '$.seen') IS NOT NULL)
            GROUP BY threadID
            """, arguments: [accountID])
        while let row = try rows.next() {
            counts[row[0]] = row[1]
        }
        return counts
    }

    public func threadSignatures(accountID: String) async throws -> [String: ThreadSignature] {
        try await database.read { db in try Self.threadSignatures(in: db, accountID: accountID) }
    }

    private static func threadSignatures(in db: Database, accountID: String) throws -> [String: ThreadSignature] {
        var signatures: [String: ThreadSignature] = [:]
        let rows = try Row.fetchCursor(db, sql: """
            SELECT threadID, COUNT(*), MAX(rowid), id FROM message
            WHERE accountID = ? AND threadID IS NOT NULL GROUP BY threadID
            """, arguments: [accountID])
        while let row = try rows.next() {
            signatures[row[0]] = ThreadSignature(count: row[1], newestRow: row[2], newestID: row[3])
        }
        return signatures
    }

    /// The account's conversation overrides by thread id. A stored value this
    /// build does not know reads as `.default`.
    private static func alerts(in db: Database, accountID: String) throws -> [String: ConversationAlert] {
        var alerts: [String: ConversationAlert] = [:]
        let rows = try Row.fetchAll(
            db,
            sql: "SELECT threadID, alert FROM threadAlert WHERE accountID = ?",
            arguments: [accountID]
        )
        for row in rows {
            let raw: String = row["alert"]
            alerts[row["threadID"]] = ConversationAlert(rawValue: raw) ?? .default
        }
        return alerts
    }

    /// The unread message count of each folder, keyed by mailbox name, for the
    /// folder switcher's badges. Counted from the local cache (a message is unread
    /// when it lacks `\Seen`), so it reflects only what has been synced: an
    /// unvisited folder has no cached messages and so reports no count. This is the
    /// deliberate stand-in for a per-folder STATUS round trip, which the lazy-sync
    /// model avoids; a folder's count becomes exact once it has been opened once.
    public func unreadCounts(accountID: String) async throws -> [String: Int] {
        try await database.read { db in
            // Only the two columns the count needs, so the full row — the KB-scale
            // `bodyText` and the JSON participant/attachment blobs — is never
            // decoded. This runs after every sync, every IDLE tick, and every
            // mutation, so keeping the read narrow matters. Reactions are excluded
            // in SQL so they never bold a folder; unseen is decided from the small
            // flags JSON rather than a fragile `LIKE`.
            let rows = try UnreadProbe.fetchAll(
                db,
                sql: "SELECT mailboxName, flags FROM message WHERE accountID = ? AND reaction IS NULL",
                arguments: [accountID]
            )
            var counts: [String: Int] = [:]
            for row in rows where !row.flags.contains(.seen) {
                counts[row.mailboxName, default: 0] += 1
            }
            return counts
        }
    }

    /// The INBOX arrivals not yet surfaced as a notification: unseen messages with
    /// a server UID above the stored high-water mark, oldest first. The background
    /// poll reads these, posts for them, then advances the mark
    /// (`markNotificationWatermark`). Scoped to INBOX and to unseen mail, so a
    /// message already read elsewhere, or one re-fetched below the mark, never
    /// re-notifies. Empty when nothing new has landed since the last sync.
    public func unnotifiedInboxArrivals(accountID: String) async throws -> [NewMailItem] {
        try await database.read { db in
            let watermark = try Int64.fetchOne(
                db,
                sql: "SELECT lastNotifiedUID FROM syncState WHERE accountID = ?",
                arguments: [accountID]
            ) ?? 0
            return try Self.unreadInbox(in: db, accountID: accountID, above: watermark)
        }
    }

    /// Every unseen INBOX message held for the account, oldest first, in the
    /// shape the notification rules judge, for the app badge (zirbe-desktop's
    /// CONVERSATIONS.md § Notifications). A withdrawn reaction is left out.
    public func unreadInboxItems(accountID: String) async throws -> [NewMailItem] {
        try await database.read { db in
            try Self.unreadInbox(in: db, accountID: accountID, above: 0)
        }
    }

    private static func unreadInbox(in db: Database, accountID: String, above watermark: Int64) throws -> [NewMailItem] {
        let alerts = try alerts(in: db, accountID: accountID)
        let address = try Account.fetchOne(db, key: accountID)?.emailAddress
        return try ArrivalProbe.fetchAll(
            db,
            sql: """
                SELECT threadID, fromName, fromAddress, subject, kinds, reaction, flags FROM message
                WHERE accountID = ? AND mailboxName = ? AND uid > ?
                AND (reaction IS NULL OR (reaction != '' AND inReplyTo IN
                    (SELECT messageID FROM message WHERE accountID = ? AND messageID IS NOT NULL)))
                ORDER BY uid
                """,
            arguments: [accountID, inboxMailbox, watermark, accountID]
        )
        .filter { !$0.flags.contains(.seen) }
        .map { row in
            NewMailItem(
                accountID: accountID,
                accountAddress: address,
                threadID: row.threadID,
                senderName: row.fromName,
                senderAddress: row.fromAddress,
                subject: row.subject,
                kinds: row.arrivalKinds,
                alert: row.threadID.flatMap { alerts[$0] } ?? .default,
                reaction: row.reaction
            )
        }
    }

    /// Conversations matching a free-text query, most recent activity first.
    /// Local-only over the store, so it is instant and works offline.
    ///
    /// A thread matches when any of its messages matches every word of `query` —
    /// in its subject, its sender (the name it claims, the name `names` shows
    /// for its address, or the address), its recipients, or its cached body
    /// text. Matching is case- and diacritic-insensitive, and each word matches
    /// from the start, so "budge" finds "budget" while a search resumed mid-word
    /// does not. Subject and participants are always searchable; body text
    /// only once it has been fetched (it caches when a conversation is opened, and
    /// each thread's newest message is backfilled for the inbox preview), so body
    /// matches are best-effort over what has been downloaded. A query with no
    /// letters or digits in it returns nothing.
    public func searchThreads(accountID: String, query: String, names: [(address: String, name: String)] = []) async throws -> [ThreadSummary] {
        guard let match = SearchIndex.matchExpression(for: query, names: names) else { return [] }
        return try await database.read { db in
            // The index finds the matching messages; the join carries them to their
            // threads and scopes the result to this account. Results stay ordered by
            // recency rather than by relevance, the way the inbox is.
            let threadIDs = try String.fetchSet(db, sql: """
                SELECT DISTINCT m.threadID
                FROM \(SearchIndex.tableName) s
                JOIN message m ON m.accountID = s.accountID AND m.id = s.messageID
                WHERE \(SearchIndex.tableName) MATCH :match
                  AND s.accountID = :acct
                  AND m.threadID IS NOT NULL
                """, arguments: ["match": match, "acct": accountID])
            return try Self.summaries(threadIDs: threadIDs, accountID: accountID, db)
        }
    }

    public func threadSummaries(containingMessages messageIDs: [String], accountID: String) async throws -> [ThreadSummary] {
        try await database.read { db in
            let threadIDs = try String.fetchSet(db, MessageRow
                .select(Column("threadID"))
                .filter(Column("accountID") == accountID && messageIDs.contains(Column("id")) && Column("threadID") != nil))
            return try Self.summaries(threadIDs: threadIDs, accountID: accountID, db)
        }
    }

    private static func summaries(threadIDs: Set<String>, accountID: String, _ db: Database) throws -> [ThreadSummary] {
        guard !threadIDs.isEmpty else { return [] }
        let rows = try ThreadRow
            .filter(Column("accountID") == accountID && threadIDs.contains(Column("id")))
            .order(Column("lastActivity").desc)
            .fetchAll(db)
        return try summaries(of: rows, stateIn: db, accountID: accountID)
    }


    /// Messages in a thread that still need a body fetched: those with no cached
    /// body and a known server UID. Returns the row id (to cache the fetched
    /// text under), the UID to fetch, and the mailbox to select. An empty result
    /// means the conversation is fully cached and can be shown offline.
    public func messagesNeedingBodies(threadID: String, accountID: String) async throws -> [(id: String, uid: UInt32, mailbox: String)] {
        try await database.read { db in
            let context = try String.fetchOne(
                db,
                sql: "SELECT contextMessageID FROM thread WHERE accountID = ? AND id = ?",
                arguments: [accountID, threadID]
            )
            let sent = try Self.mailboxName(role: .sent, in: db, accountID: accountID)
            return try Row.fetchAll(db, sql: """
                SELECT id, mailboxName, uid, sentUID FROM message
                WHERE accountID = ? AND (threadID = ? OR id = ?) AND bodyText IS NULL
                """, arguments: [accountID, threadID, context])
                .compactMap { row in
                    Self.contentRef(row, sent: sent).map { (id: row["id"], uid: $0.uid, mailbox: $0.mailbox) }
                }
        }
    }

    /// The latest message of each thread that still lacks a cached body but has a
    /// server UID, so a sync can fetch just those to fill the inbox preview
    /// snippets. At most one row per thread (the most recent), keeping the extra
    /// fetch proportional to the thread count rather than the message count, and
    /// skipping threads whose newest message is already cached.
    public func latestMessagesNeedingBodies(accountID: String) async throws -> [(id: String, uid: UInt32, mailbox: String)] {
        try await database.read { db in
            // Only the columns needed to pick each thread's newest chat message and
            // see whether its body is cached, so this per-sync scan never decodes
            // the bodyText or JSON blobs of every message. `bodyText IS NULL` comes
            // back as the needs-body flag. Reactions are excluded so the "latest"
            // is the newest chat message (the inbox preview), never a tapback.
            let sent = try Self.mailboxName(role: .sent, in: db, accountID: accountID)
            let rows = try Row.fetchAll(db, sql: """
                SELECT id, uid, sentUID, mailboxName, date, threadID, (bodyText IS NULL) AS needsBody
                FROM message
                WHERE accountID = ? AND threadID IS NOT NULL AND reaction IS NULL
                """, arguments: [accountID])
            return Dictionary(grouping: rows, by: { $0["threadID"] as String })
                .compactMap { _, group -> (id: String, uid: UInt32, mailbox: String)? in
                    guard let latest = group.max(by: {
                        (($0["date"] as Date?) ?? .distantPast) < (($1["date"] as Date?) ?? .distantPast)
                    }) else { return nil }
                    guard (latest["needsBody"] as Int) != 0, let ref = Self.contentRef(latest, sent: sent) else { return nil }
                    return (id: latest["id"], uid: ref.uid, mailbox: ref.mailbox)
                }
        }
    }

    /// Every conversation as the trust rules read it, grouped as the last rethread
    /// grouped them.
    public func trustFacts(accountID: String, tokensFor threadIDs: Set<String>? = nil) async throws -> [TrustConversation] {
        try await database.read { db in
            guard let account = try Account.fetchOne(db, key: accountID) else { return [] }
            let sent = try Self.mailboxName(role: .sent, in: db, accountID: accountID)
            let drafts = try Self.mailboxName(role: .drafts, in: db, accountID: accountID)
            var messages: [TrustMessage] = []
            var orders: [(Double, Int, String, Int64, String)] = []
            var invited: [Bool] = []
            var byRow: [Int64: Int] = [:]
            var byID: [String: Int] = [:]
            var byThread: [String: [Int]] = [:]
            let rows = try Row.fetchCursor(db, sql: TrustRead.messages, arguments: [accountID])
            while let row = try rows.next() {
                let index = messages.count
                let id: String = row[1]
                let mailboxName: String = row[13]
                let dated = row[7] as Date?
                let date = dated?.timeIntervalSince1970 ?? 0
                let listID: String? = row[9]
                let arrived = (row[18] as Date?)?.timeIntervalSince1970
                messages.append(TrustMessage(
                    id: (row[3] as String?)?.isEmpty == false ? id : nil,
                    rowID: id,
                    from: (row[5] as String?).map { Self.trustPerson($0, name: row[6]) },
                    subject: row[4] ?? "",
                    date: date,
                    isReaction: row[8],
                    isListMail: (row[17] as Bool?) ?? (listID != nil || row[12] as Bool),
                    mailingList: listID.map { TrustMailingList(id: $0, name: row[10] ?? $0, post: row[11]) },
                    inSent: mailboxName == sent || row[14],
                    inDrafts: mailboxName == drafts,
                    account: account.emailAddress,
                    inInbox: mailboxName == Self.inboxMailbox,
                    junkKey: JunkFilter.messageKey(
                        messageID: row[3],
                        from: row[5],
                        unixSeconds: Int(dated?.timeIntervalSince1970 ?? arrived ?? 0),
                        subject: (row[4] as String?)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    ),
                    receipt: (row[19] as String?).flatMap(Receipt.init(rawValue:)),
                    seen: (row[20] as Bool?) ?? false
                ))
                let held = Message.heldOrder(mailboxName: mailboxName, uid: row[2], id: id, sentMailbox: sent)
                orders.append((date, held.0, held.1, held.2, held.3))
                invited.append(row[16])
                byRow[row[0]] = index
                byID[id] = index
                if let thread = row[15] as String? { byThread[thread, default: []].append(index) }
            }
            let people = try Row.fetchCursor(db, sql: TrustRead.people, arguments: [accountID])
            while let row = try people.next() {
                guard let index = byRow[row[0]], let address = row[2] as String?,
                      let field = TrustRead.Field(rawValue: row[1]) else { continue }
                let person = Self.trustPerson(address, name: row[3])
                switch field {
                case .to: messages[index].to.append(person)
                case .cc: messages[index].cc.append(person)
                case .replyTo: messages[index].replyTo.append(person)
                case .organizer: messages[index].invite = TrustInvite(organizer: person, attendees: messages[index].invite?.attendees ?? [])
                case .attendees: messages[index].invite = TrustInvite(organizer: messages[index].invite?.organizer, attendees: (messages[index].invite?.attendees ?? []) + [person])
                }
            }
            for index in messages.indices where invited[index] && messages[index].invite == nil {
                messages[index].invite = TrustInvite()
            }
            let own = account.trustAccount
            var conversations: [TrustConversation] = []
            let threads = try Row.fetchCursor(db, sql: TrustRead.threads, arguments: [accountID])
            while let row = try threads.next() {
                let id: String = row[0]
                if conversations.last?.id != id {
                    let context = (row[1] as String?).flatMap { byID[$0] }
                    let held = (byThread[id] ?? []).sorted { orders[$0] < orders[$1] }
                    conversations.append(TrustConversation(
                        id: id,
                        members: [],
                        messages: ([context].compactMap { $0 } + held).map { messages[$0] },
                        startsWithContext: context != nil
                    ))
                }
                if let address = row[2] as String?, !own.owns(address) {
                    conversations[conversations.count - 1].members.append(Self.trustPerson(address, name: row[3]))
                }
            }
            try Self.loadJunkTokens(into: &conversations, threadIDs: threadIDs, accountID: accountID, in: db)
            return conversations
        }
    }

    private static func loadJunkTokens(
        into conversations: inout [TrustConversation],
        threadIDs: Set<String>?,
        accountID: String,
        in db: Database
    ) throws {
        var judged: [String: (conversation: Int, message: Int)] = [:]
        for (at, conversation) in conversations.enumerated() where threadIDs?.contains(conversation.id) ?? true {
            let first = conversation.startsWithContext ? 1 : 0
            guard let message = conversation.messages.indices.last(where: { index in
                index >= first && conversation.messages[index].inInbox
            }), let rowID = conversation.messages[message].rowID else { continue }
            judged[rowID] = (at, message)
        }
        let decoder = JSONDecoder()
        let ids = Array(judged.keys)
        for start in stride(from: 0, to: ids.count, by: 500) {
            let batch = Array(ids[start..<min(start + 500, ids.count)])
            let rows = try Row.fetchCursor(
                db,
                sql: "SELECT id, junkTokens FROM message WHERE accountID = ? AND junkTokens IS NOT NULL AND id IN (\(databaseQuestionMarks(count: batch.count)))",
                arguments: StatementArguments([accountID] + batch)
            )
            while let row = try rows.next() {
                let id: String = row[0]
                let json: String = row[1]
                guard let place = judged[id], let tokens = try? decoder.decode([String].self, from: Data(json.utf8)) else { continue }
                conversations[place.conversation].messages[place.message].junkTokens = tokens
            }
        }
    }

    private static func trustPerson(_ address: String, name: String?) -> TrustPerson {
        TrustPerson(address: address, name: AddressParser.isEmptyName(name, address: address) ? nil : name)
    }

    /// The server copies of the rows whose headers are owed a reread.
    public func headersToReread(accountID: String) async throws -> [(id: String, uid: UInt32, mailbox: String)] {
        try await database.read { db in
            let sent = try Self.mailboxName(role: .sent, in: db, accountID: accountID)
            return try Row.fetchAll(
                db,
                sql: "SELECT id, mailboxName, uid, sentUID FROM message WHERE accountID = ? AND listMail IS NULL",
                arguments: [accountID]
            ).compactMap { row in
                Self.contentRef(row, sent: sent).map { (id: row["id"], uid: $0.uid, mailbox: $0.mailbox) }
            }
        }
    }

    /// Settles the rows a reread could not reach, judging them by the list
    /// headers they hold.
    public func headersReread(ids: [String], accountID: String) async throws {
        guard !ids.isEmpty else { return }
        try await database.write { db in
            try db.execute(
                sql: """
                    UPDATE message SET listMail = (mailingList IS NOT NULL OR (unsubscribe IS NOT NULL AND unsubscribe != '[]'))
                    WHERE accountID = ? AND listMail IS NULL AND id IN (\(databaseQuestionMarks(count: ids.count)))
                    """,
                arguments: StatementArguments([accountID] + ids)
            )
        }
    }

    /// A full conversation: the thread and its messages, oldest first.
    public func thread(id: String, accountID: String) async throws -> Thread? {
        try await database.read { db in
            guard let row = try ThreadRow.fetchOne(db, key: ["accountID": accountID, "id": id]) else { return nil }
            let sent = try Self.mailboxName(role: .sent, in: db, accountID: accountID)
            let drafts = try Self.mailboxName(role: .drafts, in: db, accountID: accountID)
            let account = try Account.fetchOne(db, key: accountID)
            let filed = { (row: MessageRow) in
                var message = row.message
                message.inSent = row.mailboxName == sent || row.sentUID != nil
                message.inDrafts = row.mailboxName == drafts
                if message.inSent, message.messageID?.isEmpty == false,
                   let from = message.from, account?.owns(from.address) == true {
                    message.mailingList = nil
                }
                return message
            }
            let messages = try MessageRow
                .filter(Column("accountID") == accountID && Column("threadID") == id)
                .fetchAll(db)
                .map(filed)
                .chronological(sentMailbox: sent)
            let context = try row.contextMessageID.flatMap {
                try MessageRow.fetchOne(db, key: MessageRow.key(id: $0, accountID: accountID)).map(filed)
            }
            return Thread(
                id: row.id,
                subject: row.subject,
                messages: messages,
                participants: row.participants,
                lastActivity: row.lastActivity,
                context: context
            )
        }
    }

    // MARK: Schema

    /// The schema. Internal rather than private so a test can migrate a database
    /// to an older version, seed it, and then migrate the rest of the way, which is
    /// the only way to exercise a backfill against rows that predate it.
    static let migrator: DatabaseMigrator = {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.create(table: "account") { t in
                t.primaryKey("id", .text)
                t.column("emailAddress", .text).notNull()
                t.column("displayName", .text)
                t.column("imapHost", .text).notNull()
                t.column("imapPort", .integer).notNull()
                t.column("smtpHost", .text).notNull()
                t.column("smtpPort", .integer).notNull()
                t.column("username", .text).notNull()
            }
            try db.create(table: "mailbox") { t in
                t.column("accountID", .text).notNull()
                t.column("name", .text).notNull()
                t.column("role", .text)
                t.primaryKey(["accountID", "name"])
            }
            try db.create(table: "message") { t in
                t.primaryKey("id", .text)
                t.column("accountID", .text).notNull().indexed()
                t.column("mailboxName", .text).notNull()
                t.column("uid", .integer)
                t.column("messageID", .text)
                t.column("inReplyTo", .text)
                t.column("referenceIDs", .text).notNull()
                t.column("subject", .text)
                t.column("fromAddress", .text)
                t.column("fromName", .text)
                t.column("toParticipants", .text).notNull()
                t.column("date", .datetime)
                t.column("flags", .text).notNull()
                t.column("bodyText", .text)
                t.column("threadID", .text).indexed()
            }
            try db.create(table: "thread") { t in
                t.primaryKey("id", .text)
                t.column("accountID", .text).notNull().indexed()
                t.column("subject", .text).notNull()
                t.column("lastActivity", .datetime)
                t.column("isUnread", .boolean).notNull()
                t.column("messageCount", .integer).notNull()
                t.column("participants", .text).notNull()
            }
        }
        // Cc was added with reply-all (M3): a message now carries its Cc list so a
        // reply can preserve the original To/Cc split. Additive, with an empty-array
        // default so existing synced rows migrate without a re-fetch; a later sync
        // backfills the real Cc as it re-saves each header.
        migrator.registerMigration("v2-cc") { db in
            try db.alter(table: "message") { t in
                t.add(column: "ccParticipants", .text).notNull().defaults(to: "[]")
            }
        }
        // Sync reconciliation (M3+): a mailbox now remembers the server's
        // UIDVALIDITY so a later sync can tell a renumbered mailbox (rebuild the
        // cache) from a reconcilable one (prune deleted UIDs). Nullable: an
        // existing row predates the value and gets it on the next sync.
        migrator.registerMigration("v3-uidvalidity") { db in
            try db.alter(table: "mailbox") { t in
                t.add(column: "uidValidity", .integer)
            }
        }
        // HTML Web View (M3+): a message remembers whether it carries an HTML
        // alternative, so the conversation view can offer to open it as a web
        // page. Set when the body is fetched; defaults false, so a row
        // synced before this (or never opened) reads as plain until its body
        // loads and stamps the real value.
        migrator.registerMigration("v4-hashtml") { db in
            try db.alter(table: "message") { t in
                t.add(column: "hasHTML", .boolean).notNull().defaults(to: false)
            }
        }
        // Inbox preview snippets: a thread now caches a one-line glance of its
        // newest message for the list row. Nullable and recomputed on every
        // rethread (which rewrites the thread rows wholesale), so existing rows
        // get a snippet on the next sync as their latest body is backfilled.
        migrator.registerMigration("v5-thread-snippet") { db in
            try db.alter(table: "thread") { t in
                t.add(column: "snippet", .text)
            }
        }
        // Attachment chips: a message now caches its user-facing attachments
        // (names and MIME types, as JSON) alongside its body, so the conversation
        // bubble can list them. Defaults to an empty array, so a row synced before
        // this (or never opened) reads as no attachments until its body loads and
        // stamps the real list.
        migrator.registerMigration("v6-message-attachments") { db in
            try db.alter(table: "message") { t in
                t.add(column: "attachments", .text).notNull().defaults(to: "[]")
            }
        }
        // Openable attachments: a chip now carries the MIME part id its bytes are
        // fetched by. Chips cached before this carry none and so can't be opened;
        // clear the cached body of any message that has them so the next open
        // re-fetches and re-extracts the attachments with their part ids. Bodies
        // with no attachments are untouched. Pre-release data only.
        migrator.registerMigration("v7-attachment-partid") { db in
            try db.execute(sql: "UPDATE message SET bodyText = NULL, attachments = '[]' WHERE attachments <> '[]'")
        }
        // Attachment extraction was corrected to drop the trailing inline-text
        // segment a multipart/mixed wraps around a file (Apple Mail's inline-
        // attachment layout), which had leaked as a phantom chip. Clear the cached
        // body of any message that has chips so the corrected extraction re-runs on
        // the next open. Same shape as v7; pre-release data only.
        migrator.registerMigration("v8-reextract-attachments") { db in
            try db.execute(sql: "UPDATE message SET bodyText = NULL, attachments = '[]' WHERE attachments <> '[]'")
        }
        // Flag and star (the `\Flagged` triage marker): the thread row now carries
        // its flagged state, derived from its messages, so the inbox list reads it
        // without loading them. Additive with a false default; the next rethread
        // (the thread table is rewritten wholesale) stamps the real value from the
        // messages' flags.
        migrator.registerMigration("v9-thread-flagged") { db in
            try db.alter(table: "thread") { t in
                t.add(column: "isFlagged", .boolean).notNull().defaults(to: false)
            }
        }
        // Local new-mail notifications: a per-account high-water mark of the
        // highest INBOX UID already surfaced (seen in the foreground or notified),
        // so the background poll notifies only for newer arrivals. Wiped with the
        // rest on sign-out, since `eraseAll` re-runs this migrator from empty.
        migrator.registerMigration("v10-sync-state") { db in
            try db.create(table: "syncState") { t in
                t.primaryKey("accountID", .text)
                t.column("lastNotifiedUID", .integer).notNull().defaults(to: 0)
            }
        }
        // Failed-send state: a locally-composed reply whose SMTP send threw is
        // kept in the conversation as an undelivered bubble. Additive with a
        // `sent` default, so every existing row and every server-synced message
        // reads as delivered; only a failed local copy is ever written `failed`.
        migrator.registerMigration("v11-message-send-state") { db in
            try db.alter(table: "message") { t in
                t.add(column: "sendState", .text).notNull().defaults(to: "sent")
            }
        }
        // A folder now remembers the server's hierarchy delimiter so its display
        // name can be flattened to the leaf using the real separator rather than a
        // guess. Nullable: an existing row predates it and gets it on the next
        // folder discovery, until which its name shows whole.
        migrator.registerMigration("v12-mailbox-delimiter") { db in
            try db.alter(table: "mailbox") { t in
                t.add(column: "hierarchyDelimiter", .text)
            }
        }
        // Reactions (tapbacks): a message can be a reaction to another, carrying an
        // emoji rather than a chat body. Nullable, so every existing and every
        // ordinary message reads as not-a-reaction; a reaction's emoji is stamped
        // from its `X-Zirbe-Reaction` header when it syncs, or set on the local
        // copy of one Zirbe sends. Reactions are filtered out of the bubble stream
        // and out of the unread and new-mail counts.
        migrator.registerMigration("v13-message-reaction") { db in
            try db.alter(table: "message") { t in
                t.add(column: "reaction", .text)
            }
        }
        // Pinned conversations: local-only app state, so it can't ride on the
        // thread row (which `rethread` deletes and rebuilds from messages every
        // sync). A row here means the thread is pinned; the reads join it in and
        // sort pinned conversations to the top. Keyed by thread id within an
        // account. Wiped on sign-out, since `eraseAll` re-runs this migrator.
        migrator.registerMigration("v14-pinned-thread") { db in
            try db.create(table: "pinnedThread") { t in
                t.column("accountID", .text).notNull()
                t.column("threadID", .text).notNull()
                t.primaryKey(["accountID", "threadID"])
            }
        }
        // Blocked senders: local-only app state listing addresses whose incoming
        // INBOX mail is auto-moved to Junk during sync. Keyed by the normalized
        // (lowercased) address within an account. Nothing rides on a message or
        // thread row, so it survives the rethread that rebuilds those every sync.
        // Wiped on sign-out, since `eraseAll` re-runs this migrator.
        migrator.registerMigration("v15-blocked-sender") { db in
            try db.create(table: "blockedSender") { t in
                t.column("accountID", .text).notNull()
                t.column("address", .text).notNull()
                t.primaryKey(["accountID", "address"])
            }
        }
        // The message table only had single-column indexes on accountID and
        // threadID. The hot reads are mailbox-scoped within an account
        // (threadSummaries, pruneMessages, blockedInboxRefs) and MAX(uid) per
        // mailbox (the notification watermark), all of which scan under the lone
        // accountID index. This composite covers them: leading accountID +
        // mailboxName narrows to a folder, trailing uid serves the range and MAX.
        migrator.registerMigration("v16-message-mailbox-index") { db in
            try db.create(
                index: "message_on_account_mailbox_uid",
                on: "message",
                columns: ["accountID", "mailboxName", "uid"]
            )
        }
        // The inbox row's one-line preview, derived from the body once here rather
        // than re-derived on every rethread. Backfilled for the bodies already
        // cached, so upgrading doesn't blank the previews of conversations that have
        // been read; header-only rows have no body to derive from and stay nil until
        // one is fetched.
        migrator.registerMigration("v17-message-snippet") { db in
            try db.alter(table: "message") { t in
                t.add(column: "snippet", .text)
            }
            let cached = try Row.fetchAll(
                db,
                sql: "SELECT id, bodyText FROM message WHERE bodyText IS NOT NULL"
            )
            for row in cached {
                guard let body: String = row["bodyText"] else { continue }
                try db.execute(
                    sql: "UPDATE message SET snippet = ? WHERE id = ?",
                    arguments: [MessageRow.preview(of: body), row["id"] as String]
                )
            }
        }
        // The full-text search index. See `SearchIndex` for why it holds its own
        // flattened copy rather than indexing `message` in place. Backfilled from
        // what's already cached so search works immediately after the upgrade
        // rather than only for mail synced afterwards.
        migrator.registerMigration("v18-message-search") { db in
            try db.execute(sql: """
                CREATE VIRTUAL TABLE \(SearchIndex.tableName) USING fts5(
                    messageID UNINDEXED,
                    subject,
                    sender,
                    participants,
                    body,
                    tokenize = 'unicode61 remove_diacritics 2'
                )
                """)
            // Removal rides a trigger: messages leave the cache from several places
            // that delete by predicate and never learn which ids went with it.
            try db.execute(sql: """
                CREATE TRIGGER message_search_delete AFTER DELETE ON message BEGIN
                    DELETE FROM \(SearchIndex.tableName) WHERE messageID = old.id;
                END
                """)

            let decoder = JSONDecoder()
            let rows = try Row.fetchAll(db, sql: """
                SELECT id, subject, fromName, fromAddress, toParticipants, ccParticipants, bodyText
                FROM message
                """)
            for row in rows {
                // Decoded here rather than through `MessageRow` so this migration
                // keeps working when that record's shape moves on.
                func people(_ column: String) -> [Participant] {
                    guard let json: String = row[column], let data = json.data(using: .utf8) else { return [] }
                    return (try? decoder.decode([Participant].self, from: data)) ?? []
                }
                try db.execute(
                    sql: """
                        INSERT INTO \(SearchIndex.tableName) (messageID, subject, sender, participants, body)
                        VALUES (?, ?, ?, ?, ?)
                        """,
                    arguments: [
                        row["id"] as String,
                        row["subject"] as String?,
                        SearchIndex.senderText(name: row["fromName"], address: row["fromAddress"]),
                        SearchIndex.participantText(to: people("toParticipants"), cc: people("ccParticipants")),
                        row["bodyText"] as String?,
                    ]
                )
            }
        }
        // The parsed calendar invitation, JSON, beside the body it came with.
        migrator.registerMigration("v19-message-invite") { db in
            try db.alter(table: "message") { t in
                t.add(column: "invite", .text)
            }
        }
        migrator.registerMigration("v20-account-scoped-keys") { db in
            try db.execute(sql: """
                DROP TRIGGER message_search_delete;

                CREATE VIRTUAL TABLE messageSearch_v20 USING fts5(
                    accountID UNINDEXED,
                    messageID UNINDEXED,
                    subject,
                    sender,
                    participants,
                    body,
                    tokenize = 'unicode61 remove_diacritics 2'
                );
                INSERT INTO messageSearch_v20 (accountID, messageID, subject, sender, participants, body)
                    SELECT m.accountID, s.messageID, s.subject, s.sender, s.participants, s.body
                    FROM messageSearch s JOIN message m ON m.id = s.messageID;
                DROP TABLE messageSearch;
                ALTER TABLE messageSearch_v20 RENAME TO messageSearch;

                CREATE TABLE message_v20 (
                    id TEXT NOT NULL,
                    accountID TEXT NOT NULL,
                    mailboxName TEXT NOT NULL,
                    uid INTEGER,
                    messageID TEXT,
                    inReplyTo TEXT,
                    referenceIDs TEXT NOT NULL,
                    subject TEXT,
                    fromAddress TEXT,
                    fromName TEXT,
                    toParticipants TEXT NOT NULL,
                    date DATETIME,
                    flags TEXT NOT NULL,
                    bodyText TEXT,
                    threadID TEXT,
                    ccParticipants TEXT NOT NULL DEFAULT '[]',
                    hasHTML BOOLEAN NOT NULL DEFAULT 0,
                    attachments TEXT NOT NULL DEFAULT '[]',
                    sendState TEXT NOT NULL DEFAULT 'sent',
                    reaction TEXT,
                    snippet TEXT,
                    invite TEXT,
                    PRIMARY KEY (accountID, id)
                );
                INSERT INTO message_v20 SELECT
                    id, accountID, mailboxName, uid, messageID, inReplyTo, referenceIDs, subject,
                    fromAddress, fromName, toParticipants, date, flags, bodyText, threadID,
                    ccParticipants, hasHTML, attachments, sendState, reaction, snippet, invite
                    FROM message;
                DROP TABLE message;
                ALTER TABLE message_v20 RENAME TO message;
                CREATE INDEX message_on_account_thread ON message (accountID, threadID);
                CREATE INDEX message_on_account_mailbox_uid ON message (accountID, mailboxName, uid);
                CREATE TRIGGER message_search_delete AFTER DELETE ON message BEGIN
                    DELETE FROM messageSearch WHERE accountID = old.accountID AND messageID = old.id;
                END;

                CREATE TABLE thread_v20 (
                    id TEXT NOT NULL,
                    accountID TEXT NOT NULL,
                    subject TEXT NOT NULL,
                    lastActivity DATETIME,
                    isUnread BOOLEAN NOT NULL,
                    messageCount INTEGER NOT NULL,
                    participants TEXT NOT NULL,
                    snippet TEXT,
                    isFlagged BOOLEAN NOT NULL DEFAULT 0,
                    PRIMARY KEY (accountID, id)
                );
                INSERT INTO thread_v20 SELECT
                    id, accountID, subject, lastActivity, isUnread, messageCount, participants, snippet, isFlagged
                    FROM thread;
                DROP TABLE thread;
                ALTER TABLE thread_v20 RENAME TO thread;
                """)
        }
        migrator.registerMigration("v21-account-appearance") { db in
            try db.alter(table: "account") { t in
                t.add(column: "label", .text)
                t.add(column: "color", .text).notNull().defaults(to: AccountColor.blue.rawValue)
            }
        }
        migrator.registerMigration("v22-split-conversations") { db in
            try db.alter(table: "account") { t in
                t.add(column: "aliases", .text).notNull().defaults(to: "[]")
            }
            try db.alter(table: "thread") { t in
                t.add(column: "contextMessageID", .text)
            }
        }
        migrator.registerMigration("v23-message-transcript") { db in
            try db.alter(table: "message") { t in
                t.add(column: "transcript", .text)
            }
        }
        migrator.registerMigration("v24-media") { db in
            try db.alter(table: "message") { t in
                t.add(column: "media", .integer).notNull().defaults(to: 0)
            }
            try db.alter(table: "thread") { t in
                t.add(column: "media", .integer).notNull().defaults(to: 0)
            }
        }
        migrator.registerMigration("v25-media-backfill") { db in
            let decoder = JSONDecoder()
            let cached = try Row.fetchAll(
                db,
                sql: "SELECT accountID, id, attachments FROM message WHERE attachments IS NOT NULL AND attachments != '[]'"
            )
            for row in cached {
                guard let json: String = row["attachments"],
                      let attachments = try? decoder.decode([MessageAttachment].self, from: Data(json.utf8)) else { continue }
                let media = MessageMedia(mimeTypes: attachments.map(\.mimeType)).rawValue
                guard media != 0 else { continue }
                try MessageRow.mergeMedia(media, id: row["id"], accountID: row["accountID"], in: db)
            }
        }
        migrator.registerMigration("v26-invite-dates") { _ in }
        migrator.registerMigration("v27-message-mailing-list") { db in
            // Filled as the sync re-fetches each folder's recent envelopes, whose
            // header update writes every non-body column.
            try db.alter(table: "message") { t in
                t.add(column: "mailingList", .text)
            }
        }
        migrator.registerMigration("v28-message-unsubscribe") { db in
            try db.alter(table: "message") { t in
                t.add(column: "unsubscribe", .text)
            }
        }
        migrator.registerMigration("v29-outbox") { db in
            try db.create(table: "outbox") { t in
                t.column("accountID", .text).notNull()
                t.column("messageID", .text).notNull()
                t.column("draft", .blob).notNull()
                t.primaryKey(["accountID", "messageID"])
            }
        }
        migrator.registerMigration("v30-message-kinds") { db in
            try db.alter(table: "message") { t in
                t.add(column: "kinds", .text)
            }
        }
        // A conversation's notification override (Always Notify or Mute): local app
        // state kept the way a pin is, keyed by thread id within an account, with the
        // ConversationAlert raw value as `alert`. Default is no row.
        migrator.registerMigration("v31-thread-alert") { db in
            try db.create(table: "threadAlert") { t in
                t.column("accountID", .text).notNull()
                t.column("threadID", .text).notNull()
                t.column("alert", .text).notNull()
                t.primaryKey(["accountID", "threadID"])
            }
        }
        migrator.registerMigration("v32-invite-moments") { db in
            try db.create(table: "inviteRebuild", options: .ifNotExists) { t in
                t.column("accountID", .text).notNull()
                t.column("id", .text).notNull()
                t.primaryKey(["accountID", "id"])
            }
            let rows = try Row.fetchAll(db, sql: """
                SELECT accountID, id, bodyText, transcript FROM message
                WHERE snippet IS NOT NULL AND invite IS NOT NULL
                """)
            for row in rows {
                let body: String? = row["bodyText"]
                let transcript: String? = row["transcript"]
                try db.execute(
                    sql: "UPDATE message SET snippet = ? WHERE accountID = ? AND id = ?",
                    arguments: [
                        body.flatMap(MessageRow.preview(of:)) ?? transcript.flatMap(MessageRow.preview(of:)),
                        row["accountID"] as String,
                        row["id"] as String,
                    ]
                )
            }
            try db.execute(sql: "INSERT OR IGNORE INTO inviteRebuild (accountID, id) SELECT accountID, id FROM message WHERE invite IS NOT NULL")
            try db.execute(sql: "UPDATE message SET invite = NULL WHERE invite IS NOT NULL")
        }
        migrator.registerMigration("v33-message-reply-to") { db in
            // Filled as the sync re-fetches each folder's recent envelopes.
            try db.alter(table: "message") { t in
                t.add(column: "replyTo", .text)
            }
        }
        migrator.registerMigration("v34-owed-to-sent") { db in
            try db.create(table: "owedToSent") { t in
                t.column("accountID", .text).notNull()
                t.column("messageID", .text).notNull()
                t.column("draft", .blob).notNull()
                t.primaryKey(["accountID", "messageID"])
            }
        }
        migrator.registerMigration("v35-message-sent-copy") { db in
            try db.alter(table: "message") { t in
                t.add(column: "sentUID", .integer)
            }
        }
        migrator.registerMigration("v36-message-list-headers") { db in
            try db.alter(table: "message") { t in
                t.add(column: "listMail", .boolean)
            }
        }
        migrator.registerMigration("v37-message-dates") { db in
            try db.execute(sql: "UPDATE message SET date = strftime('%Y-%m-%d %H:%M:%f', 'now') WHERE date IS NULL")
        }
        migrator.registerMigration("v38-sent-copy-search") { db in
            try db.create(table: "sentCopySearch") { t in
                t.column("accountID", .text).notNull()
                t.column("id", .text).notNull()
                t.primaryKey(["accountID", "id"])
            }
            try db.execute(sql: """
                INSERT INTO sentCopySearch (accountID, id)
                SELECT accountID, id FROM message
                WHERE sentUID IS NULL AND messageID IS NOT NULL AND messageID != ''
                    AND mailboxName NOT IN (SELECT name FROM mailbox WHERE mailbox.accountID = message.accountID AND role = 'sent')
                """)
        }
        migrator.registerMigration("v39-known-people") { db in
            try db.create(table: "knownPerson") { t in
                t.primaryKey("address", .text)
            }
        }
        migrator.registerMigration("v40-folder-keyed-uids") { db in
            let keyed = "SELECT 'uid:' || mailboxName || ':' || uid FROM message"
            for (table, column, account) in [
                ("messageSearch", "messageID", "accountID"), ("inviteRebuild", "id", "accountID"),
                ("sentCopySearch", "id", "accountID"), ("thread", "contextMessageID", "accountID"),
                ("pinnedThread", "threadID", "accountID"), ("threadAlert", "threadID", "accountID"),
            ] {
                try db.execute(sql: """
                    UPDATE \(table) SET \(column) = (\(keyed)
                        WHERE message.accountID = \(table).\(account) AND message.id = \(table).\(column))
                    WHERE \(column) LIKE 'uid:%' AND EXISTS (SELECT 1 FROM message
                        WHERE message.accountID = \(table).\(account) AND message.id = \(table).\(column) AND uid IS NOT NULL)
                    """)
            }
            // A row two folders' messages shared may hold the other one's body
            // and headers, so its body is fetched again and its headers reread.
            try db.execute(sql: """
                UPDATE message SET id = 'uid:' || mailboxName || ':' || uid, sentUID = NULL,
                    bodyText = NULL, hasHTML = 0, attachments = '[]', snippet = NULL, transcript = NULL,
                    invite = NULL, listMail = NULL, media = 0
                WHERE id LIKE 'uid:%' AND uid IS NOT NULL
                """)
        }
        migrator.registerMigration("v41-junk-filter") { db in
            try db.alter(table: "message") { t in
                t.add(column: "junkTokens", .text)
                t.add(column: "arrived", .datetime)
            }
            try db.alter(table: "account") { t in
                t.add(column: "junkTrained", .boolean).notNull().defaults(to: false)
            }
        }
        migrator.registerMigration("v42-text-messages") { db in
            try db.alter(table: "message") { t in
                t.add(column: "designed", .boolean)
            }
            try db.alter(table: "thread") { t in
                t.add(column: "hasTextMessage", .boolean).notNull().defaults(to: false)
            }
            try db.execute(sql: "UPDATE thread SET hasTextMessage = \(MailStore.holdsTextMessage)")
        }
        migrator.registerMigration("v43-message-receipt") { db in
            try db.alter(table: "message") { t in
                t.add(column: "receipt", .text)
            }
            try db.execute(sql: "UPDATE message SET listMail = NULL")
        }
        return migrator
    }()

    /// The SQL condition, over a `thread` row, that one of its messages is written text
    /// from a person; `Message.isTextMessage` is the same rule on a loaded message.
    private static let holdsTextMessage = """
        EXISTS (
            SELECT 1 FROM message
            WHERE message.accountID = thread.accountID AND message.threadID = thread.id
                AND message.reaction IS NULL AND NOT COALESCE(message.listMail, 0) AND NOT COALESCE(message.designed, 0)
                AND EXISTS (SELECT 1 FROM json_each(message.kinds) WHERE value IN ('plainText', 'formattedText'))
                AND NOT EXISTS (SELECT 1 FROM json_each(message.kinds) WHERE value = 'newsletters')
        )
        """

    /// The privileged folder that is synced on launch, watched over IDLE, and
    /// polled in the background. The notification high-water mark is scoped to it.
    private static let inboxMailbox = "INBOX"
}
