// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)
//
// The mail engine adapter. Wraps SwiftMail's IMAPServer and returns Zirbe-owned
// MailEnvelope values. Intentionally thin: SwiftMail does the protocol work.
//
// The engine keeps a warm, authenticated session: one TLS connection and login
// are reused across operations rather than paid per call. Credentials are held
// in memory only, for the life of the session, so a connection the server drops
// between operations can be transparently restored. Nothing is persisted.

import Foundation
import Klartext
import Logging
import SwiftMail

public enum MailEngineError: Error {
    /// An operation was attempted before `connect(username:password:)`.
    case notConnected
    /// The requested MIME part wasn't found in the message's structure, e.g. the
    /// message changed on the server since its attachments were listed.
    case partNotFound
    /// The part's bytes couldn't be decoded with its transfer encoding.
    case decodeFailed
    /// The server turned the username and password away at login, as opposed to
    /// being unreachable, so the caller can ask for the password again.
    case authenticationRejected
    /// The server turned the login away for a reason other than the password.
    case serverBusy
    /// The server stopped answering partway through connecting or signing in.
    case timedOut
    case mailboxNotFound
}

extension MailEngineError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .authenticationRejected: "The mail server didn't accept that password."
        case .serverBusy: "The mail server isn't taking another connection right now. Try again in a moment."
        case .timedOut: "The mail server stopped answering. Try again in a moment."
        case .notConnected, .partNotFound, .decodeFailed, .mailboxNotFound: nil
        }
    }
}

