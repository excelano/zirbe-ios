// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import Foundation
import SwiftMail

struct Selected: Sendable {
    var messageCount: Int
    var uidValidity: UInt32

    func latest(_ count: Int) -> SequenceNumberSet? {
        guard messageCount > 0 else { return nil }
        return SequenceNumberSet(SequenceNumber(max(1, messageCount - count + 1))...SequenceNumber(messageCount))
    }
}

protocol IMAPConnection: Actor {
    var isConnected: Bool { get async }
    var supportsUIDPlus: Bool { get async }
    var trashFolder: Mailbox.Info { get async throws }
    var archiveFolder: Mailbox.Info { get async throws }
    var sentFolder: Mailbox.Info { get async throws }
    var draftsFolder: Mailbox.Info { get async throws }
    var junkFolder: Mailbox.Info { get async throws }

    func connect() async throws
    func login(username: String, password: String) async throws
    func authenticateXOAUTH2(email: String, accessToken: String) async throws
    func setXOAUTH2AccessTokenProvider(email: String, accessTokenProvider: @escaping @Sendable () async throws -> String) async
    func disconnect() async throws

    func select(_ mailbox: String) async throws -> Selected
    func searchUIDs(_ criteria: [SearchCriteria]) async throws -> [UID]
    func messageInfos(_ uids: UIDSet) async throws -> [MessageInfo]
    func messageInfos(_ numbers: SequenceNumberSet) async throws -> [MessageInfo]
    func structure(of uid: UID) async throws -> [MessagePart]
    func parts(_ requests: [(uid: UID, section: Section)]) async throws -> [UID: [(section: Section, data: Data)]]
    func folders() async throws -> [Mailbox.Info]
    func specialUseFolders() async throws

    func append(_ email: Email, to mailbox: String, flags: [Flag]) async throws
    func createDraft(_ email: Email, in mailbox: String) async throws -> AppendResult
    func move(_ uids: UIDSet, to mailbox: String) async throws
    func copy(_ uids: UIDSet, to mailbox: String) async throws
    func store(_ flags: [Flag], on uids: UIDSet, operation: StoreData.StoreType) async throws
    func expunge() async throws
    func expunge(_ uids: UIDSet) async throws
    func watch(_ mailbox: String) async throws -> IMAPIdleSession
}

extension IMAPServer: IMAPConnection {
    func select(_ mailbox: String) async throws -> Selected {
        let selection = try await selectMailbox(mailbox)
        return Selected(messageCount: selection.messageCount, uidValidity: selection.uidValidity.value)
    }

    func searchUIDs(_ criteria: [SearchCriteria]) async throws -> [UID] {
        let result: ExtendedSearchResult<UID> = try await extendedSearch(criteria: criteria)
        return (result.all ?? result.partial?.results)?.toArray() ?? []
    }

    func messageInfos(_ uids: UIDSet) async throws -> [MessageInfo] {
        try await fetchMessageInfosBulk(using: uids)
    }

    func messageInfos(_ numbers: SequenceNumberSet) async throws -> [MessageInfo] {
        try await fetchMessageInfosBulk(using: numbers)
    }

    func structure(of uid: UID) async throws -> [MessagePart] {
        try await fetchStructure(uid)
    }

    func parts(_ requests: [(uid: UID, section: Section)]) async throws -> [UID: [(section: Section, data: Data)]] {
        try await fetchPartsPipelined(parts: requests)
    }

    func folders() async throws -> [Mailbox.Info] {
        try await listMailboxes()
    }

    func specialUseFolders() async throws {
        _ = try await listSpecialUseMailboxes()
    }

    func append(_ email: Email, to mailbox: String, flags: [Flag]) async throws {
        _ = try await append(email: email, to: mailbox, flags: flags)
    }

    func createDraft(_ email: Email, in mailbox: String) async throws -> AppendResult {
        try await createDraft(from: email, in: mailbox)
    }

    func move(_ uids: UIDSet, to mailbox: String) async throws {
        _ = try await move(messages: uids, to: mailbox, fallback: .disabled)
    }

    func copy(_ uids: UIDSet, to mailbox: String) async throws {
        _ = try await copy(messages: uids, to: mailbox)
    }

    func store(_ flags: [Flag], on uids: UIDSet, operation: StoreData.StoreType) async throws {
        try await store(flags: flags, on: uids, operation: operation)
    }

    func expunge(_ uids: UIDSet) async throws {
        try await expunge(messages: uids)
    }

    func watch(_ mailbox: String) async throws -> IMAPIdleSession {
        try await idle(on: mailbox)
    }
}
