// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import Foundation
import Logging
import Observation
import ZirbeTrust

public protocol TrustFactsSource: Sendable {
    func threadSignatures(accountID: String) async throws -> [String: ThreadSignature]
    func trustFacts(accountID: String, tokensFor threadIDs: Set<String>?) async throws -> [TrustConversation]
    func setPeople(_ people: Set<String>) async throws
    func knownPeople() async throws -> Set<String>
    func rethread(accountID: String) async throws
}

extension MailStore: TrustFactsSource {}

@MainActor
public protocol AddressBook: AnyObject, Observable {
    var people: [TrustPerson] { get }
    var hasRead: Bool { get }
}

extension AddressBook {
    public var hasRead: Bool { true }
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

    public var junk: JunkFilterStore {
        didSet { watchFilter() }
    }

    public private(set) var trust: Trust
    private var judgment: Judgment
    private var threads: [ThreadKey: JudgedThread] = [:]
    private var messages: [MessageKey: (warnings: [SenderWarning], first: Bool)] = [:]
    private var posts: [ThreadKey: [SenderWarning]] = [:]
    private var judgedAccounts: Set<String> = []

    @ObservationIgnored private let readLimit: Duration
    @ObservationIgnored private var accounts: [Account] = []
    @ObservationIgnored private var source: (any TrustFactsSource)?
    @ObservationIgnored private var facts: [String: AccountFacts] = [:]
    @ObservationIgnored private var needsFacts = false
    @ObservationIgnored private var regrouped: Set<String> = []
    @ObservationIgnored private var trackerRecipients: [[String]: (recipient: Recipient, blockRules: String?)] = [:]
    @ObservationIgnored private var newSource = false
    @ObservationIgnored private var running: Task<Void, Never>?
    @ObservationIgnored private var again = false
    @ObservationIgnored private var observing = false
    @ObservationIgnored public var onRegrouped: (@MainActor () async -> Void)?

    private static let log = Logger(label: "zirbe.trust")

    public init(
        lists: TrustListsStore,
        book: any AddressBook,
        junk: JunkFilterStore = .device,
        readLimit: Duration = .seconds(30)
    ) {
        self.lists = lists
        self.book = book
        self.junk = junk
        self.readLimit = readLimit
        let trust = Trust(lists: lists.lists, book: [], accounts: [])
        self.trust = trust
        judgment = trust.judge([])
        observe()
        watchFilter()
    }

    private func watchFilter() {
        let store = junk
        Task { [weak self] in
            await store.observe {
                Task { @MainActor in self?.request() }
            }
        }
    }

    public func judge(_ accounts: [Account], in source: any TrustFactsSource) {
        self.accounts = accounts
        newSource = newSource || self.source.map { ($0 as AnyObject) !== (source as AnyObject) } ?? true
        self.source = source
        needsFacts = true
        request()
    }

    public nonisolated static func people(lists: TrustLists, book: [TrustPerson]) -> Set<String> {
        Set(lists.knownAddresses + book.map { TrustText.addressKey($0.address) })
    }

    public func storeWasErased() {
        newSource = true
    }

    public func judged(_ summary: ThreadSummary) -> (known: Bool, warned: Bool, likelyJunk: Bool)? {
        judged(summary.key, holding: summary.signature)
    }

    public func judged(_ key: ThreadKey, holding signature: ThreadSignature?) -> (known: Bool, warned: Bool, likelyJunk: Bool)? {
        current(key, holding: signature).map { (known: $0.known, warned: $0.warned, likelyJunk: $0.likelyJunk) }
    }

    public func isLikelyJunk(accountID: String, threadID: String?) -> Bool {
        threadID.map { threads[ThreadKey(accountID: accountID, threadID: $0)]?.likelyJunk == true } ?? false
    }

    public func blockOffer(for summaries: [ThreadSummary]) -> String? {
        let starters = summaries.map { threads[$0.key]?.starter }
        guard let first = starters.first, let address = first,
              Set(summaries.map(\.accountID)).count == 1,
              starters.allSatisfy({ $0.map(TrustText.addressKey) == TrustText.addressKey(address) }),
              !accounts.contains(where: { $0.owns(address) }),
              !trust.knows(address) else { return nil }
        return address
    }

    public func hasJudged(accountID: String) -> Bool {
        judgedAccounts.contains(accountID)
    }

