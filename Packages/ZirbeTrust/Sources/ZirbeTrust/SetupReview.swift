// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

public struct SetupReview: Sendable, Equatable {
    public static let often = 5
    public static let opened = 3

    public struct Person: Sendable, Equatable {
        public var isOn: Bool
        public let address: String
        public let name: String?
    }

    public struct Organization: Sendable, Equatable {
        public var isOn: Bool
        public let domain: String
        public let messages: Int
        public let addresses: Int
        public let note: String?
    }

    public struct Spam: Sendable, Equatable {
        public var isOn: Bool
        public let account: String
        public let conversation: String
        public let title: String
        public let sender: String?
        public let blocks: Bool
        public let reasons: [String]
    }

    public struct Choices: Sendable, Equatable {
        public struct Junked: Sendable, Equatable {
            public let account: String
            public let conversation: String
            public let block: String?

            public init(account: String, conversation: String, block: String?) {
                self.account = account
                self.conversation = conversation
                self.block = block
            }
        }

        public var people: [KnownSender]
        public var domains: [String]
        public var junk: [Junked]

        public init(people: [KnownSender] = [], domains: [String] = [], junk: [Junked] = []) {
            self.people = people
            self.domains = domains
            self.junk = junk
        }

        public var isEmpty: Bool {
            people.isEmpty && domains.isEmpty && junk.isEmpty
        }

        public var summary: [String] {
            var lines: [String] = []
            if !people.isEmpty {
                let named = people.count { $0.name != nil }
                let added = "\(counted(people.count, "person", "people")) added to Known senders"
                lines.append(named == 0 ? added : "\(added), \(named) with a name")
            }
            if !domains.isEmpty {
                lines.append("\(counted(domains.count, "organization", "organizations")) added to Known senders")
            }
            if !junk.isEmpty {
                let blocked = Set(junk.compactMap(\.block).map { Array($0.utf8) }).count
                let moved = "\(counted(junk.count, "conversation", "conversations")) moved to Junk"
                lines.append(blocked == 0 ? moved : "\(moved), and \(counted(blocked, "sender", "senders")) blocked")
            }
            return lines
        }

        public func apply(to lists: inout TrustLists) {
            for person in people {
                if let name = person.name {
                    lists.acceptName(address: person.entry, name: name)
                } else {
                    try? lists.know(person.entry)
                }
            }
            for domain in domains {
                try? lists.know(domain)
            }
        }
    }

    public var people: [Person]
    public var organizations: [Organization]
    public var spam: [Spam]

    public init() {
        people = []
        organizations = []
        spam = []
    }

    public init(_ conversations: [TrustConversation], judgment: Judgment, trust: Trust, accounts: [TrustAccount]) {
        let owns = { (address: String) in accounts.contains { $0.owns(address) } }
        people = Self.people(conversations, judgment: judgment, trust: trust, owns: owns)
        organizations = Self.organizations(judgment, trust: trust, accounts: accounts, owns: owns)
        spam = Self.spam(judgment, trust: trust, owns: owns)
    }

    public var isEmpty: Bool {
        people.isEmpty && organizations.isEmpty && spam.isEmpty
    }

    public var choices: Choices {
        Choices(
            people: people.filter(\.isOn).map { KnownSender(entry: $0.address, name: $0.name) },
            domains: organizations.filter(\.isOn).map(\.domain),
            junk: spam.filter(\.isOn).map {
                .init(account: $0.account, conversation: $0.conversation, block: $0.blocks ? $0.sender : nil)
            }
        )
    }

    private static func people(
        _ conversations: [TrustConversation], judgment: Judgment, trust: Trust, owns: (String) -> Bool
    ) -> [Person] {
        struct Written {
            var address: String
            var times = 0
            var last: Double
            var name: (date: Double, text: String)?
        }
        let lists = Set(conversations.flatMap(\.messages).compactMap(\.mailingList?.post).map(bytes))
        var written: [[UInt8]: Written] = [:]
        for message in distinct(conversations, where: { Trust.mine(from: $0.from?.address, inSent: $0.inSent, owns: owns) }) {
            guard TrustText.addressKey(message.subject) != "unsubscribe" else { continue }
            for person in message.to + message.cc {
                let address = TrustText.addressKey(person.address)
                let key = Array(address.utf8)
                guard address.unicodeScalars.contains("@"), !owns(address), !trust.knows(address),
                      judgment.warnings(forEntry: address).isEmpty, !lists.contains(key) else { continue }
                var entry = written[key] ?? Written(address: address, last: message.date)
                entry.times += 1
                entry.last = max(entry.last, message.date)
                let name = TrustText.trimmed(person.name ?? "")
                if !name.isEmpty, bytes(name) != key, nameWarnings(name: name, address: address).isEmpty,
                   entry.name.map({ $0.date <= message.date }) ?? true {
                    entry.name = (message.date, name)
                }
                written[key] = entry
            }
        }
        return written.values
            .sorted { left, right in
                if left.times != right.times { return left.times > right.times }
                if left.last != right.last { return left.last > right.last }
                return TrustText.precedes(left.address, right.address)
            }
            .map { Person(isOn: true, address: $0.address, name: $0.name?.text) }
    }

