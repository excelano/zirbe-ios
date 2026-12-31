// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)
//
// The glue between the mail engine and the store. It fetches from the server,
// maps envelopes into domain messages, persists them, and recomputes threads.
// The UI never calls this directly for data; it reads the store, which this
// fills.

import Foundation
import Logging
import ZirbeMail
import ZirbeTrust

/// Drives a sync for one account: fetch, store, rethread. Thin by design; the
/// engine owns the protocol and the store owns persistence.
public actor SyncService {
    private let account: Account
    private let store: MailStore
    private let engine: any IMAPTransport
    private let sender: any SMTPTransport
    private let junkFilter: JunkFilterStore
    private let trainingEngine: (@Sendable () -> any IMAPTransport)?
    private var trainingFailed = false
    private var trainingTask: Task<Void, Never>?
    private static let log = Logger(label: "zirbe.sync")

    /// The production wiring: a real IMAP engine and SMTP sender for the
    /// account's servers.
    public init(account: Account, store: MailStore) {
        self.init(
            account: account,
            store: store,
            engine: MailEngine(config: MailServerConfig(host: account.imapHost, port: account.imapPort)),
            sender: MailSender(config: MailServerConfig(host: account.smtpHost, port: account.smtpPort)),
            junkFilter: .device,
            trainingEngine: { MailEngine(config: MailServerConfig(host: account.imapHost, port: account.imapPort)) }
        )
    }

    /// The seam: any transports, so tests can run the whole sync and send path
    /// against in-memory fakes with no server.
    public init(
        account: Account,
        store: MailStore,
        engine: any IMAPTransport,
        sender: any SMTPTransport,
        junkFilter: JunkFilterStore = JunkFilterStore(),
        trainingEngine: (@Sendable () -> any IMAPTransport)? = nil
    ) {
        self.junkFilter = junkFilter
        self.trainingEngine = trainingEngine
        self.account = account
        self.store = store
        self.engine = engine
        self.sender = sender
    }

    /// Fetch the most recent `limit` messages from `mailbox`, and from the
    /// server's Sent folder, reconcile the cache against the server, and
    /// recompute conversations. Returns the resulting inbox summaries.
    ///
    /// Reconciliation is what makes a refresh reflect deletions made in another
    /// client, not just additions. First the server's UIDVALIDITY is compared to
    /// the one last stored: a change means the mailbox was renumbered and every
    /// cached UID is stale, so the local copy is cleared and rebuilt. Then, after
    /// saving the freshly fetched headers, any cached message whose UID the server
    /// no longer reports is pruned, so a thread deleted elsewhere disappears here.
    ///
    /// The login is passed in per call and never stored on the service; it
    /// comes from the Keychain at the call site and is used only for the IMAP
    /// login over TLS. The engine keeps the connection warm between calls, so a
    /// later sync or conversation open reuses it rather than reconnecting.
    @discardableResult
    public func syncInbox(
        login: MailLogin,
        mailbox: String = "INBOX",
        limit: Int = 50
    ) async throws -> [ThreadSummary] {
        try await engine.connect(username: account.username, login: login)
        try await reconcile(mailbox: mailbox, role: .inbox, limit: limit)
        await reconcileSent(limit: limit)
        await saveOwedSentCopies()
        await seekSentCopies()
        await rebuildInvites()
        await rereadHeaders()
        try await store.rethread(accountID: account.id)
        await backfillLatestBodies()
        // The home view is scoped to INBOX: every conversation with an INBOX
        // message, carrying its whole thread. Scoping keeps junk-only and
        // sent-only threads out of the inbox now that other folders also sync.
        return try await store.threadSummaries(accountID: account.id, mailboxName: mailbox)
    }

    /// Sync one non-inbox folder and return its scoped conversation list: the
    /// threads with a message filed in `mailbox`. Same reconcile as the inbox
    /// (fetch, UIDVALIDITY check, prune, rethread, snippet backfill), differing
    /// only in the role stamped on the folder and in returning a mailbox-scoped
    /// view rather than the whole account. Folders sync lazily, on first visit and
    /// on refresh; INBOX and Sent sync on launch and with every inbox sync, and
    /// INBOX is the one folder watched.
    @discardableResult
    public func syncFolder(
        mailbox: String,
        role: MailboxRole?,
        login: MailLogin,
        limit: Int = 50
    ) async throws -> [ThreadSummary] {
        try await engine.connect(username: account.username, login: login)
        try await reconcile(mailbox: mailbox, role: role, limit: limit)
        await rebuildInvites()
        try await store.rethread(accountID: account.id)
        await backfillLatestBodies()
        return try await store.threadSummaries(accountID: account.id, mailboxName: mailbox)
    }

    /// Reconcile the server's Sent folder, so a reply sent from another mail
    /// program joins its conversation without the user opening Sent. Best
    /// effort: a server with no Sent folder, or a failed fetch, leaves the inbox
    /// sync standing.
    private func reconcileSent(limit: Int) async {
        do {
            let sent = try await engine.sentMailbox()
            try await reconcile(mailbox: sent, role: .sent, limit: limit)
        } catch {}
    }

    /// Save the Sent copies the server did not take when their mail went. A copy
    /// the Sent sync already shows, from an earlier attempt that the server took
    /// after all, is not saved again.
    private func saveOwedSentCopies() async {
        guard let owed = try? await store.heldForSent(accountID: account.id), !owed.isEmpty,
              let sent = try? await engine.sentMailbox()
        else { return }
        for draft in owed {
            let filed = try? await store.contentRef(id: "mid:\(draft.messageID)", accountID: account.id)
            if filed?.mailbox != sent {
                do {
                    try await engine.saveToSent(draft.outgoingMessage)
                } catch {
                    return
                }
            }
            try? await store.releaseFromSent(messageID: draft.messageID, accountID: account.id)
        }
    }

    /// Fetch a folder and reconcile the cache against the server, over a
    /// connected engine. The shared core of `syncInbox` and `syncFolder`, which
    /// rethread once after it.
    private func reconcile(mailbox: String, role: MailboxRole?, limit: Int) async throws {
        // The server's current identity and contents for this mailbox: its
        // UIDVALIDITY and the full set of UIDs it holds right now.
        let state = try await engine.mailboxState(in: mailbox)
        let cachedValidity = try await store.uidValidity(accountID: account.id, mailboxName: mailbox)
        let validityChanged = cachedValidity.map { $0 != Int64(state.uidValidity) } ?? false
        let held: [UInt32: String] = try await validityChanged ? [:] : store.heldCalendars(accountID: account.id, mailboxName: mailbox)

        let envelopes = try await engine.fetchRecentEnvelopes(in: mailbox, limit: limit, calendarsHeld: Set(held.keys))

        try await store.upsert(account)
        try await store.upsert(Mailbox(accountID: account.id, name: mailbox, role: role))

        let messages = envelopes.map { Message(Self.envelope($0, filledFrom: held), in: mailbox) }
        let renumberedInbox = validityChanged && mailbox == Self.inboxMailbox
        let known = renumberedInbox
            ? try await store.messageIDs(messages.map(\.id), filedIn: mailbox, accountID: account.id)
            : []
        // A changed UIDVALIDITY invalidates every cached UID for the mailbox; the
        // cache can't be reconciled, only rebuilt, so drop it before re-saving.
        if validityChanged {
            try await store.clearMessages(accountID: account.id, mailboxName: mailbox)
        }
        try await store.setUIDValidity(Int64(state.uidValidity), accountID: account.id, mailboxName: mailbox)

        try await store.save(messages, accountID: account.id, mailboxName: mailbox)
        if mailbox == Self.inboxMailbox || role == .junk {
            await readJunkTokens(of: envelopes, in: mailbox)
        }
        // Drop anything the server no longer has, so deletions made elsewhere
        // take effect locally. The keep-set is the server's full UID list, not
        // just the fetched window, so older mail still on the server survives.
        try await store.pruneMessages(
            accountID: account.id,
            mailboxName: mailbox,
            keepingUIDs: Set(state.uids.map(Int64.init))
        )
        // A UIDVALIDITY renumber leaves the new-mail high-water mark pointing at
        // stale UIDs from the old scheme, usually higher than the renumbered ones,
        // so genuinely new INBOX mail would sit below the mark and never notify
        // until the server's counter climbed back past it. Only INBOX carries the mark.
        if renumberedInbox {
            let newestKnown = messages.filter { known.contains($0.id) }.compactMap(\.uid).max() ?? 0
            try await store.markNotificationWatermark(accountID: account.id, at: Int64(newestKnown))
        }
        // Enforce the sender blocklist before rethreading, so a blocked sender's
        // mail is gone from the inbox in the same pass it arrives. INBOX-scoped,
        // and catches both new arrivals just fetched and any backlog left when a
        // sender was newly blocked.
        if mailbox == Self.inboxMailbox {
            try await enforceBlocklist()
        }
    }

    private static func envelope(_ envelope: MailEnvelope, filledFrom held: [UInt32: String]) -> MailEnvelope {
        guard let uid = envelope.uid, let calendar = held[uid],
              let index = envelope.parts.firstIndex(where: { $0.mimeType == "text/calendar" })
        else { return envelope }
        var filled = envelope
        filled.parts[index].calendar = calendar
        return filled
    }

    private func rereadHeaders() async {
        guard let owed = try? await store.headersToReread(accountID: account.id) else { return }
        for (mailbox, group) in Dictionary(grouping: owed, by: \.mailbox) {
            for start in stride(from: 0, to: group.count, by: Self.rereadBatch) {
                let batch = Array(group[start..<min(start + Self.rereadBatch, group.count)])
                do {
                    guard try await stillNumbered(mailbox) else { break }
                    let held = try await store.heldCalendars(accountID: account.id, mailboxName: mailbox)
                    let envelopes = try await engine.fetchEnvelopes(in: mailbox, uids: batch.map(\.uid), calendarsHeld: Set(held.keys))
                    let messages = envelopes.map { Message(Self.envelope($0, filledFrom: held), in: mailbox) }
                    try await store.save(messages, accountID: account.id, mailboxName: mailbox)
                    try await store.headersReread(ids: batch.map(\.id), accountID: account.id)
                } catch MailEngineError.mailboxNotFound {
                    try? await store.headersReread(ids: batch.map(\.id), accountID: account.id)
                } catch {
                    break
                }
            }
        }
    }

    private static let rereadBatch = 200

    /// Look in Sent for the copies of the user's own messages that a store from
    /// 1.9 dropped because the message was also filed elsewhere, a batch at a
    /// time and at most `seekLimit` rows a sync. Each finished batch leaves the
    /// search, so a sync that goes offline partway resumes where it stopped.
    private func seekSentCopies() async {
        guard let sought = try? await store.sentCopiesToSeek(accountID: account.id), !sought.isEmpty,
              let sent = try? await engine.sentMailbox()
        else { return }
        let limited = sought.prefix(Self.seekLimit)
        for start in stride(from: limited.startIndex, to: limited.endIndex, by: Self.seekBatch) {
            let batch = Array(limited[start..<min(start + Self.seekBatch, limited.endIndex)])
            do {
                let uids = try await engine.searchMessageIDs(in: sent, messageIDs: batch.map(\.messageID))
                if !uids.isEmpty {
                    let wanted = Set(batch.map(\.messageID))
                    let held = try await store.heldCalendars(accountID: account.id, mailboxName: sent)
                    let found = try await engine.fetchEnvelopes(in: sent, uids: uids, calendarsHeld: Set(held.keys))
                        .map { Message(Self.envelope($0, filledFrom: held), in: sent) }
                        .filter { $0.messageID.map(wanted.contains) == true }
                    try await store.save(found, accountID: account.id, mailboxName: sent)
                }
                try await store.sentCopiesSought(batch.map(\.id), accountID: account.id)
            } catch MailEngineError.mailboxNotFound {
                try? await store.sentCopiesSought(batch.map(\.id), accountID: account.id)
            } catch {
                return
            }
        }
    }

    private static let seekBatch = 50
    private static let seekLimit = 500

    private func rebuildInvites() async {
        guard let pending = try? await store.invitesToRebuild(accountID: account.id) else { return }
        for (mailbox, group) in Dictionary(grouping: pending, by: \.mailbox) {
            do {
                guard try await stillNumbered(mailbox) else { continue }
                let fetched = try await engine.fetchTextBodies(in: mailbox, messages: group.map { (id: $0.id, uid: $0.uid) })
                try await store.storeBodies(fetched.mapValues { FetchedBody($0) }, accountID: account.id)
                try await store.invitesRebuilt(group.map(\.id), accountID: account.id)
            } catch MailEngineError.mailboxNotFound {
                try? await store.invitesRebuilt(group.map(\.id), accountID: account.id)
            } catch {}
        }
    }

    public func searchServer(_ query: String, in mailbox: String, login: MailLogin, limit: Int = 50) async throws -> [String] {
        try await engine.connect(username: account.username, login: login)
        let messages = try await engine.searchEnvelopes(in: mailbox, text: query, limit: limit).map { Message($0, in: mailbox) }
        guard !messages.isEmpty else { return [] }
        try await store.save(messages, accountID: account.id, mailboxName: mailbox)
        try await store.rethread(accountID: account.id)
        await backfillLatestBodies()
        return messages.map(\.id)
    }

    /// Fetch each thread's newest message body so its row shows a preview
    /// snippet. Only threads whose latest message isn't already cached are
    /// fetched, grouped by mailbox over the warm session; each fetched body then
    /// moves its own thread's snippet into place, and the first open of those
    /// threads is instant. Best effort: a failure leaves the snippet empty rather
    /// than failing the sync or search that called it.
    private func backfillLatestBodies() async {
        do {
            let needing = try await store.latestMessagesNeedingBodies(accountID: account.id)
            if !needing.isEmpty {
                var bodies: [String: FetchedBody] = [:]
                for (mailbox, group) in Dictionary(grouping: needing, by: \.mailbox) {
                    guard try await stillNumbered(mailbox) else { continue }
                    let fetched = try await engine.fetchTextBodies(
                        in: mailbox,
                        messages: group.map { (id: $0.id, uid: $0.uid) }
                    )
                    for (id, body) in fetched { bodies[id] = FetchedBody(body) }
                }
                if try await store.storeBodies(bodies, accountID: account.id) {
                    try await store.rethread(accountID: account.id)
                } else {
                    try await store.refreshThreadSnippets(fromLatestMessages: Array(bodies.keys), accountID: account.id)
                }
            }
        } catch {}
    }

    /// List the server's folders and cache them, so the mailbox switcher has names
    /// and roles to show. Container-only folders (the `\Noselect` parents some
    /// servers use purely for hierarchy) are dropped; they hold no mail to browse.
    /// Roles come from each folder's RFC 6154 special-use attribute, mapped onto
    /// the domain's MailboxRole. Returns the cached set. Pure discovery: it upserts
    /// folder rows but syncs no messages, so visiting a folder still triggers its
    /// own lazy sync.
    @discardableResult
    public func discoverFolders(login: MailLogin) async throws -> [Mailbox] {
        try await engine.connect(username: account.username, login: login)
        return try await discoverFolders(on: engine)
    }

    @discardableResult
    private func discoverFolders(on engine: any IMAPTransport) async throws -> [Mailbox] {
        let mailboxes = try await engine.listMailboxes()
            .filter(\.isSelectable)
            .map { Mailbox(accountID: account.id, name: $0.name, role: MailboxRole($0.specialUse), hierarchyDelimiter: $0.hierarchyDelimiter) }
        for mailbox in mailboxes {
            try await store.upsert(mailbox)
        }
        try await store.pruneMailboxes(accountID: account.id, keeping: Set(mailboxes.map(\.name)))
        return mailboxes
    }

    /// Load a full conversation for display, fetching any message bodies that
    /// aren't cached yet and storing them. The first open pulls the text parts
    /// over the warm session (one mailbox select, one pipelined burst); later
    /// opens read straight from the store with no network. Returns nil if the
    /// thread is unknown.
    ///
    /// The login is per call for the same reason as `syncInbox`: it lives in
    /// the Keychain (M4) or the in-memory session, never on this service.
    public func loadConversation(id: String, login: MailLogin) async throws -> Thread? {
        let targets = try await store.messagesNeedingBodies(threadID: id, accountID: account.id)
        var threadID = id
        if !targets.isEmpty {
            try await engine.connect(username: account.username, login: login)
            var bodies: [String: FetchedBody] = [:]
            for (mailbox, group) in Dictionary(grouping: targets, by: \.mailbox) {
                guard try await stillNumbered(mailbox) else { continue }
                let fetched = try await engine.fetchTextBodies(
                    in: mailbox,
                    messages: group.map { (id: $0.id, uid: $0.uid) }
                )
                for (id, body) in fetched { bodies[id] = FetchedBody(body) }
            }
            // A newly read invitation may fold this thread into its meeting's
            // conversation under another id; follow one of its messages there.
            if try await store.storeBodies(bodies, accountID: account.id) {
                try await store.rethread(accountID: account.id)
                if let anyMessage = targets.first?.id, let moved = try await store.threadID(ofMessage: anyMessage, accountID: account.id) {
                    threadID = moved
                }
            }
        }
        return try await store.thread(id: threadID, accountID: account.id)
    }

    /// Fetch one message's HTML for the Web View, by message id, with its inline
    /// images resolved to bytes. Resolves the message's server reference from the
    /// store, then pulls the HTML part and any `cid:`-referenced images over the
    /// warm session. Returns nil when the message is unknown, purely local, or
    /// carries no HTML. The login is per call, as elsewhere.
    public func fetchHTMLBody(messageID: String, login: MailLogin) async throws -> WebViewBody? {
        guard let ref = try await store.contentRef(id: messageID, accountID: account.id) else { return nil }
        try await engine.connect(username: account.username, login: login)
        guard let body = try await engine.fetchHTMLBody(in: ref.mailbox, uid: ref.uid) else { return nil }
        return WebViewBody(
            html: body.html,
            inlineImages: body.images.map {
                InlineImage(contentID: $0.contentID, mimeType: $0.mimeType, data: $0.data)
            }
        )
    }

    /// Fetch and decode one attachment's bytes, by message id and MIME part id,
    /// over the warm session, for opening it in a preview. Resolves the message's
    /// server reference from the store, then pulls just that part. Returns nil when
    /// the message is unknown or purely local (no UID, so nothing to fetch); a
    /// missing part or undecodable bytes throw from the engine. The login is per
    /// call, as elsewhere.
    public func fetchAttachment(messageID: String, partID: String, login: MailLogin) async throws -> Data? {
        guard let ref = try await store.contentRef(id: messageID, accountID: account.id) else { return nil }
        try await engine.connect(username: account.username, login: login)
        return try await engine.fetchAttachment(in: ref.mailbox, uid: ref.uid, partID: partID)
    }

    /// Send a composed draft, then make it visible immediately.
    ///
    /// The SMTP send is the gate: if it throws, nothing was delivered and nothing
    /// is stored, so the caller can let the user retry the same draft (its reused
    /// Message-ID keeps a retry from doubling). Once the send succeeds the message
    /// is delivered, so the optimistic local copy is inserted and the thread
    /// recomputed even if the rest fails, and the bubble appears at once.
    ///
    /// The Sent copy and the answered flag that follow are best effort (see
    /// `finishSend`).
    public func send(_ draft: OutgoingDraft, login: MailLogin) async throws {
        try await transmit(draft, login: login)
        try await recordLocal(draft, state: .sent)
        await finishSend(draft, login: login)
    }

    /// The SMTP send on its own: the gate. Throws on any failure, having stored
    /// nothing, so the caller decides whether to record a failed bubble (a reply,
    /// shown in its open thread) or simply surface the error (a new message or
    /// forward, whose composer stays open to retry). A success means the mail was
    /// delivered; the caller then records the local copy and the Sent copy.
    public func transmit(_ draft: OutgoingDraft, login: MailLogin) async throws {
        try await sender.send(draft.outgoingMessage, username: account.username, login: login)
    }

    /// File the optimistic local copy of a sent or failed message into the local
    /// Sent mailbox and recompute the thread, so the bubble appears at once. The
    /// `state` is stamped on the copy: `.sent` once delivered, `.failed` when the
    /// transmit threw. Re-recording the same draft (a retry) upserts the one row
    /// by its Message-ID, so a failed bubble flips to sent in place rather than
    /// doubling. Inline-rendered bytes (images, voice memos) are stashed in the
    /// cache, keyed by the copy's display id, so the bubble shows or plays them
    /// before the Sent re-sync supplies a part section to fetch by.
    public func recordLocal(_ draft: OutgoingDraft, state: SendState) async throws {
        var local = draft.localMessage
        local.sendState = state
        let sent = try await cachedFolder(role: .sent) ?? Self.fallbackSentMailbox
        try await store.upsert(Mailbox(accountID: account.id, name: sent, role: .sent))
        try await store.save([local], accountID: account.id, mailboxName: sent)
        try await store.rethread(accountID: account.id)

        // Inline-rendered attachments (images, voice memos) are stashed so the
        // bubble can show or play them before the Sent re-sync supplies a part
        // section to fetch by.
        for (index, attachment) in draft.attachments.enumerated() {
            let type = attachment.mimeType.lowercased()
            guard type.hasPrefix("image/") || type.hasPrefix("audio/") || type.hasPrefix("video/") else { continue }
            let entry = AttachmentCache.Entry(
                accountID: account.id, messageID: local.id, index: index,
                filename: attachment.filename, mimeType: attachment.mimeType
            )
            AttachmentCache.save(attachment.data, as: entry)
        }
    }

    /// The server-side bookkeeping after a message is delivered, best effort, so a
    /// failure here never reports mail that did send as unsent. A copy goes to the
    /// server's Sent folder unless the provider files one itself (Gmail and
    /// Outlook do, for mail sent through their SMTP), carrying the same Message-ID
    /// as the SMTP send so the server copy and the local copy reconcile to one row. A reply also sets `\Answered` on the message it answers; a
    /// reaction does not, since it is not an answer.
    public func finishSend(_ draft: OutgoingDraft, login: MailLogin) async {
        let filesCopy = !ProviderPresets.filesSentCopy(forIMAPHost: account.imapHost)
        if filesCopy {
            try? await store.holdForSent(draft, accountID: account.id)
        }
        do {
            try await engine.connect(username: account.username, login: login)
            if filesCopy {
                try await engine.saveToSent(draft.outgoingMessage)
                try? await store.releaseFromSent(messageID: draft.messageID, accountID: account.id)
            }
            if draft.reaction == nil,
               let target = draft.inReplyTo,
               let ref = try await store.messageRef(id: "mid:\(target)", accountID: account.id) {
                try await engine.setAnswered(in: ref.mailbox, uids: [ref.uid])
            }
        } catch {
            // The mail was sent and is shown locally. A Sent copy not yet saved
            // is held for the next sync; a missing answered flag is a
            // reconciliation detail, not a send failure.
        }
    }

    /// Save a composed draft to the server's Drafts folder and file an optimistic
    /// local copy so it shows in Drafts at once. APPEND is the gate, mirroring how
    /// the SMTP send gates `send`: if it throws, nothing was stored, so the caller
    /// can let the user retry the same draft. On success the local copy is inserted
    /// (or refreshed, when editing) and the thread recomputed.
    ///
    /// Editing is implicit in the Message-ID. A prior copy of this draft is the
    /// local row already keyed by its id; reading that row's UID gives the server
    /// copy to expunge after the new one lands, so an edit replaces rather than
    /// stacks. A nil prior UID (first save, or one never learned because the server
    /// lacks UIDPLUS and Drafts hasn't synced since) skips the expunge, leaving the
    /// old copy to be reconciled on the next Drafts sync. Returns the new server
    /// UID when the server reported one, else nil.
    @discardableResult
    public func saveDraft(_ draft: OutgoingDraft, login: MailLogin) async throws -> UInt32? {
        try await engine.connect(username: account.username, login: login)
        let newUID = try await engine.saveToDrafts(draft.outgoingMessage)
        let drafts = try await engine.draftsMailbox()

        try await store.upsert(Mailbox(accountID: account.id, name: drafts, role: .drafts))
        try await store.save([draft.draftLocalMessage(uid: newUID)], accountID: account.id, mailboxName: drafts)
        try await store.rethread(accountID: account.id)
        return newUID
    }

    /// Save a reply that never went out to the server's Drafts folder, then drop it
    /// from the outbox and its bubble from the conversation. The next Drafts sync
    /// brings the draft in; filed here it would move with the conversation.
    func keepInDrafts(_ draft: OutgoingDraft, login: MailLogin) async throws {
        try await engine.connect(username: account.username, login: login)
        _ = try await engine.saveToDrafts(draft.outgoingMessage)
        try await store.releaseFromRetry(messageID: draft.messageID, accountID: account.id)
        try await store.deleteMessages(ids: [draft.localMessage.id], accountID: account.id)
    }

    /// Delete a draft: expunge its server copy from Drafts and drop the local copy,
    /// then rethread so it leaves the Drafts list. Called when a draft is sent (its
    /// content now lives as a real message) or explicitly discarded.
    public func deleteDraft(_ context: DraftContext, login: MailLogin) async throws {
        try await engine.connect(username: account.username, login: login)
        try await engine.removeDraft(messageID: context.messageID)
        try await store.deleteThreads(threadIDs: [context.threadID], accountID: account.id)
        try await store.rethread(accountID: account.id)
    }

    /// Mark conversations read or unread: set or clear `\Seen` on their messages on
    /// the server, one call per folder however many threads are selected, then
    /// update the local store and rethread once so the unread state follows. The
    /// server update is skipped when no message is server-backed (purely local
    /// conversations).
    public func setRead(threadIDs: [String], seen: Bool, login: MailLogin) async throws {
        guard seen else {
            try await markUnread(threadIDs: threadIDs, login: login)
            return
        }
        try await applyToServer(threadIDs: threadIDs, login: login) { mailbox, uids in
            try await self.engine.setSeen(seen, in: mailbox, uids: uids)
        }
        try await store.setSeen(seen, threadIDs: threadIDs, accountID: account.id)
        try await store.rethread(accountID: account.id)
    }

    /// Mark Unread: each conversation's newest message from someone else becomes
    /// unread, so the conversation counts as unread and the user's own mail is
    /// left as it was.
    private func markUnread(threadIDs: [String], login: MailLogin) async throws {
        let chosen = try await store.newestFromOthers(
            threadIDs: threadIDs, accountID: account.id, account: account.trustAccount
        )
        let onServer = chosen.compactMap { ref in ref.uid.map { (uid: $0, mailbox: ref.mailbox) } }
        if !onServer.isEmpty {
            try await engine.connect(username: account.username, login: login)
            for (mailbox, group) in Dictionary(grouping: onServer, by: \.mailbox) {
                guard try await stillNumbered(mailbox) else { continue }
                try await engine.setSeen(false, in: mailbox, uids: group.map(\.uid))
            }
        }
        try await store.setSeen(false, messageIDs: chosen.map(\.id), accountID: account.id)
        try await store.rethread(accountID: account.id)
    }

    /// Mark individual messages read, on the server and locally, for a
    /// conversation read message by message as each comes into view.
    public func markSeen(messageIDs: [String], login: MailLogin) async throws {
        var refs: [(id: String, uid: UInt32, mailbox: String)] = []
        for id in messageIDs {
            if let ref = try await store.messageRef(id: id, accountID: account.id) {
                refs.append((id, ref.uid, ref.mailbox))
            }
        }
        if !refs.isEmpty {
            try await engine.connect(username: account.username, login: login)
            for (mailbox, group) in Dictionary(grouping: refs, by: \.mailbox) {
                guard try await stillNumbered(mailbox) else { continue }
                try await engine.setSeen(true, in: mailbox, uids: group.map(\.uid))
            }
        }
        try await store.setSeen(true, messageIDs: messageIDs, accountID: account.id)
        try await store.rethread(accountID: account.id)
    }

    /// Flag or unflag conversations, mirroring `setRead`.
    public func setFlagged(threadIDs: [String], flagged: Bool, login: MailLogin) async throws {
        try await applyToServer(threadIDs: threadIDs, login: login) { mailbox, uids in
            try await self.engine.setFlagged(flagged, in: mailbox, uids: uids)
        }
        try await store.setFlagged(flagged, threadIDs: threadIDs, accountID: account.id)
        try await store.rethread(accountID: account.id)
    }

    private func applyToServer(
        threadIDs: [String],
        login: MailLogin,
        _ operation: (_ mailbox: String, _ uids: [UInt32]) async throws -> Void
    ) async throws {
        let refs = try await store.messageRefs(threadIDs: threadIDs, accountID: account.id)
        guard !refs.isEmpty else { return }
        try await engine.connect(username: account.username, login: login)
        for (mailbox, group) in Dictionary(grouping: refs, by: \.mailbox) {
            guard try await stillNumbered(mailbox) else { continue }
            try await operation(mailbox, group.map(\.uid))
        }
    }

    /// Whether the server still numbers `mailbox` the way the store last saw it.
    /// After a renumber (a new UIDVALIDITY) a cached UID can name another
    /// message, so nothing is done there until the next sync rebuilds the folder.
    /// A folder the server no longer has is left to the call that follows, which
    /// reports it the way it always does.
    private func stillNumbered(_ mailbox: String, on server: (any IMAPTransport)? = nil) async throws -> Bool {
        guard let cached = try await store.uidValidity(accountID: account.id, mailboxName: mailbox) else {
            return true
        }
        do {
            return try await Int64((server ?? engine).uidValidity(in: mailbox)) == cached
        } catch MailEngineError.mailboxNotFound {
            return true
        }
    }

    /// Trash conversations: their server-backed messages go to the server's
    /// Trash, then the local copies are dropped. See `relocate` for the batching
    /// and the partial-failure rule.
    public func trash(threadIDs: [String], fromSent: Bool = false, login: MailLogin) async throws {
        try await relocate(threadIDs: threadIDs, fromSent: fromSent, login: login) { mailbox, uids in
            try await self.engine.trash(in: mailbox, uids: uids)
        }
    }

    /// Move conversations' server-backed messages to `destination`. The
    /// destination folder shows them on its next sync (a moved message gets a new
    /// UID there, so it is re-fetched rather than carried over with a stale one).
    public func move(threadIDs: [String], to destination: String, fromSent: Bool = false, login: MailLogin) async throws {
        try await relocate(threadIDs: threadIDs, fromSent: fromSent, login: login) { mailbox, uids in
            try await self.engine.move(in: mailbox, uids: uids, to: destination)
        }
    }

    /// Archive conversations: the server's Archive folder (resolved by the
    /// engine), read state preserved.
    public func archive(threadIDs: [String], fromSent: Bool = false, login: MailLogin) async throws {
        try await relocate(threadIDs: threadIDs, fromSent: fromSent, login: login) { mailbox, uids in
            try await self.engine.archive(in: mailbox, uids: uids)
        }
    }

    /// Mark conversations as junk: the server's Junk folder (resolved by the
    /// engine, with a name fallback).
    public func junk(threadIDs: [String], fromSent: Bool = false, login: MailLogin) async throws {
        if let samples = try? await store.junkSamples(threadIDs: threadIDs, accountID: account.id) {
            await train(samples, as: .junk, login: login)
        }
        try await relocate(threadIDs: threadIDs, fromSent: fromSent, login: login) { mailbox, uids in
            try await self.engine.markJunk(in: mailbox, uids: uids)
        }
    }

    /// Not Junk: the conversations' messages train the filter as good, and those
    /// filed in the Junk folder move back to INBOX. In any other folder it only
    /// trains.
    public func notJunk(threadIDs: [String], login: MailLogin) async throws {
        if let samples = try? await store.junkSamples(threadIDs: threadIDs, accountID: account.id) {
            await train(samples, as: .good, login: login)
        }
        guard let junkFolder = try await store.mailboxName(role: .junk, accountID: account.id) else { return }
        let inJunk = try await store.messageRefs(threadIDs: threadIDs, accountID: account.id).filter { $0.mailbox == junkFolder }
        guard !inJunk.isEmpty else { return }
        try await engine.connect(username: account.username, login: login)
        guard try await stillNumbered(junkFolder) else { throw FolderRenumbered(mailbox: junkFolder) }
        try await engine.move(in: junkFolder, uids: inJunk.map(\.uid), to: Self.inboxMailbox)
        try await store.deleteMessages(ids: inJunk.map(\.id), accountID: account.id)
        try await store.rethread(accountID: account.id)
    }

    /// The shared shape of trash, move, archive, and junk. Every selected
    /// conversation's messages are gathered and `move` is applied once per folder
    /// they sit in, so a selection of any size costs one server command per
    /// folder rather than one per conversation. The local copies dropped
    /// afterwards are the messages the server accepted, so the list never
    /// disagrees with the server. A folder's refusal doesn't stop the others; the
    /// first refusal is rethrown once the store reflects what did move. Messages
    /// with no server copy (a never-delivered bubble) are simply dropped. A true
    /// rollback would need the destination UIDs, which the engine doesn't return,
    /// so a half-applied move is reported rather than reversed.
    ///
    /// The user's own messages stay in Sent, as they do in zirbe-desktop, unless
    /// the conversation was picked there (`fromSent`) or has no message in any
    /// other folder.
    private func relocate(
        threadIDs: [String],
        fromSent: Bool,
        login: MailLogin,
        _ move: (_ mailbox: String, _ uids: [UInt32]) async throws -> Void
    ) async throws {
        let held = try await store.messageRefs(threadIDs: threadIDs, accountID: account.id)
        let sent = fromSent ? nil : try await store.mailboxName(role: .sent, accountID: account.id)
        let filedElsewhere = Set(held.filter { $0.mailbox != sent }.map(\.threadID))
        let staysInSent = { (mailbox: String, threadID: String) in mailbox == sent && filedElsewhere.contains(threadID) }
        let refs = held.filter { !staysInSent($0.mailbox, $0.threadID) }
        let kept = held.filter { staysInSent($0.mailbox, $0.threadID) }.map(\.id)
        var accepted: [String] = []
        var refusal: Error?
        if !refs.isEmpty {
            try await engine.connect(username: account.username, login: login)
            for (mailbox, group) in Dictionary(grouping: refs, by: \.mailbox) {
                do {
                    guard try await stillNumbered(mailbox) else { throw FolderRenumbered(mailbox: mailbox) }
                    try await move(mailbox, group.map(\.uid))
                    accepted += group.map(\.id)
                } catch {
                    refusal = refusal ?? error
                }
            }
        }
        if refusal == nil {
            try await store.deleteThreads(threadIDs: threadIDs, keeping: kept, accountID: account.id)
        } else {
            try await store.deleteMessages(ids: accepted, accountID: account.id)
        }
        try await store.rethread(accountID: account.id)
        if let refusal { throw refusal }
    }

    /// Move any INBOX mail from a blocked sender to the server's Junk folder and
    /// drop the local copies, so a blocked sender's mail never surfaces in the
    /// inbox. Reuses the same server move as `junk`. The engine is already
    /// connected by the surrounding reconcile; the caller rethreads after.
    private func enforceBlocklist() async throws {
        let refs = try await store.blockedInboxRefs(accountID: account.id)
        guard !refs.isEmpty else { return }
        try await engine.markJunk(in: Self.inboxMailbox, uids: refs.map(\.uid))
        try await store.deleteMessages(ids: refs.map(\.id), accountID: account.id)
    }

    // MARK: Junk filter

    private static let filterBatch = 100
    private static let firstTraining = 500
    private static let settled: TimeInterval = 24 * 60 * 60

    /// Read the text part of each inbox message, and of each junk folder message
    /// from others, that holds no tokens yet, and store its tokens. Best effort: a
    /// message left without is read again by the next sync.
    private func readJunkTokens(of envelopes: [MailEnvelope], in mailbox: String) async {
        let judged = envelopes.filter { envelope in
            envelope.uid != nil
                && (mailbox == Self.inboxMailbox || account.isFromOthers(AddressParser.parseList(envelope.from).first?.address))
        }
        var byID: [String: MailEnvelope] = [:]
        for envelope in judged { byID[Message(envelope, in: mailbox).id] = envelope }
        guard let lacking = try? await store.messageIDsLackingJunkTokens(Array(byID.keys), accountID: account.id),
              !lacking.isEmpty
        else { return }
        let wanted = lacking.compactMap { id in byID[id].map { (id: id, envelope: $0) } }
        for start in stride(from: 0, to: wanted.count, by: Self.filterBatch) {
            let batch = Array(wanted[start..<min(start + Self.filterBatch, wanted.count)])
            let htmlWanted = Set(batch.compactMap { entry in
                mailbox == Self.inboxMailbox && account.isFromOthers(AddressParser.parseList(entry.envelope.from).first?.address)
                    && !MessageKind.facts(of: entry.envelope).newsletter
                    && entry.envelope.parts.contains { $0.mimeType == "text/html" && $0.disposition != "attachment" }
                    ? entry.envelope.uid : nil
            })
            guard let parts = try? await engine.fetchFilterParts(
                in: mailbox, uids: batch.compactMap(\.envelope.uid), wholeHTMLFor: htmlWanted
            ) else { return }
            let tokens = Dictionary(uniqueKeysWithValues: batch.map { entry in
                (entry.id, JunkText.tokens(of: entry.envelope, part: entry.envelope.uid.flatMap { parts[$0] }))
            })
            try? await store.setJunkTokens(tokens, accountID: account.id)
            var verdicts: [String: Bool] = [:]
            for entry in batch {
                guard let uid = entry.envelope.uid, htmlWanted.contains(uid), let part = parts[uid] else { continue }
                verdicts[entry.id] = part.wholeHTML.map { designed(html: $0) } ?? false
            }
            try? await store.setDesigned(verdicts, accountID: account.id)
        }
    }

    /// Fill in the tokens of messages from others that hold none, from the server.
    /// Best effort: a failure leaves the messages as they were.
    private func withTokens(_ samples: [Message], login: MailLogin) async -> [Message] {
        let missing = samples.filter { $0.junkTokens.isEmpty && account.isFromOthers($0.from?.address) }
        guard !missing.isEmpty else { return samples }
        var filled = samples
        do {
            try await engine.connect(username: account.username, login: login)
            for (mailbox, group) in Dictionary(grouping: missing, by: { $0.mailboxName ?? Self.inboxMailbox }) {
                guard try await stillNumbered(mailbox) else { continue }
                let uids = group.compactMap(\.uid)
                let envelopes = try await engine.fetchEnvelopes(in: mailbox, uids: uids, calendarsHeld: [])
                let parts = try await engine.fetchFilterParts(in: mailbox, uids: uids)
                var tokens: [String: [String]] = [:]
                for envelope in envelopes {
                    tokens[Message(envelope, in: mailbox).id] = JunkText.tokens(of: envelope, part: envelope.uid.flatMap { parts[$0] })
                }
                try await store.setJunkTokens(tokens, accountID: account.id)
                for index in filled.indices {
                    if let found = tokens[filled[index].id] { filled[index].junkTokens = found }
                }
            }
        } catch {
            Self.log.error("Junk filter tokens were not read: \(error)")
        }
        return filled
    }

    private func train(_ samples: [Message], as junkClass: JunkClass, login: MailLogin) async {
        let held = await withTokens(samples, login: login)
        let items = held
            .filter { !$0.junkTokens.isEmpty && account.isFromOthers($0.from?.address) }
            .map { JunkTraining(key: $0.junkKey, tokens: $0.junkTokens, junkClass: junkClass) }
        do {
            try await junkFilter.train(items)
        } catch {
            Self.log.error("The junk filter was not saved: \(error)")
        }
    }

    /// Start training the device's filter, once per account, on the newest mail
    /// of its Junk folder (as junk) and of its inbox (as good): never the user's
    /// own mail, mail from a sender that draws a warning, blocked senders, or
    /// mail that arrived within the last day. It runs as a task of its own, on a
    /// connection of its own that is closed when it ends, so it never waits for or
    /// shares a selected folder with anything the user does. At most one runs at a
    /// time. Each batch is trained and saved as it is read; the account is marked
    /// trained only when both folders were read. A cancelled run can start again; a
    /// failed one is not repeated in this session.
    public func startFirstTraining(login: MailLogin) {
        guard trainingTask == nil, !trainingFailed, let trainingEngine else { return }
        trainingTask = Task { [self] in
            await trainFirst(on: trainingEngine(), login: login)
            await judgeDesigned(on: trainingEngine(), login: login)
            trainingTask = nil
        }
    }

    private static let designedBatch = 100

    /// Judge, once, the inbox mail from others cached before designed mail was
    /// judged, a batch at a time on the training connection: mail with no HTML
    /// body is settled without a download, list mail is left alone. A message
    /// whose part the server no longer holds or that is too large is judged not
    /// designed. Best effort: a failure ends the pass and the next session resumes.
    private func judgeDesigned(on engine: any IMAPTransport, login: MailLogin) async {
        do {
            let pending = try await store.designedToJudge(accountID: account.id, limit: Self.designedBatch)
            guard !pending.isEmpty else { return }
            try await engine.connect(username: account.username, login: login)
            guard try await stillNumbered(Self.inboxMailbox, on: engine) else { return await engine.disconnect() }
            var batch = pending
            while !batch.isEmpty {
                try Task.checkCancellation()
                let mine = batch.filter { !account.isFromOthers($0.from) }
                let asked = batch.filter { account.isFromOthers($0.from) }
                let parts = try await engine.fetchFilterParts(in: Self.inboxMailbox, uids: asked.map(\.uid), wholeHTMLFor: Set(asked.map(\.uid)))
                var verdicts = Dictionary(uniqueKeysWithValues: mine.map { ($0.id, false) })
                for entry in asked {
                    verdicts[entry.id] = parts[entry.uid]?.wholeHTML.map { designed(html: $0) } ?? false
                }
                try await store.setDesigned(verdicts, accountID: account.id)
                batch = try await store.designedToJudge(accountID: account.id, limit: Self.designedBatch)
            }
        } catch {
            if !(error is CancellationError || Task.isCancelled) {
                Self.log.error("Designed mail was not judged: \(error)")
            }
        }
        await engine.disconnect()
    }

    public func waitForFirstTraining() async {
        await trainingTask?.value
    }

    public func cancelFirstTraining() async {
        let task = trainingTask
        task?.cancel()
        await task?.value
    }

    private func trainFirst(on engine: any IMAPTransport, login: MailLogin) async {
        do {
            if await junkFilter.takeLoss() { try await store.clearJunkTrained() }
            guard try await !store.isJunkTrained(accountID: account.id) else { return }
            try await engine.connect(username: account.username, login: login)
            var junkFolder = try await store.mailboxName(role: .junk, accountID: account.id)
            if junkFolder == nil {
                try await discoverFolders(on: engine)
                junkFolder = try await store.mailboxName(role: .junk, accountID: account.id)
            }
            let blocked = Set(try await store.blockedSenders(accountID: account.id))
            if let junkFolder {
                try await trainFolder(junkFolder, on: engine) { entries in
                    entries.map { JunkTraining(key: $0.message.junkKey, tokens: $0.tokens, junkClass: .junk) }
                }
            }
            try await trainFolder(Self.inboxMailbox, on: engine) { entries in
                let warned = self.senderWarned(entries.map(\.message))
                let now = Date()
                return zip(entries, warned).compactMap { entry, warned in
                    guard !warned, entry.message.from.map({ blocked.contains($0.address.lowercased()) }) != true,
                          let arrived = entry.message.arrived, now.timeIntervalSince(arrived) >= Self.settled
                    else { return nil }
                    return JunkTraining(key: entry.message.junkKey, tokens: entry.tokens, junkClass: .good)
                }
            }
            try Task.checkCancellation()
            try await junkFilter.save()
            try await store.setJunkTrained(true, accountID: account.id)
        } catch {
            if !(error is CancellationError || Task.isCancelled) {
                trainingFailed = true
                Self.log.error("First junk training did not finish: \(error)")
            }
        }
        await engine.disconnect()
    }

    private func trainFolder(
        _ mailbox: String,
        on engine: any IMAPTransport,
        items: ([(message: Message, tokens: [String])]) -> [JunkTraining]
    ) async throws {
        let held = try await store.heldCalendars(accountID: account.id, mailboxName: mailbox)
        let envelopes = try await engine.fetchRecentEnvelopes(in: mailbox, limit: Self.firstTraining, calendarsHeld: Set(held.keys))
            .filter { account.isFromOthers(AddressParser.parseList($0.from).first?.address) }
        for start in stride(from: 0, to: envelopes.count, by: Self.filterBatch) {
            try Task.checkCancellation()
            let batch = Array(envelopes[start..<min(start + Self.filterBatch, envelopes.count)])
            let parts = try await engine.fetchFilterParts(in: mailbox, uids: batch.compactMap(\.uid))
            let entries = batch.map { envelope in
                (message: Message(envelope, in: mailbox), tokens: JunkText.tokens(of: envelope, part: envelope.uid.flatMap { parts[$0] }))
            }
            try await junkFilter.train(items(entries), keepingTrained: true)
        }
    }

    private func senderWarned(_ messages: [Message]) -> [Bool] {
        let person = { (participant: Participant) in TrustPerson(address: participant.address, claimed: participant.claimedName) }
        let conversations = messages.enumerated().map { index, message in
            TrustConversation(id: String(index), members: [], messages: [TrustMessage(
                from: message.from.map(person),
                to: message.to.map(person),
                cc: message.cc.map(person),
                replyTo: message.replyTo.map(person),
                subject: message.subject ?? "",
                date: message.date?.timeIntervalSince1970 ?? 0,
                isListMail: message.isListMail,
                mailingList: message.mailingList.map { TrustMailingList(id: $0.id, name: $0.name, post: $0.post) }
            )])
        }
        let judged = Trust(lists: TrustLists(), book: [], accounts: [account.trustAccount]).judge(conversations)
        return judged.conversations.map { conversation in
            conversation.messages.contains { message in message.warnings.contains { $0 != .fakeReply } }
        }
    }

    /// Begin watching the inbox for server-side changes, yielding once per change
    /// so the caller can re-sync (IMAP IDLE). Connects first, since the dedicated
    /// IDLE connection reuses the session's authentication. Thin pass-through to
    /// the engine; the login is per call as everywhere else.
    public func watchInbox(login: MailLogin, mailbox: String = "INBOX") async throws -> AsyncStream<Void> {
        try await engine.connect(username: account.username, login: login)
        return try await engine.idleChanges(in: mailbox)
    }

    /// Stop watching the inbox and tear down the IDLE connection.
    public func stopWatching() async {
        await engine.stopIdle()
    }

    /// Close the warm session and forget the login. Call on sign-out.
    public func disconnect() async {
        trainingTask?.cancel()
        await engine.disconnect()
    }

    /// The privileged folder synced on launch, watched over IDLE, and polled in
    /// the background; the only folder the notification high-water mark tracks.
    /// Matches `MailStore`'s own INBOX scope for that mark.
    private static let inboxMailbox = "INBOX"

    private static let fallbackSentMailbox = "Sent"

    private func cachedFolder(role: MailboxRole) async throws -> String? {
        try await store.mailboxes(accountID: account.id).first { $0.role == role }?.name
    }
}