    public func placement(_ summary: ThreadSummary) -> Bool? {
        placement(summary.key)
    }

    public func placement(_ key: ThreadKey) -> Bool? {
        threads[key]?.known
    }

    public func stranger(_ summary: ThreadSummary) -> String? {
        stranger(summary.key, holding: summary.signature)
    }

    public func stranger(_ key: ThreadKey, holding signature: ThreadSignature?) -> String? {
        current(key, holding: signature)?.stranger
    }

    private func current(_ key: ThreadKey, holding signature: ThreadSignature?) -> JudgedThread? {
        guard let thread = threads[key], let signature, thread.signature == signature else { return nil }
        return thread
    }

    public func warnings(messageID: String, accountID: String) -> [SenderWarning]? {
        messages[MessageKey(accountID: accountID, rowID: messageID)]?.warnings
    }

    public func postWarnings(threadID: String, accountID: String) -> [SenderWarning]? {
        posts[ThreadKey(accountID: accountID, threadID: threadID)]
    }

    public func isFirst(messageID: String, accountID: String) -> Bool? {
        messages[MessageKey(accountID: accountID, rowID: messageID)]?.first
    }

    public func linkSource(messageID: String?, in thread: Thread?, accountID: String) -> LinkSource {
        guard let messageID else {
            return LinkSource(marks: marks(sites: trust.sites(for: nil), claimed: nil), origin: .outside, sender: nil)
        }
        guard let (message, warnings) = judged(messageID: messageID, in: thread, accountID: accountID) else {
            return LinkSource(marks: marks(sites: trust.sites(for: nil), claimed: nil), origin: .message(warnings: nil), sender: nil)
        }
        let vouching = message.from.flatMap { from in
            warnings.map { TrustMessage(from: TrustPerson(address: from.address), warnings: $0) }
        }
        return LinkSource(
            marks: marks(sites: trust.sites(for: vouching), claimed: message.from?.claimedName),
            origin: .message(warnings: warnings),
            sender: message.from?.address
        )
    }

    public func imagePolicy(
        _ images: ImagesFrom,
        messageID: String,
        in thread: Thread?,
        account: Account,
        pressed: ImagesPressed
    ) -> ImagePolicy {
        let judged = judged(messageID: messageID, in: thread, accountID: account.id)
        return ImagePolicy(
            images,
            lists: lists.lists,
            trust: trust,
            sender: judged?.message.from?.address,
            warnings: judged?.warnings,
            recipient: trackerRecipient(account).recipient,
            pressed: pressed
        )
    }

    public func trackerBlockRules(for recipient: Recipient) -> String? {
        trackerRecipients.values.first { $0.recipient == recipient }.map(\.blockRules) ?? ZirbeTrust.trackerBlockRules(recipient)
    }

    private func trackerRecipient(_ account: Account) -> (recipient: Recipient, blockRules: String?) {
        let addresses = [account.emailAddress] + account.aliases
        if let known = trackerRecipients[addresses] {
            return known
        }
        let recipient = Recipient(addresses)
        let made = (recipient: recipient, blockRules: ZirbeTrust.trackerBlockRules(recipient))
        trackerRecipients[addresses] = made
        return made
    }

    public func knownForImages(_ images: ImagesFrom, messageID: String, in thread: Thread?, accountID: String) -> Bool {
        let judged = judged(messageID: messageID, in: thread, accountID: accountID)
        return ZirbeTrust.knownForImages(images, lists: lists.lists, trust: trust, sender: judged?.message.from?.address, warnings: judged?.warnings)
    }

    public func imageOffers(
        messageID: String,
        in thread: Thread?,
        account: Account,
        policy: ImagePolicy,
        hosts: [String]
    ) -> [ImageOffer] {
        let judged = judged(messageID: messageID, in: thread, accountID: account.id)
        let sender = judged?.message.from?.address
        return ImageOffer.offers(
            lists: lists.lists,
            policy: policy,
            sender: sender.flatMap { account.owns($0) ? nil : $0 },
            warnings: judged?.warnings,
            hosts: hosts
        )
    }