    private static func organizations(
        _ judgment: Judgment, trust: Trust, accounts: [TrustAccount], owns: (String) -> Bool
    ) -> [Organization] {
        struct Mail {
            var domain: String
            var messages = 0
            var opened = 0
            var addresses: Set<[UInt8]> = []
        }
        let own = Set(accounts.flatMap { [$0.address] + $0.aliases }.map { Array(Hosts.addressDomain($0).utf8) })
        var domains: [[UInt8]: Mail] = [:]
        for message in distinct(judgment.conversations, where: \.inInbox) {
            guard let from = message.from else { continue }
            let address = TrustText.addressKey(from.address)
            let domain = Hosts.addressDomain(address)
            let key = Array(domain.utf8)
            guard !domain.isEmpty, !own.contains(key), !owns(address), !trust.knows(address),
                  Broad.sender(domain) == nil, !Broad.isSharedHost(domain) else { continue }
            var mail = domains[key] ?? Mail(domain: domain)
            mail.messages += 1
            mail.opened += message.seen ? 1 : 0
            mail.addresses.insert(Array(address.utf8))
            domains[key] = mail
        }
        return domains.values
            .filter { $0.messages >= often }
            .sorted { left, right in
                left.messages == right.messages ? TrustText.precedes(left.domain, right.domain) : left.messages > right.messages
            }
            .map { mail in
                let note: String? = if !judgment.warnings(forEntry: mail.domain).isEmpty {
                    "Some of its mail has a warning"
                } else if mail.opened == 0 {
                    "You have opened none of these"
                } else if mail.opened < opened {
                    "You have opened few of these"
                } else {
                    nil
                }
                return Organization(
                    isOn: note == nil, domain: mail.domain, messages: mail.messages, addresses: mail.addresses.count, note: note
                )
            }
    }

    private static func spam(_ judgment: Judgment, trust: Trust, owns: (String) -> Bool) -> [Spam] {
        judgment.conversations
            .filter { conversation in
                let own = conversation.ownMessages
                return own.contains(where: \.inInbox)
                    && !own.contains { Trust.mine(from: $0.from?.address, inSent: $0.inSent, owns: owns) }
            }
            .compactMap { conversation -> (date: Double, row: Spam)? in
                let own = conversation.ownMessages
                var reasons: [String] = []
                for text in own.flatMap(\.warnings).map(\.text) where !reasons.contains(where: { TrustText.same($0, text) }) {
                    reasons.append(text)
                }
                if conversation.likelyJunk {
                    reasons.append("Looks like your junk.")
                }
                guard !reasons.isEmpty, let first = own.first, let account = first.account else { return nil }
                let sender = first.from.map { TrustText.addressKey($0.address) }
                let title = TrustText.trimmed(first.subject)
                return (own.map(\.date).max() ?? 0, Spam(
                    isOn: false,
                    account: account,
                    conversation: conversation.id,
                    title: title.isEmpty ? "(No subject)" : title,
                    sender: sender,
                    blocks: sender.map { !owns($0) && !trust.knows($0) } ?? false,
                    reasons: reasons
                ))
            }
            .sorted { $0.date > $1.date }
            .map(\.row)
    }

    private static func distinct(
        _ conversations: [TrustConversation], where wanted: (TrustMessage) -> Bool
    ) -> [TrustMessage] {
        var seen: Set<[UInt8]> = []
        return conversations.flatMap(\.ownMessages).filter { message in
            wanted(message) && (message.id.map { seen.insert(Array($0.utf8)).inserted } ?? true)
        }
    }
}

private func bytes(_ address: String) -> [UInt8] {
    Array(TrustText.addressKey(address).utf8)
}

public func counted(_ count: Int, _ one: String, _ many: String) -> String {
    count == 1 ? "1 \(one)" : "\(count) \(many)"
}

public enum SetupStep: Int, CaseIterable, Sendable {
    case intro, permission, people, organizations, spam, finish

    public func next(in review: SetupReview) -> SetupStep {
        Self.allCases.first { $0.rawValue > rawValue && $0.hasContent(in: review) } ?? self
    }

    public func previous(in review: SetupReview) -> SetupStep {
        Self.allCases.last { $0.rawValue < rawValue && $0.hasContent(in: review) } ?? self
    }

    private func hasContent(in review: SetupReview) -> Bool {
        switch self {
        case .people: !review.people.isEmpty
        case .organizations: !review.organizations.isEmpty
        case .spam: !review.spam.isEmpty
        case .intro, .permission, .finish: true
        }
    }
}