extension FetchedBody {
    /// A transport body on its way into the store: the calendar part, when
    /// present, is parsed here, at the one seam where ZirbeMail's text becomes
    /// the domain's value.
    init(_ body: MessageBody) {
        self.init(
            text: body.text,
            hasHTML: body.hasHTML,
            attachments: body.attachments.map(MessageAttachment.init),
            invite: body.calendar.flatMap { InviteParser.parse(iCalendar: $0) },
            designed: body.html.map { ZirbeTrust.designed(html: $0) }
        )
    }
}

/// Map the transport layer's special-use enum onto the domain's MailboxRole. The
/// two intentionally mirror each other (ZirbeMail can't see ZirbeCore's type, so
/// it carries its own); this is the one place that bridges them, in ZirbeCore,
/// which is allowed to depend on ZirbeMail.
extension MailboxRole {
    init?(_ specialUse: MailboxSpecialUse?) {
        switch specialUse {
        case .inbox: self = .inbox
        case .sent: self = .sent
        case .drafts: self = .drafts
        case .trash: self = .trash
        case .archive: self = .archive
        case .junk: self = .junk
        case nil: return nil
        }
    }
}

/// A change refused because the server renumbered the folder since the last
/// sync; it can be tried again once a sync has rebuilt the folder.
public struct FolderRenumbered: Error, LocalizedError {
    public let mailbox: String

    public var errorDescription: String? {
        "The \(mailbox) folder changed on the server. Try again once Zirbe has checked for mail."
    }
}