    private func judged(messageID: String, in thread: Thread?, accountID: String) -> (message: Message, warnings: [SenderWarning]?)? {
        let context = thread?.context.flatMap { $0.id == messageID ? $0 : nil }
        guard let thread, let message = context ?? thread.messages.first(where: { $0.id == messageID }) else { return nil }
        let warnings = context == nil
            ? warnings(messageID: messageID, accountID: accountID)
            : postWarnings(threadID: thread.id, accountID: accountID)
        return (message, warnings)
    }

    private func marks(sites: Sites, claimed: String?) -> LinkMarks {
        LinkMarks(sites: sites, claimed: claimed, targets: trust.targets, asAddresses: false)
    }

    public func shownName(_ address: String) -> String? {
        trust.shown(address)
    }

    public var shownNames: [(address: String, name: String)] {
        let named = lists.lists.knownSenders.filter { $0.name != nil }.map(\.entry)
            + book.people.map(\.address)
            + accounts.flatMap { [$0.emailAddress] + $0.aliases }
        var seen: Set<String> = []
        return named.compactMap { address in
            let address = address.trimmingCharacters(in: .whitespaces).lowercased()
            guard seen.insert(address).inserted, let name = trust.shown(address) else { return nil }
            return (address: address, name: name)
        }
    }

    public func warningsFor(entry: String) -> [SenderWarning] {
        judgment.warnings(forEntry: entry)
    }

    public func setupReview() async -> SetupReview {
        while running != nil || !accounts.allSatisfy({ judgedAccounts.contains($0.id) }) {
            guard (try? await Task.sleep(for: .milliseconds(100))) != nil else { return SetupReview() }
        }
        return SetupReview(
            accounts.flatMap { facts[$0.id]?.conversations ?? [] },
            judgment: judgment,
            trust: trust,
            accounts: accounts.map(\.trustAccount)
        )
    }

    var isSettled: Bool {
        running == nil
    }

    private func observe() {
        guard !observing else { return }
        observing = true
        withObservationTracking {
            _ = lists.lists
            _ = book.people
            _ = book.hasRead
        } onChange: { [weak self] in
            MainActor.assumeIsolated {
                self?.observing = false
                self?.request()
            }
        }
    }

    private func request() {
        guard running == nil else {
            again = true
            return
        }
        running = Task { [weak self] in
            guard let self else { return }
            repeat {
                again = false
                await run()
            } while again
            running = nil
        }
    }

    private func run() async {
        observe()
        var rethreaded = false
        let people = Self.people(lists: lists.lists, book: book.people)
        if let source, book.hasRead {
            if newSource {
                regrouped = (try? await source.knownPeople()) ?? []
            }
            if newSource || people != regrouped {
                do {
                    try await source.setPeople(people)
                    if people != regrouped {
                        for account in accounts {
                            try await source.rethread(accountID: account.id)
                        }
                        rethreaded = true
                        needsFacts = true
                    }
                    regrouped = people
                    newSource = false
                } catch {
                    Self.log.error("Regrouping conversations for the people the user knows failed: \(String(describing: error))")
                }
            }
        }
        let filter = await junk.current
        let fetches = needsFacts
        needsFacts = false
        let input = Input(
            lists: lists.lists,
            people: book.people.map { (address: $0.address, name: $0.name) },
            accounts: accounts,
            source: fetches ? source : nil,
            facts: facts,
            filter: filter,
            readLimit: readLimit
        )
        let result = await Task.detached { await input.judged() }.value
        if let failure = result.failure {
            Self.log.error("Reading the mail to judge failed: \(String(describing: failure))")
            needsFacts = true
        }
        facts = result.facts
        if fetches {
            judgedAccounts.formUnion(input.accounts.map(\.id))
        }
        trust = result.trust
        judgment = result.judgment
        threads = result.threads
        messages = result.messages
        posts = result.posts
        if rethreaded {
            await onRegrouped?()
        }
    }
}

public struct LinkSource: Sendable {
    public let marks: LinkMarks
    public let origin: LinkOrigin
    public let sender: String?
}

private struct JudgedThread: Sendable {
    var known: Bool
    var warned: Bool
    var stranger: String?
    var starter: String?
    var likelyJunk: Bool
    var signature: ThreadSignature?
}

private struct AccountFacts: Sendable {
    var signatures: [String: ThreadSignature]
    var conversations: [TrustConversation]
}

private struct MessageKey: Hashable {
    var accountID: String
    var rowID: String
}

