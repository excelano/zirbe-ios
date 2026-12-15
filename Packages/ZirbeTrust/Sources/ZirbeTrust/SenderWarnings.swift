// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

public enum SenderWarning: Hashable, Sendable {
    case brand(brand: String, domain: String)
    case invisible
    case addressInName(domain: String)
    case fakeReply
    case lookAlike(domain: String, like: String)
    case mixedScript(from: String)
    case ownDomain(domain: String)

    public var kind: String {
        switch self {
        case .brand: "Brand"
        case .invisible: "Invisible"
        case .addressInName: "AddressInName"
        case .fakeReply: "FakeReply"
        case .lookAlike: "LookAlike"
        case .mixedScript: "MixedScript"
        case .ownDomain: "OwnDomain"
        }
    }

    public var text: String {
        switch self {
        case .brand(let brand, let domain):
            "Calls itself \(brand), but writes from \(Hosts.shown(domain)), which is not \(brand)'s."
        case .invisible:
            "Its name or address hides invisible characters."
        case .addressInName(let domain):
            "Its name holds an address at \(Hosts.shown(domain)), not the address it writes from."
        case .fakeReply:
            "Looks like a reply, but you never wrote in this conversation."
        case .lookAlike(let domain, let like):
            "Writes from \(Hosts.shown(domain)), which looks like \(Hosts.shown(like))."
        case .mixedScript(let from):
            "Writes from \(Hosts.shownAddress(from)), whose name mixes alphabets."
        case .ownDomain(let domain):
            "Writes from your domain, \(Hosts.shown(domain)), but wasn't sent by anyone signed in to your mail server."
        }
    }

    private var fields: [String] {
        switch self {
        case .brand(let brand, let domain): [brand, domain]
        case .invisible, .fakeReply: []
        case .addressInName(let domain): [domain]
        case .lookAlike(let domain, let like): [domain, like]
        case .mixedScript(let from): [from]
        case .ownDomain(let domain): [domain]
        }
    }

    public var clearedByKnowing: Bool {
        if case .ownDomain = self {
            return false
        }
        return true
    }

    public static func == (left: SenderWarning, right: SenderWarning) -> Bool {
        left.kind == right.kind && left.fields.map { Array($0.utf8) } == right.fields.map { Array($0.utf8) }
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(kind)
        for field in fields {
            hasher.combine(Array(field.utf8))
        }
    }
}

struct Folded: Sendable {
    let byShape: [Unicode.Scalar]
    let byLetter: [Unicode.Scalar]

    init(_ text: String) {
        let kept = TrustText.nfkc(text).unicodeScalars.filter { !TrustText.isFormat($0) }
        let words = kept.split(whereSeparator: TrustText.isWhitespace).map { String(String.UnicodeScalarView($0)) }
        byShape = Array(words.map { TrustText.lowercased(TrustText.skeleton($0)) }.joined(separator: " ").unicodeScalars)
        byLetter = Array(words.map { TrustText.lowercased(TrustText.skeleton(TrustText.lowercased($0))) }.joined(separator: " ").unicodeScalars)
    }

    func names(_ brandName: Folded) -> Bool {
        holdsWord(byShape, brandName.byShape) || holdsWord(byLetter, brandName.byLetter)
    }

    static let brandNames: [(brand: Brand, name: String, folded: Folded)] = Brand.all.flatMap { brand in
        brand.names.map { (brand: brand, name: $0, folded: Folded($0)) }
    }
}

func holdsWord(_ text: [Unicode.Scalar], _ word: [Unicode.Scalar]) -> Bool {
    var at = 0
    while at + word.count <= text.count {
        guard text[at..<(at + word.count)].elementsEqual(word) else {
            at += 1
            continue
        }
        let end = at + word.count
        if !(at > 0 && TrustText.isAlphanumeric(text[at - 1])) && !(end < text.count && TrustText.isAlphanumeric(text[end])) {
            return true
        }
        at = word.isEmpty ? at + 1 : end
    }
    return false
}

func brandNamed(_ claimed: String) -> Brand? {
    let claimed = Folded(claimed)
    return Folded.brandNames.first { claimed.names($0.folded) }?.brand
}

public func nameWarnings(name: String, address: String) -> [SenderWarning] {
    let host = Hosts.hostOf(address)
    return NameFacts(name).faults(domain: Hosts.registrable(host) ?? host, hiddenAddress: false)
}

func addressDrawsWarning(_ address: String) -> Bool {
    let host = Hosts.hostOf(address)
    let domain = Hosts.registrable(host) ?? host
    return TrustText.invisible(address)
        || !AlphabetSet.isSingleScript(localPart(address))
        || mixedScript(domain)
        || Targets.brands.lookAlike(domain) != nil
}

public func home(account: TrustAccount, messages: some Sequence<TrustMessage>) -> [String]? {
    let signedIn = messages.contains { message in
        message.receipt == .authenticated && message.from.map { account.owns($0.address) } == true
    }
    guard signedIn else { return nil }
    let domains = ([account.address] + account.aliases)
        .map { address in
            let host = Hosts.hostOf(address)
            return Hosts.registrable(host) ?? host
        }
        .filter { !$0.isEmpty && !Broad.isFreeMail($0) && !Hosts.isPublicSuffix($0) }
        .sorted(by: TrustText.precedes)
    return domains.enumerated().filter { at, domain in at == 0 || Array(domains[at - 1].utf8) != Array(domain.utf8) }.map(\.element)
}

