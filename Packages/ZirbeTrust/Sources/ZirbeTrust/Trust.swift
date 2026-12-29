// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

public struct TrustAccount: Sendable {
    public var address: String
    public var name: String
    public var aliases: [String]

    public static let nobody = TrustAccount(address: "", name: "")

    public init(address: String, name: String, aliases: [String] = []) {
        self.address = address
        self.name = name
        self.aliases = aliases
    }

    public func owns(_ address: String) -> Bool {
        let address = Self.key(address)
        return ([self.address] + aliases).contains { Self.key($0) == address }
    }

    static func key(_ address: String) -> [UInt8] {
        Array(TrustText.asciiLowercased(TrustText.trimmed(address)).utf8)
    }

    public var me: TrustPerson {
        let name = TrustText.trimmed(name)
        return TrustPerson(address: TrustText.trimmed(address), name: name.isEmpty ? nil : name)
    }
}

public struct Trust: Sendable {
    public static let sentWindow = 300

    public let targets: Targets
    private let known: SenderEntries
    private let favorites: SenderEntries
    private let accepted: [[UInt8]: String]
    private let book: [[UInt8]: String?]
    private let approved: [String]
    private let accounts: [TrustAccount]
    private let owners: [[UInt8]: Int]

    public init(lists: TrustLists, book people: [(address: String, name: String?)], accounts: [TrustAccount]) {
        var accepted: [[UInt8]: String] = [:]
        for known in lists.knownSenders {
            if let name = known.name {
                accepted[key(known.entry)] = name
            }
        }
        var book: [[UInt8]: String?] = [:]
        var bookOrder: [String] = []
        for person in people {
            let address = key(person.address)
            if let index = book.index(forKey: address) {
                if book.values[index] == nil {
                    book.values[index] = person.name
                }
            } else {
                book[address] = person.name
                bookOrder.append(String(decoding: address, as: UTF8.self))
            }
        }
        let known = lists.knownEntries
        let approved = lists.approvedEntries
        let own = accounts.flatMap { [$0.address] + $0.aliases }
        self.known = SenderEntries(known)
        favorites = SenderEntries(lists.favoriteEntries)
        self.accepted = accepted
        self.book = book
        self.approved = approved
        self.accounts = accounts
        var owners: [[UInt8]: Int] = [:]
        for (index, account) in accounts.enumerated() {
            for address in [account.address] + account.aliases where owners[TrustAccount.key(address)] == nil {
                owners[TrustAccount.key(address)] = index
            }
        }
        self.owners = owners
        targets = Targets(known + bookOrder + own + approved + Brand.all.flatMap(\.domains))
    }

    public func name(for address: String) -> String? {
        let address = key(address)
        return accepted[address] ?? book[address] ?? nil
    }

    public func knows(_ address: String) -> Bool {
        known.match(address) || book.index(forKey: key(address)) != nil
    }

    public func isFavorite(_ address: String) -> Bool {
        favorites.match(address)
    }

    public func namedElsewhere(name: String, address: String) -> [String] {
        let wanted = key(name)
        let address = key(address)
        let others = (Array(accepted.keys) + Array(book.keys))
            .filter { $0 != address }
            .map { String(decoding: $0, as: UTF8.self) }
            .filter { other in self.name(for: other).map { key($0) == wanted } == true }
            .sorted(by: TrustText.precedes)
        return others.enumerated().filter { $0.offset == 0 || !TrustText.same(others[$0.offset - 1], $0.element) }.map(\.element)
    }

    public func senderOf(address: String?, sender: String) -> String {
        guard let address else { return sender }
        return name(for: address) ?? Hosts.shownAddress(address)
    }

    public func vouched(_ message: TrustMessage) -> String? {
        guard let from = message.from, knows(from.address), message.warnings.isEmpty else { return nil }
        return Hosts.addressDomain(from.address)
    }

    public func sites(for message: TrustMessage?) -> Sites {
        Sites(approved: approved, vouched: message.flatMap(vouched))
    }

    public func judge(_ conversations: [TrustConversation], filter: JunkFilter = JunkFilter()) -> Judgment {
        let mine = { (message: TrustMessage) in Self.mine(from: message.from?.address, inSent: message.inSent, owns: owns) }
        let drafted = { (message: TrustMessage) in Self.drafted(from: message.from?.address, inDrafts: message.inDrafts, owns: owns) }
        let written = { (message: TrustMessage) in mine(message) || drafted(message) }
        let writtenTo = writtenTo(conversations)
        let homes = homes(conversations)
        let judge = Judge(
            known: knows,
            own: owns,
            mine: mine,
            writtenTo: writtenTo.recent,
            targets: targets,
            home: { message in message.account.flatMap(owner).flatMap { homes[$0] } }
        )
        let acquaintances = Set(writtenTo.ever.map { Array($0.utf8) })
        let firsts = firstDates(conversations, written: written)
        let renamed = { (person: TrustPerson) in
            TrustPerson(address: person.address, name: shown(person.address), claimed: person.name)
        }
        var judged = conversations
        for (index, raw) in conversations.enumerated() {
            var conversation = raw
            conversation.members = raw.members.map(renamed)
            let found = judge.warnings(in: raw)
            for (at, messageWarnings) in zip(conversation.messages.indices, found) {
                var message = conversation.messages[at]
                message.firstFrom = !written(message) && message.from.map { firsts[key($0.address)] == message.date } == true
                message.warnings = messageWarnings
                message.from = message.from.map(renamed)
                message.to = message.to.map(renamed)
                message.cc = message.cc.map(renamed)
                message.replyTo = message.replyTo.map(renamed)
                if var invite = message.invite {
                    invite.organizer = invite.organizer.map(renamed)
                    invite.attendees = invite.attendees.map(renamed)
                    message.invite = invite
                }
                conversation.messages[at] = message
            }
            let ownMessages = raw.ownMessages
            let starts = { (draft: TrustMessage) in
                ownMessages.allSatisfy { other in other.date >= draft.date || other.from.map { owns($0.address) } == true }
            }
            let vouching = ownMessages.contains { message in
                mine(message) || (drafted(message) && starts(message)) || message.from.map { knows($0.address) } == true
            }
            conversation.known = vouching && conversation.ownMessages.allSatisfy(\.warnings.isEmpty)
            conversation.likelyJunk = !conversation.known && !conversation.ownMessages.contains(where: mine)
                && judgesJunk(conversation, filter: filter, acquaintances: acquaintances)
            judged[index] = conversation
        }
        return Judgment(conversations: judged)
    }