public actor MailEngine {
    private let server: any IMAPConnection
    private let logger: Logger
    /// The credentials of the current session, in memory only. Set by `connect`,
    /// cleared by `disconnect`; used to restore a dropped connection.
    private var credentials: (username: String, login: MailLogin)?
    /// Whether we hold a live, authenticated session. Reset when the socket dies.
    private var isLoggedIn = false
    /// The resolved Sent mailbox name, cached after the first lookup so saving a
    /// sent copy doesn't re-list the server's special-use mailboxes each time.
    private var sentMailboxName: String?
    /// The resolved Archive mailbox name, cached like `sentMailboxName` so
    /// archiving doesn't re-list the special-use mailboxes on every action.
    private var archiveMailboxName: String?
    /// The resolved Drafts mailbox name, cached like `sentMailboxName` so saving
    /// or replacing a draft doesn't re-list the special-use mailboxes each time.
    private var draftsMailboxName: String?
    /// The dedicated IDLE session watching a mailbox while live refresh is on.
    /// Held so `stopIdle()` can tear it down; nil when not watching.
    private var idleSession: IMAPIdleSession?
    private var copiedAwaitingDelete: [Relocation: (validity: UInt32, uids: Set<UInt32>)] = [:]

    private struct Relocation: Hashable {
        let from: String
        let to: String
    }

    static let signInDeadline: Duration = .seconds(30)

    public init(config: MailServerConfig, logger: Logger = Logger(label: "zirbe.mail")) {
        self.init(
            server: IMAPServer(
                host: config.host,
                port: config.port,
                transportSecurity: Self.transportSecurity(port: config.port)
            ),
            logger: logger
        )
    }

    init(server: any IMAPConnection, logger: Logger = Logger(label: "zirbe.mail")) {
        self.logger = logger
        self.server = server
    }

    /// Require TLS rather than leave it opportunistic. 993 is implicit TLS; every
    /// other port (including 143) upgrades via STARTTLS and we demand it — not
    /// "if available", which a network attacker can strip to plaintext and capture
    /// the app password. This never falls through to a plaintext connection: a
    /// server that can't do TLS fails to connect, which is the safe direction.
    static func transportSecurity(port: Int) -> MailTransportSecurity {
        port == 993 ? .implicitTLS : .startTLS
    }

    /// Establish or reuse an authenticated session with these credentials.
    /// Idempotent: when a live session already exists this returns immediately
    /// without a new connection or login. The login is held in memory only so
    /// a dropped connection can be restored; it is never written to disk.
    public func connect(username: String, login: MailLogin) async throws {
        credentials = (username, login)
        try await ensureSession()
    }

    /// Selects `mailbox` and returns the envelopes of the most recent `limit`
    /// messages, newest last (server order).
    public func fetchRecentEnvelopes(in mailbox: String, limit: Int = 20, calendarsHeld: Set<UInt32> = []) async throws -> [MailEnvelope] {
        try await perform {
            let selection = try await self.server.select(mailbox)
            self.logger.debug("selected \(mailbox): \(selection.messageCount) message(s)")
            guard let identifiers = selection.latest(limit) else { return [] }
            let infos = try await self.server.messageInfos(identifiers)
            return try await self.envelopesReadingParts(infos, calendarsHeld: calendarsHeld)
        }
    }

    /// A mailbox's identity and current contents, for reconciling deletions: the
    /// server's UID-validity and the full set of UIDs it holds right now. The UID
    /// list is cheap (a UID `SEARCH ALL` returns identifiers only, no envelopes),
    /// so comparing it against the cached UIDs to prune mail deleted elsewhere is
    /// affordable even on a large mailbox. A change in `uidValidity` means the
    /// server renumbered the mailbox and every cached UID is stale.
    public func mailboxState(in mailbox: String) async throws -> MailboxState {
        try await perform {
            let selection: Selected
            do {
                selection = try await self.server.select(mailbox)
            } catch {
                if case IMAPError.selectFailed = error { self.forgetResolved(mailbox) }
                throw error
            }
            guard selection.messageCount > 0 else {
                return MailboxState(uidValidity: selection.uidValidity, uids: [])
            }
            let uids = try await self.server.searchUIDs([.all]).map(\.value)
            return MailboxState(uidValidity: selection.uidValidity, uids: Set(uids))
        }
    }

    /// The mailbox's UIDVALIDITY, from selecting it, without listing its UIDs.
    public func uidValidity(in mailbox: String) async throws -> UInt32 {
        try await perform {
            do {
                return try await self.server.select(mailbox).uidValidity
            } catch IMAPError.selectFailed {
                throw MailEngineError.mailboxNotFound
            }
        }
    }

    public func searchEnvelopes(in mailbox: String, text: String, limit: Int) async throws -> [MailEnvelope] {
        try await perform {
            _ = try await self.server.select(mailbox)
            let matches = try await self.server.searchUIDs([.text(text)])
            let newest = matches.sorted { $0.value < $1.value }.suffix(limit)
            guard !newest.isEmpty else { return [] }
            let infos = try await self.server.messageInfos(UIDSet(Array(newest)))
            return try await self.envelopesReadingParts(infos)
        }
    }

    /// Selects `mailbox` and returns the envelopes of the messages with these UIDs
    /// that it still holds.
    public func fetchEnvelopes(in mailbox: String, uids: [UInt32], calendarsHeld: Set<UInt32> = []) async throws -> [MailEnvelope] {
        guard !uids.isEmpty else { return [] }
        return try await perform {
            _ = try await self.server.select(mailbox)
            let infos = try await self.server.messageInfos(UIDSet(uids.map { UID($0) }))
            return try await self.envelopesReadingParts(infos, calendarsHeld: calendarsHeld)
        }
    }

    /// Selects `mailbox` and returns the UIDs of its messages whose Message-ID
    /// is one of `messageIDs`.
    public func searchMessageIDs(in mailbox: String, messageIDs: [String]) async throws -> [UInt32] {
        guard let criteria = Self.messageIDSearch(messageIDs[...]) else { return [] }
        return try await perform {
            do {
                _ = try await self.server.select(mailbox)
            } catch IMAPError.selectFailed {
                throw MailEngineError.mailboxNotFound
            }
            return try await self.server.searchUIDs([criteria]).map(\.value)
        }
    }

    /// One `HEADER Message-ID` key per id, joined by `OR` in a balanced tree so
    /// the nesting grows with the logarithm of the count.
    static func messageIDSearch(_ ids: ArraySlice<String>) -> SearchCriteria? {
        switch ids.count {
        case 0:
            return nil
        case 1:
            return .header("Message-ID", ids[ids.startIndex])
        default:
            let middle = ids.startIndex + ids.count / 2
            guard let left = messageIDSearch(ids[..<middle]), let right = messageIDSearch(ids[middle...]) else { return nil }
            return .or(left, right)
        }
    }

    /// List the server's folders, over the warm session, as Zirbe-owned values
    /// with each folder's special-use role resolved from its RFC 6154 attributes.
    /// The full set is returned, including non-selectable container folders (the
    /// `\Noselect` parents some servers use for hierarchy, marked
    /// `isSelectable == false`); deciding what to show, and how to flatten any
    /// hierarchy, is the caller's. Names are the server's own, the identifiers
    /// every other folder operation takes.
    public func listMailboxes() async throws -> [MailboxInfo] {
        try await perform {
            try await self.server.folders().map(MailboxInfo.init)
        }
    }

    /// Fetches the readable text bodies of several messages in one mailbox,
    /// reusing the warm session. Selects the mailbox once, reads each message's
    /// body structure, then downloads all the chosen text parts in a single
    /// pipelined burst rather than one round trip at a time. Returns the decoded
    /// body keyed by the caller's message id; a message with nothing to show is
    /// simply absent from the result.
    ///
    /// Only text parts are downloaded, never attachments. Both the `text/plain`
    /// and `text/html` alternatives are fetched when a message carries both,
    /// because some senders ship an empty or stub plain part ("view in browser")
    /// beside the real content in HTML. The non-empty plain text wins when it has
    /// real content; otherwise the HTML is reduced to readable text. Either way
    /// the body records whether an HTML alternative exists, so the UI can offer
    /// the Web View without re-deriving it. A `text/calendar` part (a meeting
    /// invitation) is fetched in the same burst and carried verbatim. An invite
    /// or a file sent with no words (a screenshot, a bare image/png) has an
    /// empty text. A message that yields nothing is simply absent, so it isn't
    /// cached as empty.
    public func fetchTextBodies(
        in mailbox: String,
        messages: [(id: String, uid: UInt32)]
    ) async throws -> [String: MessageBody] {
        guard !messages.isEmpty else { return [:] }
        return try await perform {
            do {
                _ = try await self.server.select(mailbox)
            } catch IMAPError.selectFailed {
                throw MailEngineError.mailboxNotFound
            }

            // For each message, locate its plain and html text leaves (either may
            // be absent) from the cheap structure. The full structure is kept too,
            // so the attachment parts can be read off it without a second fetch.
            var candidates: [(id: String, uid: UID, plain: MessagePart?, trailing: [MessagePart], html: MessagePart?, calendar: MessagePart?, structure: [MessagePart], htmlBody: [MessagePart])] = []
            for message in messages {
                let uid = UID(message.uid)
                let structure: [MessagePart]
                do {
                    structure = try await self.server.structure(of: uid)
                } catch {
                    guard case IMAPError.fetchFailed = error,
                          try await self.server.searchUIDs([.uid(Int(message.uid))]).isEmpty
                    else { throw error }
                    continue
                }
                candidates.append((
                    message.id, uid,
                    Self.textLeaf(in: structure, type: "text/plain"),
                    Self.trailingTextLeaves(in: structure),
                    Self.textLeaf(in: structure, type: "text/html"),
                    Self.calendarPart(in: structure),
                    structure,
                    Self.htmlBodyLeaves(in: structure)
                ))
            }

            // Download every candidate section in one pipelined burst.
            var requests: [(uid: UID, section: Section)] = []
            for c in candidates {
                if let plain = c.plain { requests.append((c.uid, plain.section)) }
                requests += c.trailing.map { (c.uid, $0.section) }
                if let html = c.html { requests.append((c.uid, html.section)) }
                if let calendar = c.calendar { requests.append((c.uid, calendar.section)) }
                requests += c.htmlBody.filter { $0.section != c.html?.section }.map { (c.uid, $0.section) }
            }
            let fetched = requests.isEmpty ? [:] : try await self.server.parts(requests)

            // Decode one part's bytes, matched back by UID and section.
            func text(of part: MessagePart?, uid: UID) -> String? {
                guard let part,
                      let data = fetched[uid]?.first(where: { $0.section == part.section })?.data
                else { return nil }
                var filled = part
                filled.data = data
                return Self.readableText(of: filled)
            }

            var bodies: [String: MessageBody] = [:]
            for c in candidates {
                bodies[c.id] = Self.messageBody(
                    structure: c.structure,
                    plain: c.plain.map { plain in
                        let pieces = ([plain] + c.trailing).map { text(of: $0, uid: c.uid) }
                        return (plain, pieces.contains(nil) ? nil : Self.joinedText(pieces.compactMap { $0 }))
                    },
                    html: c.html.map { ($0, text(of: $0, uid: c.uid)) },
                    calendar: text(of: c.calendar, uid: c.uid),
                    wholeHTML: c.htmlBody.compactMap { text(of: $0, uid: c.uid) }
                )
            }
            return bodies
        }
    }

    /// The text a junk filter reads from each of these messages: the first text
    /// part written inline, plain before HTML, decoded and cut to
    /// `filterTextCap` bytes. A message the server no longer holds, one with no
    /// text part, and one whose part is over `filterPartUpTo` is absent.
    public func fetchFilterParts(in mailbox: String, uids: [UInt32], wholeHTMLFor: Set<UInt32> = []) async throws -> [UInt32: FilterPart] {
        guard !uids.isEmpty else { return [:] }
        return try await perform {
            do {
                _ = try await self.server.select(mailbox)
            } catch IMAPError.selectFailed {
                throw MailEngineError.mailboxNotFound
            }
            var chosen: [(uid: UID, part: MessagePart, html: Bool)] = []
            var wholeHTML: [UID: [MessagePart]] = [:]
            let infos = try await self.server.messageInfos(UIDSet(uids.map { UID($0) }))
            for info in infos {
                guard let uid = info.uid else { continue }
                if let plain = Self.filterLeaf(in: info.parts, type: "text/plain") {
                    chosen.append((uid, plain, false))
                } else if let html = Self.filterLeaf(in: info.parts, type: "text/html") {
                    chosen.append((uid, html, true))
                }
                if wholeHTMLFor.contains(uid.value) {
                    wholeHTML[uid] = Self.htmlBodyLeaves(in: info.parts).filter { ($0.size ?? 0) <= Self.filterPartUpTo }
                }
            }
            let wanted = chosen.filter { ($0.part.size ?? 0) <= Self.filterPartUpTo }
            guard !wanted.isEmpty else { return [:] }
            let chosenSections = Set(wanted.map { "\($0.uid.value)/\($0.part.section)" })
            let extra = wholeHTML.flatMap { uid, leaves in leaves.map { (uid, $0.section) } }
                .filter { !chosenSections.contains("\($0.0.value)/\($0.1)") }
            let fetched = try await self.server.parts(wanted.map { ($0.uid, $0.part.section) } + extra)
            var parts: [UInt32: FilterPart] = [:]
            for entry in wanted {
                guard let data = fetched[entry.uid]?.first(where: { $0.section == entry.part.section })?.data else { continue }
                var filled = entry.part
                filled.data = data
                guard let text = Self.readableText(of: filled) else { continue }
                let pieces = (wholeHTML[entry.uid] ?? []).compactMap { leaf -> String? in
                    guard let data = fetched[entry.uid]?.first(where: { $0.section == leaf.section })?.data else { return nil }
                    var filled = leaf
                    filled.data = data
                    return Self.readableText(of: filled)
                }
                parts[entry.uid.value] = FilterPart(
                    text: Self.capped(text),
                    html: entry.html,
                    wholeHTML: pieces.isEmpty ? nil : pieces.joined()
                )
            }
            return parts
        }
    }

    /// The most text of a message a junk filter reads, in bytes.
    public static let filterTextCap = 32 * 1024

    /// The largest part downloaded for a junk filter.
    static let filterPartUpTo = 1024 * 1024

    static func filterLeaf(in parts: [MessagePart], type: String) -> MessagePart? {
        parts.first {
            $0.contentType.lowercased().hasPrefix(type)
                && $0.disposition?.lowercased() != "attachment"
                && $0.filename == nil
        }
    }

    static func htmlBodyLeaves(in parts: [MessagePart]) -> [MessagePart] {
        let attachedMessages = parts.filter { $0.contentType.lowercased().hasPrefix("message/rfc822") }.map(\.section.components)
        return parts.filter { part in
            part.contentType.lowercased().hasPrefix("text/html")
                && part.disposition?.lowercased() != "attachment"
                && part.filename == nil
                && !attachedMessages.contains { part.section.components.starts(with: $0) }
        }
    }

    static func capped(_ text: String) -> String {
        var end = min(text.utf8.count, filterTextCap)
        let bytes = Array(text.utf8)
        while end > 0, end < bytes.count, bytes[end] & 0xC0 == 0x80 { end -= 1 }
        return String(decoding: bytes[..<end], as: UTF8.self)
    }

    /// Fetch one message's raw HTML body, over the warm session, for the Web
    /// View. Unlike `fetchTextBodies` this returns the markup verbatim (not
    /// reduced to text), so a `WKWebView` can render it, along with the inline
    /// images the markup references by `cid:` so the renderer can paint embedded
    /// logos and signature graphics from on-device bytes. Returns nil when the
    /// message has no HTML alternative.
    ///
    /// Apple Mail sends one HTML document for each run of text around a picture,
    /// so every HTML part of the body is joined, in order. They and the referenced
    /// inline images are pulled in one pipelined round trip. Only `image/*` parts
    /// carrying a Content-ID the HTML actually references are kept; unreferenced
    /// inline parts and real attachments are never carried out. No remote
    /// resources the markup points at are touched here; loading those is the
    /// renderer's decision, off by default.
    public func fetchHTMLBody(in mailbox: String, uid: UInt32) async throws -> HTMLBody? {
        try await perform {
            _ = try await self.server.select(mailbox)
            let u = UID(uid)
            let structure = try await self.server.structure(of: u)
            var htmlParts = Self.htmlBodyLeaves(in: structure).filter { $0.size != 0 }
            if htmlParts.isEmpty, let named = Self.textLeaf(in: structure, type: "text/html") { htmlParts = [named] }
            guard !htmlParts.isEmpty else { return nil }

            // Inline image candidates: image parts carrying a Content-ID. Fetch
            // them alongside the HTML in one round trip, then keep only the ones
            // the rendered HTML references once we can read it.
            let imageParts = structure.filter {
                $0.contentId != nil && $0.contentType.lowercased().hasPrefix("image/")
            }
            let requests = htmlParts.map { (u, $0.section) } + imageParts.map { (u, $0.section) }
            let fetched = try await self.server.parts(requests)
            func bytes(of part: MessagePart) -> Data? {
                fetched[u]?.first(where: { $0.section == part.section })?.data
            }

            let pieces = htmlParts.compactMap { part -> String? in
                guard let data = bytes(of: part) else { return nil }
                var filled = part
                filled.data = data
                return Self.readableText(of: filled)
            }
            guard pieces.count == htmlParts.count else { return nil }
            let html = pieces.joined(separator: "\n")

            let referenced = Self.referencedCIDs(in: html)
            let images: [InlineImagePart] = imageParts.compactMap { part in
                guard let cid = part.contentId,
                      referenced.contains(Self.normalizeCID(cid)),
                      let raw = bytes(of: part) else { return nil }
                var filled = part
                filled.data = raw
                guard let decoded = filled.decodedData() else { return nil }
                let mime = part.contentType.components(separatedBy: ";").first?
                    .trimmingCharacters(in: .whitespaces) ?? part.contentType
                return InlineImagePart(contentID: cid, mimeType: mime, data: decoded)
            }
            return HTMLBody(html: html, images: images)
        }
    }

    /// Fetch and decode one attachment's bytes, over the warm session, identified
    /// by its MIME part section (the `partID` the chip carries). Re-reads the
    /// message's structure to recover the part's transfer encoding, downloads that
    /// one part, and returns its decoded bytes ready to write to a file. Re-reading
    /// the structure (rather than trusting a stored encoding) keeps the open robust
    /// and is cheap. Throws `partNotFound` when the section is gone (the message
    /// changed server-side) and `decodeFailed` when the bytes won't decode.
    public func fetchAttachment(in mailbox: String, uid: UInt32, partID: String) async throws -> Data {
        try await perform {
            _ = try await self.server.select(mailbox)
            let u = UID(uid)
            let structure = try await self.server.structure(of: u)
            guard let part = structure.first(where: { $0.section.description == partID }) else {
                throw MailEngineError.partNotFound
            }
            let fetched = try await self.server.parts([(u, part.section)])
            guard let raw = fetched[u]?.first(where: { $0.section == part.section })?.data else {
                throw MailEngineError.partNotFound
            }
            var filled = part
            filled.data = raw
            guard let decoded = filled.decodedData() else {
                throw MailEngineError.decodeFailed
            }
            return decoded
        }
    }

    /// The normalized Content-IDs an HTML body references via `cid:` URLs (in an
    /// `<img src>`, a CSS `url()`, anywhere), so only inline parts the page
    /// actually paints are shipped to the renderer.
    static func referencedCIDs(in html: String) -> Set<String> {
        guard let regex = try? NSRegularExpression(
            pattern: "cid:([^\"'\\s)>]+)", options: .caseInsensitive
        ) else { return [] }
        let range = NSRange(html.startIndex..., in: html)
        var ids: Set<String> = []
        for match in regex.matches(in: html, range: range) {
            guard let r = Range(match.range(at: 1), in: html) else { continue }
            ids.insert(normalizeCID(String(html[r])))
        }
        return ids
    }

    /// Strip angle brackets and whitespace and lowercase, so a part's `<id@host>`
    /// matches the HTML's bare `cid:id@host`. Mirrors KlartextUI's normalization.
    static func normalizeCID(_ contentID: String) -> String {
        contentID.trimmingCharacters(in: CharacterSet(charactersIn: "<> \t")).lowercased()
    }

    /// The name of the server's Sent mailbox, the folder `saveToSent` files into,
    /// so a sync can read back what other mail programs sent.
    public func sentMailbox() async throws -> String {
        try await ensureSession()
        return try await resolvedSentMailbox()
    }

    /// Save a copy of a just-sent message to the server's Sent mailbox, over the
    /// warm session, so it appears in other mail clients and survives a local
    /// rebuild. Flagged `\Seen` since the user wrote it. The same Message-ID as
    /// the SMTP send is carried through, so a retry that re-appends is the user's
    /// to avoid; this does not retry on a dropped connection (unlike the read
    /// path), because an APPEND that half-committed could otherwise be doubled.
    public func saveToSent(_ outgoing: OutgoingMessage) async throws {
        try await ensureSession()
        let mailbox = try await resolvedSentMailbox()
        do {
            try await server.append(Email(outgoing), to: mailbox, flags: [.seen])
        } catch {
            forgetResolved(mailbox)
            throw error
        }
    }

    /// Save a composed message to the server's Drafts mailbox, over the warm
    /// session, so a half-written message survives a quit and shows up in other
    /// clients. SwiftMail's `createDraft` sets the `\Draft` flag and stamps the
    /// Apple draft-ownership header, so a client that later sends it removes it
    /// from Drafts. Like `saveToSent` this does not retry
    /// on a dropped connection, because an APPEND that half-committed could
    /// otherwise be doubled.
    @discardableResult
    public func saveToDrafts(_ outgoing: OutgoingMessage) async throws -> UInt32? {
        try await ensureSession()
        let mailbox = try await resolvedDraftsMailbox()
        let earlier = try await draftUIDs(messageID: outgoing.messageID, in: mailbox)
        let result = try await server.createDraft(Email(outgoing), in: mailbox)
        if !earlier.isEmpty {
            do {
                try await delete(earlier, in: mailbox)
            } catch {
                logger.debug("draft replace: couldn't expunge the earlier copy: \(error)")
            }
        }
        return result.firstUID?.value
    }

    public func removeDraft(messageID: String) async throws {
        try await perform {
            let mailbox = try await self.resolvedDraftsMailbox()
            let uids = try await self.draftUIDs(messageID: messageID, in: mailbox)
            guard !uids.isEmpty else { return }
            try await self.delete(uids, in: mailbox)
        }
    }

    public func draftsMailbox() async throws -> String {
        try await ensureSession()
        return try await resolvedDraftsMailbox()
    }

    private func draftUIDs(messageID: String, in mailbox: String) async throws -> [UID] {
        _ = try await server.select(mailbox)
        return try await server.searchUIDs([.header("Message-ID", messageID)])
    }

    /// Mark messages `\Deleted` and expunge them: by UID where the server has
    /// UIDPLUS, otherwise every deleted message in the folder, as a move
    /// without MOVE does.
    private func delete(_ uids: [UID], in mailbox: String) async throws {
        _ = try await server.select(mailbox)
        let set = UIDSet(uids)
        try await server.store([.deleted], on: set, operation: .add)
        if await server.supportsUIDPlus {
            try await server.expunge(set)
        } else {
            try await server.expunge()
        }
    }

    /// Set or clear the `\Seen` flag on messages, over the warm session. Used to
    /// reflect a read/unread change made locally back to the server, so every
    /// client agrees. A no-op when no UIDs are given.
    public func setSeen(_ seen: Bool, in mailbox: String, uids: [UInt32]) async throws {
        guard !uids.isEmpty else { return }
        try await perform {
            _ = try await self.server.select(mailbox)
            let set = UIDSet(uids.map(UID.init))
            try await self.server.store([.seen], on: set, operation: seen ? .add : .remove)
        }
    }

    /// Set or clear the `\Flagged` flag on messages, over the warm session, so a
    /// flag toggled locally is reflected on the server and every client agrees. A
    /// no-op when no UIDs are given.
    public func setFlagged(_ flagged: Bool, in mailbox: String, uids: [UInt32]) async throws {
        guard !uids.isEmpty else { return }
        try await perform {
            _ = try await self.server.select(mailbox)
            let set = UIDSet(uids.map(UID.init))
            try await self.server.store([.flagged], on: set, operation: flagged ? .add : .remove)
        }
    }

    /// Set the `\Answered` flag on messages, over the warm session, so other
    /// mail programs show a message Zirbe replied to as answered.
    public func setAnswered(in mailbox: String, uids: [UInt32]) async throws {
        guard !uids.isEmpty else { return }
        try await perform {
            _ = try await self.server.select(mailbox)
            let set = UIDSet(uids.map(UID.init))
            try await self.server.store([.answered], on: set, operation: .add)
        }
    }

    /// Watch `mailbox` for server-side changes via IMAP IDLE on a dedicated
    /// connection, yielding once per change so the caller can re-sync. New mail
    /// (`exists`), expunges, and QRESYNC vanishes tick the stream; housekeeping
    /// events (flag-definition or recent-count changes, capability updates) are
    /// ignored. A burst collapses to a single pending tick, so a flurry of
    /// arrivals triggers one refresh, not many.
    ///
    /// The stream finishes when the server closes the session or `stopIdle()` is
    /// called. A prior `connect` is required: the IDLE connection reuses the
    /// session's authentication. SwiftMail renews IDLE and reconnects underneath,
    /// so a dropped socket doesn't silently end the watch. The dedicated IDLE
    /// connection is separate from the warm session, so a sync triggered in
    /// response runs on the primary connection without disturbing the watch.
    public func idleChanges(in mailbox: String) async throws -> AsyncStream<Void> {
        try await ensureSession()
        await stopIdle()
        let session = try await server.watch(mailbox)
        idleSession = session
        return AsyncStream<Void>(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let consumer = Task.detached {
                for await event in session.events {
                    switch event {
                    case .exists, .expunge, .vanished:
                        continuation.yield()
                    default:
                        break
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in consumer.cancel() }
        }
    }

    /// Tear down the IDLE session and its dedicated connection, ending the change
    /// stream. Safe to call when not watching.
    public func stopIdle() async {
        guard let session = idleSession else { return }
        idleSession = nil
        try? await session.done()
    }

    /// Move messages to the server's Trash, over the warm session. SwiftMail
    /// resolves the special-use Trash mailbox (falling back to a folder named
    /// "Trash"), so deleting a conversation here matches deleting it in any other
    /// client. A no-op when no UIDs are given.
    public func trash(in mailbox: String, uids: [UInt32]) async throws {
        try await relocate(uids, from: mailbox) {
            try await self.server.specialUseFolders()
            return try await self.server.trashFolder.name
        }
    }

    /// Move messages from one folder to another, over the warm session, by the
    /// server's own folder names. Uses the IMAP MOVE extension where the server
    /// supports it, otherwise COPY + `\Deleted` + EXPUNGE underneath; either way
    /// the messages leave the source and appear in the destination, so every
    /// client agrees. A no-op when no UIDs are given. Like `trash` (itself a
    /// move), a connection dropped mid-move is restored and retried once.
    public func move(in mailbox: String, uids: [UInt32], to destination: String) async throws {
        try await relocate(uids, from: mailbox) { destination }
    }

    /// Move messages to the server's Archive folder, over the warm session.
    /// SwiftMail resolves the special-use Archive folder, falling back to one
    /// named "Archive". Unlike SwiftMail's own `archive`, this does not mark the
    /// messages `\Seen`: archiving preserves unread state, matching Apple Mail.
    /// A no-op when no UIDs are given.
    public func archive(in mailbox: String, uids: [UInt32]) async throws {
        try await relocate(uids, from: mailbox) { try await self.resolvedArchiveMailbox() }
    }

    /// Move messages to the server's Junk folder, over the warm session, so a
    /// client-side "mark as junk" matches every other client. SwiftMail resolves
    /// the special-use Junk folder, falling back to one named "Junk" or "Spam".
    /// A no-op when no UIDs are given.
    public func markJunk(in mailbox: String, uids: [UInt32]) async throws {
        try await relocate(uids, from: mailbox) {
            try await self.server.specialUseFolders()
            return try await self.server.junkFolder.name
        }
    }

    /// Move messages to the folder `destination` names, with MOVE where the
    /// server has it. Without MOVE they are copied and then deleted from
    /// `mailbox`; once the copy is made, a retry after a dropped connection only
    /// deletes, so the destination never gets a second copy.
    private func relocate(
        _ uids: [UInt32],
        from mailbox: String,
        to destination: () async throws -> String
    ) async throws {
        guard !uids.isEmpty else { return }
        let set = UIDSet(uids.map(UID.init))
        let wanted = Set(uids)
        try await perform {
            let relocation = Relocation(from: mailbox, to: try await destination())
            let validity = try await self.server.select(mailbox).uidValidity
            var copied = self.copiedAwaitingDelete[relocation].flatMap { $0.validity == validity ? $0.uids : nil } ?? []
            if !copied.isSuperset(of: wanted) {
                do {
                    try await self.server.move(set, to: relocation.to)
                    return
                } catch IMAPError.commandNotSupported {
                    try await self.server.copy(set, to: relocation.to)
                    copied.formUnion(wanted)
                    self.copiedAwaitingDelete[relocation] = (validity, copied)
                }
            }
            try await self.delete(set.toArray(), in: mailbox)
            copied.subtract(wanted)
            self.copiedAwaitingDelete[relocation] = copied.isEmpty ? nil : (validity, copied)
        }
    }

    /// Close the session and forget the credentials. Call on sign-out. Tears down
    /// any live IDLE watch first, so its dedicated connection closes too.
    public func disconnect() async {
        await stopIdle()
        isLoggedIn = false
        credentials = nil
        sentMailboxName = nil
        archiveMailboxName = nil
        draftsMailboxName = nil
        try? await server.disconnect()
    }

    // MARK: - Session

    /// Forget a resolved special folder's name after an operation on it failed,
    /// so the next lookup finds it again if it was renamed or replaced.
    private func forgetResolved(_ mailbox: String) {
        if sentMailboxName == mailbox { sentMailboxName = nil }
        if archiveMailboxName == mailbox { archiveMailboxName = nil }
        if draftsMailboxName == mailbox { draftsMailboxName = nil }
    }

    /// The server's Sent mailbox name, resolved once and cached. Lists the
    /// special-use mailboxes on first call (which also populates the general
    /// list, so the name-based fallback for a server without SPECIAL-USE works
    /// too), then reads the Sent folder.
    private func resolvedSentMailbox() async throws -> String {
        if let sentMailboxName { return sentMailboxName }
        try await server.specialUseFolders()
        let name = try await server.sentFolder.name
        sentMailboxName = name
        return name
    }

    /// The server's Archive mailbox name, resolved once and cached. Lists the
    /// special-use mailboxes on first call (which also populates the general list,
    /// so the name-based fallback works on a server without SPECIAL-USE), then
    /// reads the Archive folder. Throws if the server has no archive folder.
    private func resolvedArchiveMailbox() async throws -> String {
        if let archiveMailboxName { return archiveMailboxName }
        try await server.specialUseFolders()
        let name = try await server.archiveFolder.name
        archiveMailboxName = name
        return name
    }

    /// The server's Drafts mailbox name, resolved once and cached. Lists the
    /// special-use mailboxes on first call (which also populates the general
    /// list, so the name-based fallback works on a server without SPECIAL-USE),
    /// then reads the Drafts folder. Throws if the server has no drafts folder.
    private func resolvedDraftsMailbox() async throws -> String {
        if let draftsMailboxName { return draftsMailboxName }
        try await server.specialUseFolders()
        let name = try await server.draftsFolder.name
        draftsMailboxName = name
        return name
    }

    /// Ensure a live, authenticated session, reusing the existing one when it is
    /// still connected. Cheap and safe to call before every operation.
    private func ensureSession() async throws {
        guard let credentials else { throw MailEngineError.notConnected }
        if isLoggedIn, await server.isConnected { return }
        let server = self.server
        do {
            try await withDeadline(Self.signInDeadline) {
                if await !server.isConnected {
                    try await server.connect()
                }
                switch credentials.login {
                case .password(let password):
                    try await server.login(username: credentials.username, password: password)
                case .accessToken(let token):
                    try await server.authenticateXOAUTH2(email: credentials.username, accessToken: try await token())
                    await server.setXOAUTH2AccessTokenProvider(email: credentials.username, accessTokenProvider: token)
                }
            }
        } catch IMAPError.loginFailed(let answer), IMAPError.authFailed(let answer) {
            guard Self.isBusy(answer) else { throw MailEngineError.authenticationRejected }
            try? await server.disconnect()
            throw MailEngineError.serverBusy
        } catch MailEngineError.timedOut {
            try? await server.disconnect()
            throw MailEngineError.timedOut
        }
        isLoggedIn = true
        logger.debug("session ready for \(LogRedaction.address(credentials.username))")
    }

    /// Whether a server refused a login for a reason other than the password, by
    /// the response codes of RFC 5530 and RFC 9051 or, from a server that sends
    /// none, by its words.
    private static func isBusy(_ answer: String) -> Bool {
        let answer = answer.uppercased()
        return [
            "[LIMIT]",
            "[UNAVAILABLE]",
            "[INUSE]",
            "[SERVERBUG]",
            "MAXIMUM NUMBER OF CONNECTIONS",
            "TOO MANY SIMULTANEOUS CONNECTIONS",
        ].contains { answer.contains($0) }
    }

    /// Run an operation against the warm session. If the connection has died by
    /// the time the operation runs, restore it once and retry; other failures
    /// propagate unchanged. Operations here are reads, so a retry is safe.
    private func perform<T>(_ operation: () async throws -> T) async throws -> T {
        try await ensureSession()
        do {
            return try await operation()
        } catch {
            guard await !server.isConnected else { throw error }
            logger.debug("connection dropped mid-operation; restoring and retrying once")
            isLoggedIn = false
            try await ensureSession()
            return try await operation()
        }
    }

    // MARK: - Body assembly

    /// A message's body from its structure and its decoded text parts (each
    /// paired with the part it came from), or nil when there is nothing to show.
    /// A non-blank plain text wins; otherwise the HTML is reduced to readable
    /// text. With no readable text the images an HTML body references are the
    /// content rather than decoration (a screenshot mailed from Apple Mail is
    /// one `<img src="cid:…">`), so the cid join is skipped and every part is an
    /// attachment the bubble shows.
    static func messageBody(
        structure: [MessagePart],
        plain: (part: MessagePart, text: String?)?,
        html: (part: MessagePart, text: String?)?,
        calendar: String?,
        wholeHTML: [String] = []
    ) -> MessageBody? {
        func nonBlank(_ text: String?) -> String? {
            guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return text
        }
        guard plain.map({ $0.text != nil }) ?? true, html.map({ $0.text != nil }) ?? true else { return nil }
        let readable = nonBlank(plain?.text) ?? nonBlank(html?.text.map(Klartext.plainText(fromHTML:)))
        let attachments = userFacingAttachments(
            in: structure,
            bodySections: [plain?.part.section, html?.part.section].compactMap { $0 },
            html: readable == nil ? nil : html?.text
        )
        let calendar = nonBlank(calendar)
        guard readable != nil || calendar != nil || !attachments.isEmpty else { return nil }
        return MessageBody(
            text: readable ?? "", hasHTML: html != nil, attachments: attachments, calendar: calendar,
            html: wholeHTML.isEmpty ? nil : wholeHTML.joined()
        )
    }

    // MARK: - Body part selection

    /// Envelopes for fetched message infos, with each reaction and calendar part
    /// read. The `X-Zirbe-Reaction` header arrives with the envelope; a reaction
    /// from another client carries its emoji in a body part instead (RFC 9078,
    /// or Gmail's own JSON part). Those small parts are downloaded in one
    /// pipelined burst, and only messages whose structure shows one pay for it.
    private func envelopesReadingParts(_ infos: [MessageInfo], calendarsHeld: Set<UInt32> = []) async throws -> [MailEnvelope] {
        var envelopes = infos.map(MailEnvelope.init)
        var wanted: [(index: Int, uid: UID, parts: [MessagePart])] = []
        for (index, info) in infos.enumerated() {
            guard let uid = info.uid else { continue }
            let parts = Self.reactionParts(in: info, reaction: envelopes[index].reaction)
            if !parts.isEmpty { wanted.append((index, uid, parts)) }
        }
        if !wanted.isEmpty {
            let fetched = try await server.parts(
                wanted.flatMap { want in want.parts.map { (want.uid, $0.section) } }
            )
            for want in wanted {
                for part in want.parts {
                    guard let data = fetched[want.uid]?.first(where: { $0.section == part.section })?.data else { continue }
                    var filled = part
                    filled.data = data
                    envelopes[want.index].reaction = Self.reactionText(of: filled)
                }
            }
        }
        await readCalendarParts(of: infos, into: &envelopes, skipping: calendarsHeld)
        return envelopes
    }

    private func readCalendarParts(of infos: [MessageInfo], into envelopes: inout [MailEnvelope], skipping held: Set<UInt32>) async {
        var wanted: [(index: Int, uid: UID, parts: [MessagePart])] = []
        for (index, info) in infos.enumerated() {
            guard let uid = info.uid, !held.contains(uid.value) else { continue }
            let parts = Self.calendarParts(in: info)
            if !parts.isEmpty { wanted.append((index, uid, parts)) }
        }
        guard !wanted.isEmpty else { return }
        do {
            let fetched = try await server.parts(
                wanted.flatMap { want in want.parts.map { (want.uid, $0.section) } }
            )
            for want in wanted {
                for part in want.parts {
                    guard let data = fetched[want.uid]?.first(where: { $0.section == part.section })?.data,
                          let position = infos[want.index].parts.firstIndex(where: { $0.section == part.section })
                    else { continue }
                    var filled = part
                    filled.data = data
                    envelopes[want.index].parts[position].calendar = filled.textContent
                }
            }
        } catch {
            return
        }
    }

    /// The part a message's envelope needs downloaded for its reaction: the
    /// reaction part of a reply with no `reaction` yet.
    static func reactionParts(in info: MessageInfo, reaction: String?) -> [MessagePart] {
        guard reaction == nil, info.inReplyTo != nil, let part = reactionPart(in: info.parts) else { return [] }
        return [part]
    }

    static func calendarParts(in info: MessageInfo) -> [MessagePart] {
        info.parts.filter { part in
            isCalendarType(part) && (EnvelopePart(part).size.map { $0 <= maxCalendarPartSize } ?? true)
        }
    }

    static let maxCalendarPartSize = 262_144

    private static func isCalendarType(_ part: MessagePart) -> Bool {
        EnvelopePart(part).mimeType == "text/calendar"
    }

    /// A message's reaction part, from its body structure: an RFC 9078
    /// `text/plain` part marked `Content-Disposition: reaction` as its first
    /// part, or Gmail's `text/vnd.google.email-reaction+json` part.
    static func reactionPart(in parts: [MessagePart]) -> MessagePart? {
        if let first = parts.first,
           first.disposition?.lowercased() == "reaction",
           first.contentType.lowercased().hasPrefix("text/plain") {
            return first
        }
        return parts.first { $0.contentType.lowercased().hasPrefix(Self.gmailReactionType) }
    }

    /// Charset labels that UTF-8 is sent under by mistake. Text in these
    /// charsets almost never happens to form valid UTF-8 beyond ASCII.
    static let mistakenForUTF8: Set<String> = [
        "us-ascii", "ascii", "iso-8859-1", "latin1", "iso-8859-15", "windows-1252", "cp1252",
    ]

    /// A downloaded text part's text, read as UTF-8 when its label is ASCII or
    /// Latin-1 but its bytes are valid UTF-8 beyond ASCII.
    static func readableText(of part: MessagePart) -> String? {
        let label = part.declaredCharset?.lowercased() ?? "us-ascii"
        if mistakenForUTF8.contains(label),
           let bytes = part.decodedData(),
           bytes.contains(where: { $0 >= 0x80 }),
           let utf8 = String(data: bytes, encoding: .utf8) {
            return utf8
        }
        return part.textContent
    }

    /// The emoji a downloaded reaction part carries. An RFC 9078 part holding
    /// nothing withdraws the sender's earlier reaction, so it reads as empty.
    static func reactionText(of part: MessagePart) -> String? {
        guard let text = part.textContent else { return nil }
        if part.contentType.lowercased().hasPrefix(Self.gmailReactionType) {
            let object = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
            return object?["emoji"] as? String
        }
        return text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static let gmailReactionType = "text/vnd.google.email-reaction+json"

    /// The first text leaf of `type` (e.g. `text/plain`), skipping anything
    /// marked as an attachment.
    static func textLeaf(in parts: [MessagePart], type: String) -> MessagePart? {
        parts.first {
            $0.contentType.lowercased().hasPrefix(type) && $0.disposition?.lowercased() != "attachment"
        }
    }

    /// The top-level parts of a `multipart/mixed` message whose first part is
    /// plain text that are further plain text written inline, such as the text
    /// Apple Mail sends after an inline picture. A named text part is a file.
    static func trailingTextLeaves(in parts: [MessagePart]) -> [MessagePart] {
        let topOfMixed = parts.filter {
            $0.section.components.count == 1
                && $0.enclosingMultiparts == [EnclosingMultipart(path: [], subtype: "mixed")]
        }
        guard let first = topOfMixed.first, first.section.components == [1], isInlinePlainText(first) else { return [] }
        return topOfMixed.dropFirst().filter { isInlinePlainText($0) && ($0.size ?? 0) <= trailingTextUpTo }
    }

    /// The largest later text part a bubble reads.
    static let trailingTextUpTo = 256 * 1024

    private static func isInlinePlainText(_ part: MessagePart) -> Bool {
        part.contentType.lowercased().hasPrefix("text/plain")
            && part.disposition?.lowercased() != "attachment"
            && part.filename == nil
    }

    /// Pieces of body text in order, each trimmed at its end, blank ones left
    /// out, a blank line between them.
    static func joinedText(_ pieces: [String]) -> String {
        pieces
            .map { String($0.reversed().drop(while: \.isWhitespace).reversed()) }
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .joined(separator: "\n\n")
    }

    /// The message's calendar part, whatever its disposition: Outlook sends
    /// `text/calendar` inline beside the body, Google sends it inline and again
    /// as an `invite.ics` attachment (`application/ics`). The inline part wins;
    /// an attached one serves when it's all there is.
    static func calendarPart(in parts: [MessagePart]) -> MessagePart? {
        let candidates = parts.filter(isCalendar)
        return candidates.first { $0.disposition?.lowercased() != "attachment" } ?? candidates.first
    }

    /// Whether a part is calendar data, by type or by an `.ics` filename.
    static func isCalendar(_ part: MessagePart) -> Bool {
        let type = part.contentType.lowercased()
        if type.hasPrefix("text/calendar") || type.hasPrefix("application/ics") { return true }
        return part.filename?.lowercased().hasSuffix(".ics") == true
    }

    // MARK: - Attachments

    /// The user-facing attachments of a message: its non-body parts, resolved
    /// against the HTML so the parts the body references inline (signature logos,
    /// embedded images) are dropped and only real attachments remain. The cid join
    /// is Klartext's, the single matching rule both apps trust; with no HTML every
    /// part is a real attachment. Names with no filename fall back to a type label.
    static func userFacingAttachments(
        in parts: [MessagePart],
        bodySections: [Section],
        html: String?
    ) -> [AttachmentInfo] {
        // The candidate parts and the inputs derived from them stay index-aligned
        // (Klartext's classify maps inputs 1:1 in order), so zipping the resolved
        // attachments back to their source parts recovers each one's section for
        // the partID. The cid join then drops the parts the body references inline.
        let candidates = attachmentParts(in: parts, excluding: bodySections)
        guard !candidates.isEmpty else { return [] }
        let resolved = Klartext.parse(html: html, attachments: candidates.map(rawInput)).attachments
        return zip(resolved, candidates).compactMap { attachment, part in
            guard !attachment.isTrulyInline else { return nil }
            return AttachmentInfo(
                filename: attachment.filename ?? fallbackName(for: attachment.mimeType),
                mimeType: attachment.mimeType,
                partID: part.section.description
            )
        }
    }

    /// A message's candidate attachment parts: everything but inline body content.
    /// Excluded are the chosen body leaves, the container multiparts, any bare
    /// text part, and calendar data, which the invite card shows and so is never
    /// a chip. Files, and the inline images the cid join will then classify, are
    /// all candidates.
    static func attachmentParts(in parts: [MessagePart], excluding bodySections: [Section]) -> [MessagePart] {
        parts.filter { part in
            !bodySections.contains(part.section)
                && !isCalendar(part)
                && !part.contentType.lowercased().hasPrefix("multipart/")
                && !isBareInlineText(part)
        }
    }

    /// Whether a part is inline body text rather than an attachment: a text/plain
    /// or text/html leaf with no filename and not flagged as an attachment. These
    /// are body content even when they aren't the single part chosen for display,
    /// such as the trailing text segment a multipart/mixed wraps around a file (an
    /// "inline attachment" layout). A genuinely attached .txt or .html carries a
    /// filename or an attachment disposition, so it is not bare and stays a
    /// candidate.
    private static func isBareInlineText(_ part: MessagePart) -> Bool {
        let type = part.contentType.lowercased()
        guard type.hasPrefix("text/plain") || type.hasPrefix("text/html") else { return false }
        return part.filename == nil && part.disposition?.lowercased() != "attachment"
    }

    /// Build raw attachment inputs from a message's MIME parts for the cid join.
    static func attachmentInputs(in parts: [MessagePart], excluding bodySections: [Section]) -> [RawAttachmentInput] {
        attachmentParts(in: parts, excluding: bodySections).map(rawInput)
    }

    /// One part as a cid-join input. Size is omitted: IMAP BODYSTRUCTURE carries
    /// it but SwiftMail doesn't surface it, and the chip shows only a name.
    private static func rawInput(_ part: MessagePart) -> RawAttachmentInput {
        RawAttachmentInput(
            filename: part.filename,
            mimeType: baseMIMEType(part.contentType),
            size: nil,
            contentID: part.contentId,
            disposition: disposition(part.disposition)
        )
    }

    /// Map a Content-Disposition header value to Klartext's enum. The header is
    /// only a claim; the cid join, not this, decides whether a part is truly
    /// inline.
    static func disposition(_ raw: String?) -> Disposition {
        switch raw?.lowercased() {
        case "inline": return .inline
        case "attachment": return .attachment
        default: return .unknown
        }
    }

    /// A display name for an attachment that arrived without a filename, by type
    /// family, so a chip never reads blank.
    static func fallbackName(for mimeType: String) -> String {
        let type = mimeType.lowercased()
        if type.hasPrefix("image/") { return "Image" }
        if type == "application/pdf" { return "PDF" }
        return "Attachment"
    }

    /// The bare MIME type without parameters (e.g. `image/png` from
    /// `image/png; name=logo.png`).
    private static func baseMIMEType(_ contentType: String) -> String {
        contentType.components(separatedBy: ";").first?
            .trimmingCharacters(in: .whitespaces) ?? contentType
    }
}