struct Judge {
    private let known: (String) -> Bool
    private let own: (String) -> Bool
    private let mine: (TrustMessage) -> Bool
    private let writtenTo: Set<[UInt8]>
    private let targets: Targets
    private let home: (TrustMessage) -> [String]?
    private let seen = Seen()

    init(
        known: @escaping (String) -> Bool,
        own: @escaping (String) -> Bool,
        mine: @escaping (TrustMessage) -> Bool,
        writtenTo: some Sequence<String>,
        targets: Targets,
        home: @escaping (TrustMessage) -> [String]?
    ) {
        self.known = known
        self.own = own
        self.mine = mine
        self.writtenTo = Set(writtenTo.map { Array($0.utf8) })
        self.targets = targets
        self.home = home
    }

    func warnings(in conversation: TrustConversation) -> [[SenderWarning]] {
        var answered: Bool?
        return conversation.messages.map { messageWarnings($0, in: conversation, answered: &answered) }
    }

    private func messageWarnings(
        _ message: TrustMessage,
        in conversation: TrustConversation,
        answered: inout Bool?
    ) -> [SenderWarning] {
        guard let from = message.from, !message.isReaction, !mine(message) else {
            return []
        }
        let sender = domain(of: from.address)
        var found: [SenderWarning] = []
        if message.receipt == .unauthenticated, home(message)?.contains(where: { Array($0.utf8) == Array(sender.registrable.utf8) }) == true {
            found.append(.ownDomain(domain: sender.registrable))
        }
        if known(from.address) {
            return found
        }
        found += facts(of: from.claimed ?? from.name ?? "").faults(
            domain: sender.registrable,
            hiddenAddress: TrustText.invisible(from.address)
        )
        if fakeReply(message, in: conversation, answered: &answered) {
            found.append(.fakeReply)
        }
        if let like = sender.lookAlike {
            found.append(.lookAlike(domain: sender.registrable, like: like))
        }
        if !AlphabetSet.isSingleScript(localPart(from.address)) {
            found.append(.mixedScript(from: from.address))
        } else if sender.mixedScript {
            found.append(.mixedScript(from: sender.registrable))
        }
        return found
    }

    private func fakeReply(_ message: TrustMessage, in conversation: TrustConversation, answered: inout Bool?) -> Bool {
        guard Subject.isReply(message.subject), !message.isListMail, message.mailingList == nil,
              (message.to + message.cc).contains(where: { own($0.address) }) else {
            return false
        }
        let before = answered ?? answeredBefore(conversation)
        answered = before
        return !before
    }

    private func answeredBefore(_ conversation: TrustConversation) -> Bool {
        conversation.messages.contains(where: mine)
            || conversation.members.contains { member in
                known(member.address) || writtenTo.contains(Array(TrustText.lowercased(member.address).utf8))
            }
    }

    private func domain(of address: String) -> SenderDomain {
        let host = Hosts.hostOf(address)
        let key = Array(host.utf8)
        if let known = seen.domains[key] {
            return known
        }
        let registrable = Hosts.registrable(host) ?? host
        let domain = SenderDomain(
            registrable: registrable,
            lookAlike: targets.lookAlike(registrable),
            mixedScript: mixedScript(registrable)
        )
        seen.domains[key] = domain
        return domain
    }

    private func facts(of claimed: String) -> NameFacts {
        let key = Array(claimed.utf8)
        if let facts = seen.names[key] {
            return facts
        }
        let facts = NameFacts(claimed)
        seen.names[key] = facts
        return facts
    }
}

private struct SenderDomain {
    let registrable: String
    let lookAlike: String?
    let mixedScript: Bool
}


private final class Seen {
    var domains: [[UInt8]: SenderDomain] = [:]
    var names: [[UInt8]: NameFacts] = [:]
}

private struct NameFacts {
    private let brands: [(brand: Brand, name: String)]
    private let invisible: Bool
    private let domains: [String]

    init(_ claimed: String) {
        let named = Folded(claimed)
        brands = Folded.brandNames.filter { named.names($0.folded) }.map { ($0.brand, $0.name) }
        invisible = TrustText.invisible(claimed)
        domains = addresses(in: claimed).map(Hosts.addressDomain)
    }

    func faults(domain: String, hiddenAddress: Bool) -> [SenderWarning] {
        var found: [SenderWarning] = []
        if let brand = brands.first(where: { !$0.brand.owns(domain) }) {
            found.append(.brand(brand: brand.name, domain: domain))
        }
        if invisible || hiddenAddress {
            found.append(.invisible)
        }
        if let other = domains.first(where: { !Hosts.same($0, domain) }) {
            found.append(.addressInName(domain: other))
        }
        return found
    }
}

private func addresses(in text: String) -> [String] {
    let separators = Set("<>()[]\"',;:".unicodeScalars)
    return text.unicodeScalars
        .split(omittingEmptySubsequences: false) { TrustText.isWhitespace($0) || separators.contains($0) }
        .map { token in
            let end = token.lastIndex(where: TrustText.isAlphanumeric).map(token.index(after:)) ?? token.startIndex
            return String(String.UnicodeScalarView(token[..<end]))
        }
        .filter { token in
            guard let (local, host) = Hosts.split(token) else { return false }
            return !local.isEmpty && host.unicodeScalars.contains(".")
        }
}

private func localPart(_ address: String) -> String {
    Hosts.split(address)?.local ?? ""
}