struct ReadTimedOut: Error {}

private final class Answer<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, any Error>?
    private var timer: Task<Void, Never>?

    init(_ continuation: CheckedContinuation<Value, any Error>) {
        self.continuation = continuation
    }

    func time(with timer: Task<Void, Never>) {
        lock.lock()
        let answered = continuation == nil
        if !answered { self.timer = timer }
        lock.unlock()
        if answered { timer.cancel() }
    }

    func resume(with result: Result<Value, any Error>) {
        lock.lock()
        let waiting = continuation
        let timer = self.timer
        continuation = nil
        self.timer = nil
        lock.unlock()
        timer?.cancel()
        waiting?.resume(with: result)
    }
}

func bounded<Value: Sendable>(
    by limit: Duration,
    _ work: @escaping @Sendable () async throws -> Value
) async throws -> Value {
    try await withCheckedThrowingContinuation { continuation in
        let answer = Answer(continuation)
        let worker = Task {
            do {
                answer.resume(with: .success(try await work()))
            } catch {
                answer.resume(with: .failure(error))
            }
        }
        answer.time(with: Task {
            guard (try? await Task.sleep(for: limit)) != nil else { return }
            worker.cancel()
            answer.resume(with: .failure(ReadTimedOut()))
        })
    }
}

private struct Input: Sendable {
    var lists: TrustLists
    var people: [(address: String, name: String?)]
    var accounts: [Account]
    var source: (any TrustFactsSource)?
    var facts: [String: AccountFacts]
    var filter: JunkFilter
    var readLimit: Duration

    struct Result: Sendable {
        var facts: [String: AccountFacts]
        var failure: (any Error)?
        var trust: Trust
        var judgment: Judgment
        var threads: [ThreadKey: JudgedThread]
        var messages: [MessageKey: (warnings: [SenderWarning], first: Bool)]
        var posts: [ThreadKey: [SenderWarning]]
    }

    func judged() async -> Result {
        var facts = self.facts
        var failure: (any Error)?
        if let source {
            do {
                var read: [String: AccountFacts] = [:]
                for account in accounts {
                    let signatures = try await bounded(by: readLimit) { try await source.threadSignatures(accountID: account.id) }
                    let conversations = try await bounded(by: readLimit) { try await source.trustFacts(accountID: account.id, tokensFor: nil) }
                    read[account.id] = AccountFacts(signatures: signatures, conversations: conversations)
                }
                facts = read
            } catch {
                failure = error
            }
        }
        let trust = Trust(
            lists: lists,
            book: people,
            accounts: accounts.map(\.trustAccount)
        )
        let owners = accounts.flatMap { account in (facts[account.id]?.conversations ?? []).map { _ in account.id } }
        let judgment = trust.judge(accounts.flatMap { facts[$0.id]?.conversations ?? [] }, filter: filter)
        var threads: [ThreadKey: JudgedThread] = [:]
        var messages: [MessageKey: (warnings: [SenderWarning], first: Bool)] = [:]
        var posts: [ThreadKey: [SenderWarning]] = [:]
        let byID = Dictionary(accounts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for (accountID, conversation) in zip(owners, judgment.conversations) {
            let own = conversation.ownMessages
            let account = byID[accountID]
            let thread = ThreadKey(accountID: accountID, threadID: conversation.id)
            if conversation.startsWithContext, let post = conversation.messages.first {
                posts[thread] = post.warnings
            }
            threads[thread] = JudgedThread(
                known: conversation.known,
                warned: own.contains { !$0.warnings.isEmpty },
                stranger: own.reversed().lazy.compactMap(\.from).first { account?.owns($0.address) != true }?.address,
                starter: own.first?.from?.address,
                likelyJunk: conversation.likelyJunk,
                signature: facts[accountID]?.signatures[conversation.id]
            )
            for message in own {
                guard let rowID = message.rowID else { continue }
                let key = MessageKey(accountID: accountID, rowID: rowID)
                var held = messages[key] ?? (warnings: [], first: false)
                for warning in message.warnings where !held.warnings.contains(warning) {
                    held.warnings.append(warning)
                }
                held.first = held.first || message.firstFrom
                messages[key] = held
            }
        }
        return Result(facts: facts, failure: failure, trust: trust, judgment: judgment, threads: threads, messages: messages, posts: posts)
    }
}
