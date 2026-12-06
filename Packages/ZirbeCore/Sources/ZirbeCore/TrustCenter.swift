// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import Foundation
import Observation
import ZirbeTrust

public protocol TrustFactsSource: Sendable {
    func trustFacts(accountID: String) async throws -> [TrustConversation]
}

extension MailStore: TrustFactsSource {}

@MainActor
public protocol AddressBook: AnyObject, Observable {
    var people: [TrustPerson] { get }
}

@MainActor
@Observable
public final class NoAddressBook: AddressBook {
    public let people: [TrustPerson] = []

    public init() {}
}

@MainActor
@Observable
public final class TrustCenter {
    public var lists: TrustListsStore {
        didSet { request() }
    }

    public var book: any AddressBook {
        didSet { request() }
    }

    public private(set) var trust: Trust
    private var judgment: Judgment
    private var threads: [ThreadKey: (known: Bool, warned: Bool)] = [:]
    private var messages: [MessageKey: (warnings: [SenderWarning], first: Bool)] = [:]

    @ObservationIgnored private var accounts: [Account] = []
    @ObservationIgnored private var source: (any TrustFactsSource)?
    @ObservationIgnored private var facts: [String: [TrustConversation]] = [:]
    @ObservationIgnored private var needsFacts = false
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var pending: [Int: Task<Void, Never>] = [:]
    @ObservationIgnored private var observing = false

    public init(lists: TrustListsStore, book: any AddressBook) {
        self.lists = lists
        self.book = book
        let trust = Trust(lists: lists.lists, book: [], accounts: [])
        self.trust = trust
        judgment = trust.judge([])
        observe()
    }

    public func judge(_ accounts: [Account], in source: any TrustFactsSource) {
        self.accounts = accounts
        self.source = source
        needsFacts = true
        request()
    }

    public func judged(_ key: ThreadKey) -> (known: Bool, warned: Bool) {
        threads[key] ?? (known: false, warned: false)
    }

    public func warnings(messageID: String, accountID: String) -> [SenderWarning] {
        messages[MessageKey(accountID: accountID, row: messageID)]?.warnings ?? []
    }

    public func isFirst(messageID: String, accountID: String) -> Bool {
        messages[MessageKey(accountID: accountID, row: messageID)]?.first ?? false
    }

    public func shownName(_ address: String) -> String? {
        trust.shown(address)
    }

    public func warningsFor(entry: String) -> [SenderWarning] {
        judgment.warnings(forEntry: entry)
    }

    func settled() async {
        while let task = pending.values.first {
            await task.value
        }
    }

    private func observe() {
        guard !observing else { return }
        observing = true
        withObservationTracking {
            _ = lists.lists
            _ = book.people
        } onChange: { [weak self] in
            MainActor.assumeIsolated {
                self?.observing = false
                self?.request()
            }
        }
    }

    private func request() {
        generation += 1
        let mine = generation
        pending[mine] = Task { [weak self] in
            guard let self else { return }
            defer { pending[mine] = nil }
            observe()
            let fetches = needsFacts
            let input = Input(
                lists: lists.lists,
                people: book.people.map { (address: $0.address, name: $0.name) },
                accounts: accounts,
                source: fetches ? source : nil,
                facts: facts
            )
            guard let result = try? await Task.detached(operation: { try await input.judged() }).value,
                  mine == generation else { return }
            if fetches { needsFacts = false }
            facts = result.facts
            trust = result.trust
            judgment = result.judgment
            threads = result.threads
            messages = result.messages
        }
    }
}

private struct MessageKey: Hashable {
    var accountID: String
    var row: String
}

private struct Input: Sendable {
    var lists: TrustLists
    var people: [(address: String, name: String?)]
    var accounts: [Account]
    var source: (any TrustFactsSource)?
    var facts: [String: [TrustConversation]]

    struct Result: Sendable {
        var facts: [String: [TrustConversation]]
        var trust: Trust
        var judgment: Judgment
        var threads: [ThreadKey: (known: Bool, warned: Bool)]
        var messages: [MessageKey: (warnings: [SenderWarning], first: Bool)]
    }

    func judged() async throws -> Result {
        var facts: [String: [TrustConversation]] = [:]
        for account in accounts {
            if let source {
                facts[account.id] = try await source.trustFacts(accountID: account.id)
            } else {
                facts[account.id] = self.facts[account.id] ?? []
            }
        }
        let trust = Trust(
            lists: lists,
            book: people,
            accounts: accounts.map { TrustAccount(address: $0.emailAddress, name: $0.displayName ?? "", aliases: $0.aliases) }
        )
        let owners = accounts.flatMap { account in (facts[account.id] ?? []).map { _ in account.id } }
        let judgment = trust.judge(accounts.flatMap { facts[$0.id] ?? [] })
        var threads: [ThreadKey: (known: Bool, warned: Bool)] = [:]
        var messages: [MessageKey: (warnings: [SenderWarning], first: Bool)] = [:]
        for (accountID, conversation) in zip(owners, judgment.conversations) {
            let own = conversation.ownMessages
            threads[ThreadKey(accountID: accountID, threadID: conversation.id)] = (
                known: conversation.known,
                warned: own.contains { !$0.warnings.isEmpty }
            )
            for message in own {
                guard let row = message.row else { continue }
                let key = MessageKey(accountID: accountID, row: row)
                var held = messages[key] ?? (warnings: [], first: false)
                for warning in message.warnings where !held.warnings.contains(warning) {
                    held.warnings.append(warning)
                }
                held.first = held.first || message.firstFrom
                messages[key] = held
            }
        }
        return Result(facts: facts, trust: trust, judgment: judgment, threads: threads, messages: messages)
    }
}