    private func homes(_ conversations: [TrustConversation]) -> [Int: [String]] {
        var held = Array(repeating: [TrustMessage](), count: accounts.count)
        for conversation in conversations {
            for message in conversation.messages {
                if let account = message.account.flatMap(owner) {
                    held[account].append(message)
                }
            }
        }
        var homes: [Int: [String]] = [:]
        for (index, account) in accounts.enumerated() {
            homes[index] = home(account: account, messages: held[index])
        }
        return homes
    }

    private func judgesJunk(_ conversation: TrustConversation, filter: JunkFilter, acquaintances: Set<[UInt8]>) -> Bool {
        let newest = conversation.ownMessages.last(where: \.inInbox)
        guard let newest, let junkKey = newest.junkKey else { return false }
        let acquainted = newest.from.map { acquaintances.contains(key($0.address)) } == true
        return !(acquainted && newest.warnings.isEmpty) && filter.judgesJunk(key: junkKey, tokens: newest.junkTokens)
    }

    public static func mine(from address: String?, inSent: Bool, owns: (String) -> Bool) -> Bool {
        inSent && address.map(owns) == true
    }

    public static func drafted(from address: String?, inDrafts: Bool, owns: (String) -> Bool) -> Bool {
        inDrafts && address.map(owns) == true
    }

    private func owner(_ address: String) -> Int? {
        owners[TrustAccount.key(address)]
    }

    private func owns(_ address: String) -> Bool {
        owner(address) != nil
    }

    public func owns(_ address: String, account: String) -> Bool {
        let account = TrustAccount.key(account)
        return accounts.first { TrustAccount.key($0.address) == account }?.owns(address) == true
    }

    public func shown(_ address: String) -> String? {
        if let account = owner(address) {
            return accounts[account].me.name
        }
        return name(for: address)
    }

    private func writtenTo(_ conversations: [TrustConversation]) -> (recent: [String], ever: [String]) {
        var sent = Array(repeating: [TrustMessage](), count: accounts.count)
        for message in conversations.lazy.flatMap(\.messages) where message.inSent {
            if let account = message.account.flatMap(owner) ?? message.from.flatMap({ owner($0.address) }) {
                sent[account].append(message)
            }
        }
        let addresses = { (messages: [TrustMessage]) in
            messages
                .filter { $0.from.map { owns($0.address) } == true }
                .flatMap { $0.to + $0.cc }
                .map { String(decoding: key($0.address), as: UTF8.self) }
        }
        return (
            recent: sent.flatMap { addresses(Array($0.sorted { $0.date > $1.date }.prefix(Self.sentWindow))) },
            ever: sent.flatMap(addresses)
        )
    }
}

public struct Judgment: Sendable {
    public let conversations: [TrustConversation]
    private let warned: [[UInt8]: [SenderWarning]]

    init(conversations: [TrustConversation]) {
        self.conversations = conversations
        var warned: [[UInt8]: [SenderWarning]] = [:]
        for message in conversations.flatMap(\.messages) where !message.warnings.isEmpty {
            guard let from = message.from else { continue }
            for entry in [key(from.address), Array(Hosts.addressDomain(from.address).utf8)] {
                var union = warned[entry] ?? []
                for warning in message.warnings where !union.contains(warning) {
                    union.append(warning)
                }
                warned[entry] = union
            }
        }
        self.warned = warned
    }

    public func warnings(forEntry entry: String) -> [SenderWarning] {
        warned[key(entry)] ?? []
    }
}

extension TrustConversation {
    public var ownMessages: ArraySlice<TrustMessage> {
        messages[min(startsWithContext ? 1 : 0, messages.count)...]
    }
}

private func key(_ address: String) -> [UInt8] {
    Array(TrustText.lowercased(TrustText.trimmed(address)).utf8)
}

private func firstDates(_ conversations: [TrustConversation], written: (TrustMessage) -> Bool) -> [[UInt8]: Double] {
    var earliest: [[UInt8]: Double] = [:]
    for message in conversations.flatMap(\.messages) where !written(message) {
        if let from = message.from {
            let address = key(from.address)
            earliest[address] = min(earliest[address] ?? message.date, message.date)
        }
    }
    return earliest
}
