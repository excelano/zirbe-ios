// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)
//
// An in-memory IMAP server for tests: mailboxes as UID maps with a UIDVALIDITY
// each, the operations SyncService performs applied to them the way a real
// server would (a move takes the message out of one folder and gives it a fresh
// UID in another; a seen flag lands on the envelope), and a log of every call so
// a test can assert what reached the server and in what order. Any operation can
// be told to fail, once or until told otherwise, to drive the error paths.

import Foundation
import ZirbeMail

actor FakeMailServer: IMAPTransport {
    /// One server folder. `messages` is keyed by UID; UIDs are issued by
    /// `nextUID` and never reused, matching IMAP's rule.
    struct Folder {
        var info: MailboxInfo
        var uidValidity: UInt32
        var nextUID: UInt32 = 1
        var messages: [UInt32: MailEnvelope] = [:]
        var bodies: [UInt32: MessageBody] = [:]
        var htmlBodies: [UInt32: HTMLBody] = [:]
        /// Attachment bytes keyed by "uid/partID".
        var attachments: [String: Data] = [:]
    }

    /// The operations a test can fail, and the log records.
    enum Operation: Hashable {
        case connect, fetchRecentEnvelopes, fetchEnvelopes, searchMessageIDs, mailboxState, searchEnvelopes, listMailboxes, sentMailbox, draftsMailbox, fetchTextBodies
        case fetchHTMLBody, fetchFilterParts, fetchAttachment, saveToSent, saveToDrafts, removeDraft
        case setSeen, setFlagged, setAnswered, idleChanges, trash, move, archive, markJunk
    }

    /// A call as the server saw it, for order and argument assertions.
    enum Call: Hashable {
        case connect(username: String)
        case fetchRecentEnvelopes(mailbox: String, limit: Int)
        case fetchEnvelopes(mailbox: String, uids: [UInt32])
        case searchMessageIDs(mailbox: String, messageIDs: [String])
        case mailboxState(mailbox: String)
        case searchEnvelopes(mailbox: String, text: String, limit: Int)
        case listMailboxes
        case sentMailbox
        case draftsMailbox
        case fetchTextBodies(mailbox: String, uids: [UInt32])
        case fetchHTMLBody(mailbox: String, uid: UInt32)
        case fetchAttachment(mailbox: String, uid: UInt32, partID: String)
        case saveToSent(messageID: String)
        case saveToDrafts(messageID: String)
        case removeDraft(messageID: String)
        case setSeen(Bool, mailbox: String, uids: [UInt32])
        case setFlagged(Bool, mailbox: String, uids: [UInt32])
        case setAnswered(mailbox: String, uids: [UInt32])
        case idleChanges(mailbox: String)
        case stopIdle
        case trash(mailbox: String, uids: [UInt32])
        case move(mailbox: String, uids: [UInt32], to: String)
        case archive(mailbox: String, uids: [UInt32])
        case markJunk(mailbox: String, uids: [UInt32])
        case disconnect
    }

    /// The error a scripted failure throws, naming the operation so a test can
    /// tell a scripted failure from a real bug in the fake.
    struct ScriptedFailure: Error, Equatable {
        let operation: Operation
    }

    private(set) var folders: [String: Folder] = [:]
    private(set) var calls: [Call] = []
    /// The credentials of the current session; nil when disconnected.
    private(set) var session: (username: String, password: String)?
    /// Every message appended by `saveToSent`, in order.
    private(set) var sentCopies: [OutgoingMessage] = []
    private(set) var calendarDownloads = 0
    /// Every filter-part fetch, kept apart from `calls`.
    private(set) var filterFetches: [(mailbox: String, uids: [UInt32])] = []
    private(set) var wholeHTMLRequests: [Set<UInt32>] = []
    private var filterParts: [String: [UInt32: FilterPart]] = [:]

    private var failOnce: Set<Operation> = []
    private var failAlways: Set<Operation> = []
    private var failAfter: [Operation: Int] = [:]
    /// Standing failures scoped to one folder, for a thread that spans several.
    private var failInFolder: [Operation: Set<String>] = [:]
    private var idle: AsyncStream<Void>.Continuation?
    private var rejectsPassword = false
    private var isBusy = false
    private var holdingMailboxState = false
    private var heldMailboxState: CheckedContinuation<Void, Never>?
    private var holdingConnect = false
    private var heldConnect: CheckedContinuation<Void, Never>?
    private var holdingStopIdle = false
    private var heldStopIdle: CheckedContinuation<Void, Never>?

    /// A server with the standard special-use folders present and empty. The
    /// UIDVALIDITY seeds differ per folder so a test can't confuse them.
    init() {
        var validity: UInt32 = 1000
        for (name, use) in [("INBOX", MailboxSpecialUse.inbox), ("Sent", .sent), ("Drafts", .drafts),
                            ("Trash", .trash), ("Archive", .archive), ("Junk", .junk)] {
            folders[name] = Folder(info: MailboxInfo(name: name, specialUse: use), uidValidity: validity)
            validity += 1
        }
    }

    // MARK: Scripting

    /// Make the next call to `operation` throw, then behave normally.
    func failNext(_ operation: Operation) { failOnce.insert(operation) }

    /// Make every call to `operation` throw until `succeed` is called.
    func fail(_ operation: Operation) { failAlways.insert(operation) }

    /// Let `count` more calls to `operation` through, then make every call throw
    /// until `succeed` is called.
    func fail(_ operation: Operation, after count: Int) { failAfter[operation] = count }

    /// Make `operation` throw only when aimed at `mailbox`, until cleared.
    func fail(_ operation: Operation, in mailbox: String) { failInFolder[operation, default: []].insert(mailbox) }

    func rejectPassword() { rejectsPassword = true }

    func refuseConnections() { isBusy = true }

    /// Park the next sync at its first server call until `release()`.
    func holdNextSync() { holdingMailboxState = true }

    var isHoldingSync: Bool { heldMailboxState != nil }

    func holdNextConnect() { holdingConnect = true }

    var isHoldingConnect: Bool { heldConnect != nil }

    /// Take over another server's folders, so a second connection to the same
    /// mailboxes can be told apart from the first.
    func loadFolders(from other: FakeMailServer) async {
        folders = await other.folders
    }

    func holdNextStopIdle() { holdingStopIdle = true }

    var isHoldingStopIdle: Bool { heldStopIdle != nil }

    func release() {
        heldConnect?.resume()
        heldConnect = nil
        heldMailboxState?.resume()
        heldMailboxState = nil
        heldStopIdle?.resume()
        heldStopIdle = nil
    }

    /// Clear a standing failure.
    func succeed(_ operation: Operation) {
        failAlways.remove(operation)
        failAfter[operation] = nil
        failInFolder[operation] = nil
    }

    /// Add a message to a folder and return its UID. A folder unknown to the
    /// server is created as a plain user folder.
    @discardableResult
    func add(_ envelope: MailEnvelope, to mailbox: String = "INBOX", body: MessageBody? = nil, html: HTMLBody? = nil) -> UInt32 {
        ensureFolder(mailbox)
        var folder = folders[mailbox]!
        let uid = folder.nextUID
        folder.nextUID += 1
        var stored = envelope
        stored.uid = uid
        stored.sequenceNumber = UInt32(folder.messages.count + 1)
        folder.messages[uid] = stored
        if let body { folder.bodies[uid] = body }
        if let html { folder.htmlBodies[uid] = html }
        folders[mailbox] = folder
        return uid
    }

    /// Add a folder with explicit attributes (a role, a container-only flag, a
    /// delimiter), for the discovery cases the default set doesn't cover.
    func addFolder(_ info: MailboxInfo) {
        folders[info.name] = Folder(info: info, uidValidity: UInt32(2000 + folders.count))
    }

    func removeFolder(_ name: String) {
        folders[name] = nil
    }

    func removeMessage(uid: UInt32, from mailbox: String) {
        folders[mailbox]?.messages[uid] = nil
        folders[mailbox]?.bodies[uid] = nil
    }

    /// Rename a folder, keeping its role, to model a server whose special-use
    /// folders carry their own names (Gmail's `[Gmail]/Drafts`).
    func renameFolder(_ name: String, to newName: String) {
        guard var folder = folders.removeValue(forKey: name) else { return }
        folder.info.name = newName
        folders[newName] = folder
    }

    /// Store attachment bytes a later `fetchAttachment` returns.
    func addAttachment(_ data: Data, to mailbox: String, uid: UInt32, partID: String) {
        folders[mailbox]?.attachments["\(uid)/\(partID)"] = data
    }

    /// Remove a message the way another client's delete would: it vanishes from
    /// the folder and the next sync's state no longer lists it.
    func delete(uid: UInt32, from mailbox: String = "INBOX") {
        folders[mailbox]?.messages[uid] = nil
    }

    /// Renumber a folder: a new UIDVALIDITY, and every message reissued from
    /// UID 1, the way a server rebuild or migration invalidates a client's cache.
    func renumber(_ mailbox: String = "INBOX") {
        guard var folder = folders[mailbox] else { return }
        let held = folder.messages.keys.sorted().compactMap { uid in
            folder.messages[uid].map { (envelope: $0, body: folder.bodies[uid], html: folder.htmlBodies[uid]) }
        }
        folder.uidValidity += 1
        folder.messages = [:]
        folder.bodies = [:]
        folder.htmlBodies = [:]
        folder.nextUID = 1
        folders[mailbox] = folder
        for message in held { add(message.envelope, to: mailbox, body: message.body, html: message.html) }
    }

    /// Fire one IDLE change notification, if a watch is running.
    func tick() { idle?.yield() }

    var isWatching: Bool { idle != nil }

    /// The UIDs a folder holds, ascending.
    func uids(in mailbox: String) -> [UInt32] {
        folders[mailbox].map { Array($0.messages.keys).sorted() } ?? []
    }

    /// The envelopes a folder holds, in UID order.
    func messages(in mailbox: String) -> [MailEnvelope] {
        uids(in: mailbox).compactMap { folders[mailbox]?.messages[$0] }
    }

    /// The calls of one kind, in order.
    func calls(_ operation: Operation) -> [Call] {
        calls.filter { $0.operation == operation }
    }

    // MARK: IMAPTransport

    func connect(username: String, login: MailLogin) async throws {
        calls.append(.connect(username: username))
        if holdingConnect {
            holdingConnect = false
            await withCheckedContinuation { heldConnect = $0 }
        }
        let secret: String
        switch login {
        case .password(let password): secret = password
        case .accessToken(let token): secret = try await token()
        }
        if rejectsPassword { throw MailEngineError.authenticationRejected }
        if isBusy { throw MailEngineError.serverBusy }
        try check(.connect)
        session = (username, secret)
    }

    func fetchRecentEnvelopes(in mailbox: String, limit: Int, calendarsHeld: Set<UInt32>) async throws -> [MailEnvelope] {
        calls.append(.fetchRecentEnvelopes(mailbox: mailbox, limit: limit))
        try check(.fetchRecentEnvelopes)
        return fetched(messages(in: mailbox).suffix(limit), calendarsHeld: calendarsHeld)
    }

    private func fetched(_ envelopes: some Sequence<MailEnvelope>, calendarsHeld: Set<UInt32>) -> [MailEnvelope] {
        envelopes.map { envelope in
            var fetched = envelope
            for index in fetched.parts.indices where fetched.parts[index].calendar != nil {
                if calendarsHeld.contains(envelope.uid ?? 0) || (fetched.parts[index].size ?? 0) > 262_144 {
                    fetched.parts[index].calendar = nil
                } else {
                    calendarDownloads += 1
                }
            }
            return fetched
        }
    }

    func uidValidity(in mailbox: String) async throws -> UInt32 {
        guard let folder = folders[mailbox] else { throw MailEngineError.mailboxNotFound }
        return folder.uidValidity
    }

    func mailboxState(in mailbox: String) async throws -> MailboxState {
        calls.append(.mailboxState(mailbox: mailbox))
        if holdingMailboxState {
            holdingMailboxState = false
            await withCheckedContinuation { heldMailboxState = $0 }
        }
        try check(.mailboxState)
        let folder = try folder(mailbox)
        return MailboxState(uidValidity: folder.uidValidity, uids: Set(folder.messages.keys))
    }

    func fetchEnvelopes(in mailbox: String, uids: [UInt32], calendarsHeld: Set<UInt32>) async throws -> [MailEnvelope] {
        calls.append(.fetchEnvelopes(mailbox: mailbox, uids: uids))
        try check(.fetchEnvelopes)
        let wanted = Set(uids)
        return fetched(messages(in: mailbox).filter { $0.uid.map(wanted.contains) == true }, calendarsHeld: calendarsHeld)
    }

    func searchMessageIDs(in mailbox: String, messageIDs: [String]) async throws -> [UInt32] {
        calls.append(.searchMessageIDs(mailbox: mailbox, messageIDs: messageIDs))
        try check(.searchMessageIDs)
        guard folders[mailbox] != nil else { throw MailEngineError.mailboxNotFound }
        let wanted = Set(messageIDs)
        return messages(in: mailbox).filter { $0.messageID.map(wanted.contains) == true }.compactMap(\.uid)
    }

    func searchEnvelopes(in mailbox: String, text: String, limit: Int) async throws -> [MailEnvelope] {
        calls.append(.searchEnvelopes(mailbox: mailbox, text: text, limit: limit))
        try check(.searchEnvelopes)
        let folder = try folder(mailbox)
        let matches = messages(in: mailbox).filter { envelope in
            let body = envelope.uid.flatMap { folder.bodies[$0]?.text } ?? ""
            let haystack = ([envelope.subject, envelope.from, body].compactMap { $0 } + envelope.to + envelope.cc)
            return haystack.contains { $0.localizedCaseInsensitiveContains(text) }
        }
        return Array(matches.suffix(limit))
    }

    func listMailboxes() async throws -> [MailboxInfo] {
        calls.append(.listMailboxes)
        try check(.listMailboxes)
        return folders.keys.sorted().map { folders[$0]!.info }
    }

    func sentMailbox() async throws -> String {
        calls.append(.sentMailbox)
        try check(.sentMailbox)
        return folderName(for: .sent)
    }

    func fetchTextBodies(in mailbox: String, messages: [(id: String, uid: UInt32)]) async throws -> [String: MessageBody] {
        calls.append(.fetchTextBodies(mailbox: mailbox, uids: messages.map(\.uid)))
        try check(.fetchTextBodies)
        guard let folder = folders[mailbox] else { throw MailEngineError.mailboxNotFound }
        var result: [String: MessageBody] = [:]
        for (id, uid) in messages {
            if let body = folder.bodies[uid] { result[id] = body }
        }
        return result
    }

    func setFilterPart(_ part: FilterPart, in mailbox: String, uid: UInt32) {
        filterParts[mailbox, default: [:]][uid] = part
    }

    func fetchFilterParts(in mailbox: String, uids: [UInt32], wholeHTMLFor: Set<UInt32>) async throws -> [UInt32: FilterPart] {
        filterFetches.append((mailbox, uids))
        wholeHTMLRequests.append(wholeHTMLFor)
        try check(.fetchFilterParts, in: mailbox)
        guard folders[mailbox] != nil else { throw MailEngineError.mailboxNotFound }
        return filterParts[mailbox]?.filter { uids.contains($0.key) } ?? [:]
    }

    func fetchHTMLBody(in mailbox: String, uid: UInt32) async throws -> HTMLBody? {
        calls.append(.fetchHTMLBody(mailbox: mailbox, uid: uid))
        try check(.fetchHTMLBody)
        return try folder(mailbox).htmlBodies[uid]
    }

    func fetchAttachment(in mailbox: String, uid: UInt32, partID: String) async throws -> Data {
        calls.append(.fetchAttachment(mailbox: mailbox, uid: uid, partID: partID))
        try check(.fetchAttachment)
        guard let data = try folder(mailbox).attachments["\(uid)/\(partID)"] else {
            throw MailEngineError.partNotFound
        }
        return data
    }

    func saveToSent(_ outgoing: OutgoingMessage) async throws {
        calls.append(.saveToSent(messageID: outgoing.messageID))
        try check(.saveToSent)
        sentCopies.append(outgoing)
        add(envelope(for: outgoing), to: folderName(for: .sent))
    }

    func draftsMailbox() async throws -> String {
        calls.append(.draftsMailbox)
        try check(.draftsMailbox)
        return folderName(for: .drafts)
    }

    func saveToDrafts(_ outgoing: OutgoingMessage) async throws -> UInt32? {
        calls.append(.saveToDrafts(messageID: outgoing.messageID))
        try check(.saveToDrafts)
        let drafts = folderName(for: .drafts)
        let earlier = folders[drafts]?.messages.filter { $0.value.messageID == outgoing.messageID }.map(\.key) ?? []
        let uid = add(envelope(for: outgoing), to: drafts)
        for old in earlier { folders[drafts]?.messages[old] = nil }
        return uid
    }

    func removeDraft(messageID: String) async throws {
        calls.append(.removeDraft(messageID: messageID))
        try check(.removeDraft)
        let drafts = folderName(for: .drafts)
        let matching = folders[drafts]?.messages.filter { $0.value.messageID == messageID }.map(\.key) ?? []
        for uid in matching { folders[drafts]?.messages[uid] = nil }
    }

    func setSeen(_ seen: Bool, in mailbox: String, uids: [UInt32]) async throws {
        calls.append(.setSeen(seen, mailbox: mailbox, uids: uids))
        try check(.setSeen, in: mailbox)
        try setFlag("\\Seen", seen, in: mailbox, uids: uids)
    }

    func setFlagged(_ flagged: Bool, in mailbox: String, uids: [UInt32]) async throws {
        calls.append(.setFlagged(flagged, mailbox: mailbox, uids: uids))
        try check(.setFlagged, in: mailbox)
        try setFlag("\\Flagged", flagged, in: mailbox, uids: uids)
    }

    func setAnswered(in mailbox: String, uids: [UInt32]) async throws {
        calls.append(.setAnswered(mailbox: mailbox, uids: uids))
        try check(.setAnswered, in: mailbox)
    }

    func idleChanges(in mailbox: String) async throws -> AsyncStream<Void> {
        calls.append(.idleChanges(mailbox: mailbox))
        try check(.idleChanges)
        idle?.finish()
        let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        idle = continuation
        return stream
    }

    func stopIdle() async {
        calls.append(.stopIdle)
        if holdingStopIdle {
            holdingStopIdle = false
            await withCheckedContinuation { heldStopIdle = $0 }
        }
        idle?.finish()
        idle = nil
    }

    func trash(in mailbox: String, uids: [UInt32]) async throws {
        calls.append(.trash(mailbox: mailbox, uids: uids))
        try check(.trash, in: mailbox)
        try relocate(uids, from: mailbox, to: folderName(for: .trash))
    }

    func move(in mailbox: String, uids: [UInt32], to destination: String) async throws {
        calls.append(.move(mailbox: mailbox, uids: uids, to: destination))
        try check(.move, in: mailbox)
        try relocate(uids, from: mailbox, to: destination)
    }

    func archive(in mailbox: String, uids: [UInt32]) async throws {
        calls.append(.archive(mailbox: mailbox, uids: uids))
        try check(.archive, in: mailbox)
        try relocate(uids, from: mailbox, to: folderName(for: .archive))
    }

    func markJunk(in mailbox: String, uids: [UInt32]) async throws {
        calls.append(.markJunk(mailbox: mailbox, uids: uids))
        try check(.markJunk, in: mailbox)
        try relocate(uids, from: mailbox, to: folderName(for: .junk))
    }

    func disconnect() async {
        calls.append(.disconnect)
        idle?.finish()
        idle = nil
        session = nil
    }

    // MARK: Internals

    private func check(_ operation: Operation, in mailbox: String? = nil) throws {
        if failOnce.remove(operation) != nil || failAlways.contains(operation) || failAfter[operation] == 0 {
            throw ScriptedFailure(operation: operation)
        }
        failAfter[operation] = failAfter[operation].map { $0 - 1 }
        if let mailbox, failInFolder[operation]?.contains(mailbox) == true {
            throw ScriptedFailure(operation: operation)
        }
        guard operation == .connect || session != nil else { throw MailEngineError.notConnected }
    }

    private func folder(_ name: String) throws -> Folder {
        guard let folder = folders[name] else { throw FakeServerError.noSuchMailbox(name) }
        return folder
    }

    private func ensureFolder(_ name: String) {
        if folders[name] == nil {
            folders[name] = Folder(info: MailboxInfo(name: name), uidValidity: UInt32(2000 + folders.count))
        }
    }

    /// The folder carrying a special-use role, the way the engine resolves Sent
    /// and the others by attribute rather than by name.
    private func folderName(for use: MailboxSpecialUse) -> String {
        folders.values.first { $0.info.specialUse == use }?.info.name ?? use.rawValue.capitalized
    }

    private func setFlag(_ flag: String, _ on: Bool, in mailbox: String, uids: [UInt32]) throws {
        var folder = try folder(mailbox)
        for uid in uids {
            guard var envelope = folder.messages[uid] else { continue }
            envelope.flags.removeAll { $0 == flag }
            if on { envelope.flags.append(flag) }
            folder.messages[uid] = envelope
        }
        folders[mailbox] = folder
    }

    /// Move messages between folders: gone from the source, reissued a UID in
    /// the destination, as a server MOVE does.
    private func relocate(_ uids: [UInt32], from mailbox: String, to destination: String) throws {
        var source = try folder(mailbox)
        var moved: [(MailEnvelope, MessageBody?, HTMLBody?)] = []
        for uid in uids {
            guard let envelope = source.messages.removeValue(forKey: uid) else { continue }
            moved.append((envelope, source.bodies.removeValue(forKey: uid), source.htmlBodies.removeValue(forKey: uid)))
        }
        folders[mailbox] = source
        for (envelope, body, html) in moved {
            add(envelope, to: destination, body: body, html: html)
        }
    }

    /// The envelope a server would show for an appended message.
    private func envelope(for outgoing: OutgoingMessage) -> MailEnvelope {
        MailEnvelope(
            subject: outgoing.subject,
            from: outgoing.from.address,
            to: outgoing.to.map(\.address),
            cc: outgoing.cc.map(\.address),
            date: Date(),
            messageID: outgoing.messageID,
            inReplyTo: outgoing.inReplyTo,
            references: outgoing.references,
            flags: ["\\Seen"]
        )
    }

    enum FakeServerError: Error, Equatable {
        case noSuchMailbox(String)
    }
}

extension FakeMailServer.Call {
    /// The operation a logged call belongs to, for filtering the log.
    var operation: FakeMailServer.Operation? {
        switch self {
        case .connect: .connect
        case .fetchRecentEnvelopes: .fetchRecentEnvelopes
        case .fetchEnvelopes: .fetchEnvelopes
        case .searchMessageIDs: .searchMessageIDs
        case .mailboxState: .mailboxState
        case .searchEnvelopes: .searchEnvelopes
        case .listMailboxes: .listMailboxes
        case .sentMailbox: .sentMailbox
        case .draftsMailbox: .draftsMailbox
        case .fetchTextBodies: .fetchTextBodies
        case .fetchHTMLBody: .fetchHTMLBody
        case .fetchAttachment: .fetchAttachment
        case .saveToSent: .saveToSent
        case .saveToDrafts: .saveToDrafts
        case .removeDraft: .removeDraft
        case .setSeen: .setSeen
        case .setFlagged: .setFlagged
        case .setAnswered: .setAnswered
        case .idleChanges: .idleChanges
        case .trash: .trash
        case .move: .move
        case .archive: .archive
        case .markJunk: .markJunk
        case .stopIdle, .disconnect: nil
        }
    }
}
