// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import Foundation
import SwiftMail
@testable import ZirbeMail

struct FakeFailure: Error {
    let command: String
}

actor FakeIMAP: IMAPConnection {
    struct Folder {
        var validity: UInt32 = 1
        var next: UInt32 = 1
        var messages: [UInt32: Stored] = [:]
    }

    struct Stored {
        var subject: String
        var deleted = false
        var parts: [(part: MessagePart, data: Data?)] = []
    }

    enum Role {
        case trash, archive, sent, drafts, junk
    }

    private(set) var log: [String] = []
    private(set) var folders: [String: Folder] = ["INBOX": Folder()]
    private var roles: [Role: String] = [:]
    private var selected: String?
    private var connected = false
    private var failing: [String: (dropping: Bool, times: Int, error: (any Error)?)] = [:]
    var offersMove = true
    var offersUIDPlus = true

    var isConnected: Bool { connected }
    var supportsUIDPlus: Bool { offersUIDPlus }
    var trashFolder: Mailbox.Info { get throws { try info(for: .trash) } }
    var archiveFolder: Mailbox.Info { get throws { try info(for: .archive) } }
    var sentFolder: Mailbox.Info { get throws { try info(for: .sent) } }
    var draftsFolder: Mailbox.Info { get throws { try info(for: .drafts) } }
    var junkFolder: Mailbox.Info { get throws { try info(for: .junk) } }

    func add(_ name: String, as role: Role? = nil) {
        folders[name] = Folder()
        if let role { roles[role] = name }
    }

    func rename(_ name: String, to new: String) {
        folders[new] = folders.removeValue(forKey: name)
        for (role, folder) in roles where folder == name { roles[role] = new }
    }

    @discardableResult
    func deliver(
        _ subject: String,
        to name: String = "INBOX",
        parts: [(part: MessagePart, data: Data?)] = []
    ) -> UInt32 {
        let uid = folders[name]!.next
        folders[name]!.next += 1
        folders[name]!.messages[uid] = Stored(subject: subject, parts: parts)
        return uid
    }

    func subjects(in name: String) -> [String] {
        (folders[name]?.messages ?? [:]).sorted { $0.key < $1.key }.map(\.value.subject)
    }

    func setOffersMove(_ offered: Bool) { offersMove = offered }

    func fail(_ command: String, dropping: Bool = false, times: Int = .max, with error: (any Error)? = nil) {
        failing[command] = (dropping, times, error)
    }

    func succeed(_ command: String) {
        failing[command] = nil
    }

    func takeLog() -> [String] {
        defer { log = [] }
        return log
    }

    private func attempt(_ command: String, _ entry: String) throws {
        log.append(entry)
        guard let failure = failing[command], failure.times > 0 else { return }
        failing[command] = (failure.dropping, failure.times - 1, failure.error)
        if failure.dropping {
            connected = false
            selected = nil
        }
        throw failure.error ?? FakeFailure(command: command)
    }

    private func info(for role: Role) throws -> Mailbox.Info {
        guard let name = roles[role] else { throw FakeFailure(command: "folder") }
        return Mailbox.Info(name: name, attributes: [], hierarchyDelimiter: "/")
    }

    private func current() throws -> String {
        guard let selected, folders[selected] != nil else { throw FakeFailure(command: "selected") }
        return selected
    }

    func connect() async throws {
        try attempt("connect", "connect")
        connected = true
    }

    func login(username: String, password: String) async throws {
        try attempt("login", "login")
    }

    func authenticateXOAUTH2(email: String, accessToken: String) async throws {
        try attempt("login", "login")
    }

    func setXOAUTH2AccessTokenProvider(email: String, accessTokenProvider: @escaping @Sendable () async throws -> String) {}

    func disconnect() async throws {
        connected = false
        selected = nil
    }

    func select(_ mailbox: String) async throws -> Selected {
        try attempt("select", "select \(mailbox)")
        guard let folder = folders[mailbox] else { throw IMAPError.selectFailed(mailbox) }
        selected = mailbox
        return Selected(messageCount: folder.messages.count, uidValidity: folder.validity)
    }

    func searchUIDs(_ criteria: [SearchCriteria]) async throws -> [UID] {
        try attempt("search", "search")
        let held = try folders[current()]!.messages.keys.sorted()
        let wanted: [UInt32] = criteria.compactMap {
            if case .uid(let uid) = $0 { UInt32(uid) } else { nil }
        }
        return held.filter { wanted.isEmpty || wanted.contains($0) }.map(UID.init)
    }

    func messageInfos(_ uids: UIDSet) async throws -> [MessageInfo] {
        try attempt("fetch", "fetch \(numbers(uids))")
        let held = try folders[current()]!.messages
        return uids.toArray().compactMap { uid in
            held[uid.value].map {
                MessageInfo(sequenceNumber: SequenceNumber(uid.value), uid: uid, subject: $0.subject, parts: $0.parts.map(\.part))
            }
        }
    }
    func messageInfos(_ numbers: SequenceNumberSet) async throws -> [MessageInfo] { [] }
    func structure(of uid: UID) async throws -> [MessagePart] {
        try attempt("structure", "structure \(uid.value)")
        guard let stored = try folders[current()]!.messages[uid.value] else {
            throw IMAPError.fetchFailed("The server sent no structure")
        }
        return stored.parts.map(\.part)
    }
    func parts(_ requests: [(uid: UID, section: Section)]) async throws -> [UID: [(section: Section, data: Data)]] {
        let held = try folders[current()]!.messages
        var answer: [UID: [(section: Section, data: Data)]] = [:]
        for request in requests {
            guard let data = held[request.uid.value]?.parts.first(where: { $0.part.section == request.section })?.data ?? nil
            else { continue }
            answer[request.uid, default: []].append((request.section, data))
        }
        return answer
    }

    func folders() async throws -> [Mailbox.Info] {
        folders.keys.sorted().map { Mailbox.Info(name: $0, attributes: [], hierarchyDelimiter: "/") }
    }

    func specialUseFolders() async throws {
        try attempt("list", "list special-use")
    }

    func append(_ email: Email, to mailbox: String, flags: [Flag]) async throws {
        try attempt("append", "append \(mailbox)")
        guard folders[mailbox] != nil else { throw FakeFailure(command: "append") }
        deliver(email.subject, to: mailbox)
    }

    func createDraft(_ email: Email, in mailbox: String) async throws -> AppendResult {
        try attempt("append", "append \(mailbox)")
        guard folders[mailbox] != nil else { throw FakeFailure(command: "append") }
        let uid = deliver(email.subject, to: mailbox)
        return AppendResult(uidValidity: nil, uids: [UID(uid)])
    }

    func move(_ uids: UIDSet, to mailbox: String) async throws {
        guard offersMove else { throw IMAPError.commandNotSupported("MOVE") }
        try attempt("move", "move \(numbers(uids)) \(mailbox)")
        let source = try current()
        guard folders[mailbox] != nil else { throw FakeFailure(command: "move") }
        for uid in uids.toArray().map(\.value) {
            if let stored = folders[source]!.messages.removeValue(forKey: uid) {
                deliver(stored.subject, to: mailbox)
            }
        }
    }

    func copy(_ uids: UIDSet, to mailbox: String) async throws {
        try attempt("copy", "copy \(numbers(uids)) \(mailbox)")
        let source = try current()
        guard folders[mailbox] != nil else { throw FakeFailure(command: "copy") }
        for uid in uids.toArray().map(\.value) {
            if let stored = folders[source]!.messages[uid] {
                deliver(stored.subject, to: mailbox)
            }
        }
    }

    func store(_ flags: [Flag], on uids: UIDSet, operation: StoreData.StoreType) async throws {
        try attempt("store", "store \(numbers(uids))")
        let name = try current()
        guard flags.contains(where: { if case .deleted = $0 { true } else { false } }) else { return }
        for uid in uids.toArray().map(\.value) {
            folders[name]!.messages[uid]?.deleted = operation != .remove
        }
    }

    func expunge() async throws {
        try attempt("expunge", "expunge")
        let name = try current()
        folders[name]!.messages = folders[name]!.messages.filter { !$0.value.deleted }
    }

    func expunge(_ uids: UIDSet) async throws {
        try attempt("expunge", "expunge \(numbers(uids))")
        let name = try current()
        let chosen = Set(uids.toArray().map(\.value))
        folders[name]!.messages = folders[name]!.messages.filter { !($0.value.deleted && chosen.contains($0.key)) }
    }

    func watch(_ mailbox: String) async throws -> IMAPIdleSession {
        throw FakeFailure(command: "idle")
    }

    private func numbers(_ uids: UIDSet) -> String {
        uids.toArray().map { String($0.value) }.joined(separator: ",")
    }
}
