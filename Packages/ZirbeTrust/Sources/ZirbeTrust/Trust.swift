// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

public struct TrustAccount: Hashable, Sendable {
    public var address: String
    public var name: String
    public var aliases: [String]

    public init(address: String, name: String, aliases: [String] = []) {
        self.address = address
        self.name = name
        self.aliases = aliases
    }

    public func owns(_ address: String) -> Bool {
        let address = asciiLowercased(TrustText.trimmed(address))
        return ([self.address] + aliases).contains { asciiLowercased(TrustText.trimmed($0)) == address }
    }

    public var me: TrustPerson {
        let name = TrustText.trimmed(name)
        return TrustPerson(address: TrustText.trimmed(address), name: name.isEmpty ? nil : name)
    }

    private func asciiLowercased(_ text: String) -> [UInt8] {
        text.utf8.map { (0x41...0x5A).contains($0) ? $0 + 0x20 : $0 }
    }
}

public struct Trust: Sendable {
    public static let sentWindow = 300

    private let known: [String]
    private let accepted: [[UInt8]: String]
    private let book: [[UInt8]: String?]
    private let bookOrder: [[UInt8]]
    private let approved: [String]
    fileprivate var warned: [[UInt8]: [SenderWarning]] = [:]
    public fileprivate(set) var targets = Targets([String]())

    public init(lists: TrustLists, book people: [(address: String, name: String?)]) {
        var accepted: [[UInt8]: String] = [:]
        for known in lists.knownSenders {
            if let name = known.name {
                accepted[key(known.entry)] = name
            }
        }
        var book: [[UInt8]: String?] = [:]
        var bookOrder: [[UInt8]] = []
        for person in people {
            let address = key(person.address)
            if let index = book.index(forKey: address) {
                if book.values[index] == nil {
                    book.values[index] = person.name
                }
            } else {
                book[address] = person.name
                bookOrder.append(address)
            }
        }
        known = lists.knownEntries
        self.accepted = accepted
        self.book = book
        self.bookOrder = bookOrder
        approved = lists.approvedEntries
    }

    public func warnings(forEntry entry: String) -> [SenderWarning] {
        warned[key(entry)] ?? []
    }

    public func name(for address: String) -> String? {
        let address = key(address)
        return accepted[address] ?? book[address] ?? nil
    }

    public func knows(_ address: String) -> Bool {
        TrustLists.matches(entries: known, sender: address) || book.index(forKey: key(address)) != nil
    }

    public func namedElsewhere(name: String, address: String) -> [String] {
        let wanted = Array(TrustText.lowercased(TrustText.trimmed(name)).utf8)
        let address = key(address)
        let others = (Array(accepted.keys) + Array(book.keys))
            .filter { $0 != address }
            .map { String(decoding: $0, as: UTF8.self) }
            .filter { other in
                self.name(for: other).map { Array(TrustText.lowercased(TrustText.trimmed($0)).utf8) == wanted } == true
            }
            .sorted(by: TrustText.precedes)
        return others.enumerated().filter { $0.offset == 0 || !Hosts.same(others[$0.offset - 1], $0.element) }.map(\.element)
    }

    fileprivate func buildTargets(_ accounts: [TrustAccount]) -> Targets {
        let own = accounts.flatMap { [$0.address] + $0.aliases }
        let brands = Brand.all.flatMap(\.domains)
        return Targets(known + bookOrder.map { String(decoding: $0, as: UTF8.self) } + own + approved + brands)
    }

    fileprivate func shown(_ address: String, _ accounts: [TrustAccount]) -> String? {
        if let account = accounts.first(where: { $0.owns(address) }) {
            return account.me.name
        }
        return name(for: address)
    }
}

private func key(_ address: String) -> [UInt8] {
    Array(TrustText.lowercased(TrustText.trimmed(address)).utf8)
}

public func vouched(message: TrustMessage, trust: Trust) -> String? {
    guard let from = message.from, trust.knows(from.address), message.warnings.isEmpty else { return nil }
    return Hosts.addressDomain(from.address)
}

public func sites(lists: TrustLists, message: TrustMessage?, trust: Trust) -> Sites {
    Sites(approved: lists.approvedEntries, vouched: message.flatMap { vouched(message: $0, trust: trust) })
}

public func byUser(_ message: TrustMessage, own: (String) -> Bool) -> Bool {
    message.inSent && message.from.map { own($0.address) } == true
}

public func senderOf(address: String?, sender: String, trust: Trust) -> String {
    guard let address else { return sender }
    return trust.name(for: address) ?? Hosts.shownAddress(address)
}

public func judge(_ conversations: [TrustConversation], trust: inout Trust, accounts: [TrustAccount]) -> [TrustConversation] {
    let own = { (address: String) in accounts.contains { $0.owns(address) } }
    let mine = { (message: TrustMessage) in byUser(message, own: own) }
    let drafted = { (message: TrustMessage) in message.inDrafts && message.from.map { own($0.address) } == true }
    let written = { (message: TrustMessage) in mine(message) || drafted(message) }
    trust.targets = trust.buildTargets(accounts)
    let view = trust
    let known = { (address: String) in view.knows(address) }
    let judge = Judge(known: known, own: own, mine: mine, writtenTo: writtenTo(conversations, mine: mine), targets: view.targets)
    let firsts = firstDates(conversations, written: written)
    let renamed = { (person: TrustPerson) in
        TrustPerson(address: person.address, name: view.shown(person.address, accounts), claimed: person.name)
    }
    var judged = conversations
    for (index, raw) in conversations.enumerated() {
        var conversation = raw
        conversation.members = raw.members.map(renamed)
        let found = warnings(in: raw, judge: judge)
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
            ownMessages.allSatisfy { other in other.date >= draft.date || other.from.map { own($0.address) } == true }
        }
        let vouched = ownMessages.contains { message in
            mine(message) || (drafted(message) && starts(message)) || message.from.map { known($0.address) } == true
        }
        conversation.known = vouched && conversation.ownMessages.allSatisfy(\.warnings.isEmpty)
        judged[index] = conversation
    }
    trust.warned = warnedSenders(judged)
    return judged
}

extension TrustConversation {
    public var ownMessages: ArraySlice<TrustMessage> {
        messages[min(startsWithContext ? 1 : 0, messages.count)...]
    }
}

private func warnedSenders(_ judged: [TrustConversation]) -> [[UInt8]: [SenderWarning]] {
    var warned: [[UInt8]: [SenderWarning]] = [:]
    for message in judged.flatMap(\.messages) where !message.warnings.isEmpty {
        guard let from = message.from else { continue }
        for entry in [key(from.address), Array(Hosts.addressDomain(from.address).utf8)] {
            var union = warned[entry] ?? []
            for warning in message.warnings where !union.contains(warning) {
                union.append(warning)
            }
            warned[entry] = union
        }
    }
    return warned
}

private func writtenTo(_ conversations: [TrustConversation], mine: (TrustMessage) -> Bool) -> [String] {
    let sent = conversations.flatMap(\.messages).filter(\.inSent).enumerated().sorted { left, right in
        left.element.date != right.element.date ? left.element.date > right.element.date : left.offset < right.offset
    }
    return sent.prefix(Trust.sentWindow)
        .map(\.element)
        .filter(mine)
        .flatMap { $0.to + $0.cc }
        .map { String(decoding: key($0.address), as: UTF8.self) }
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
