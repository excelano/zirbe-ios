// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

func listTitle(name: String, id: String, deciding: TrustMessage?, listed: [TrustMessage]) -> String {
    if TrustText.same(name, id) {
        return Hosts.shown(id)
    }
    guard let deciding else { return name }
    guard let sender = deciding.from?.address, sender.unicodeScalars.contains("@") else {
        return Hosts.shown(id)
    }
    let named = Folded(name)
    let senderDomain = Hosts.addressDomain(sender)
    let brandsPosted = !addressDrawsWarning(sender)
        && Folded.brandNames
            .filter { !$0.brand.owns(senderDomain) && named.names($0.folded) }
            .allSatisfy { claimed in
                listed.contains { message in
                    message.from.map { claimed.brand.owns(Hosts.addressDomain($0.address)) } == true
                }
            }
    let claimed = nameWarnings(name: name, address: sender).contains { warning in
        guard brandsPosted, case .brand = warning else { return true }
        return false
    }
    return claimed ? Hosts.shown(senderDomain) : name
}

public func listTitle(held: [TrustMessage], id: String, account: TrustAccount) -> String {
    let listed = listMessages(held, account: account)
    let deciding = newest(listed)
    let list = deciding?.mailingList ?? TrustMailingList(id: id, name: id)
    return listTitle(name: list.name, id: list.id, deciding: deciding, listed: listed)
}

public struct SentByUser {
    private let ids: Set<[UInt8]>

    public init(_ held: [TrustMessage], account: TrustAccount) {
        ids = Set(held.compactMap { message in
            guard message.inSent, let from = message.from, account.owns(from.address) else { return nil }
            return message.id.map { Array($0.utf8) }
        })
    }

    public func contains(_ id: String?) -> Bool {
        id.map { ids.contains(Array($0.utf8)) } ?? false
    }
}

func listMessages(_ held: [TrustMessage], account: TrustAccount) -> [TrustMessage] {
    let sent = SentByUser(held, account: account)
    return held.filter { $0.mailingList != nil && !sent.contains($0.id) }
}

func newest(_ messages: [TrustMessage]) -> TrustMessage? {
    messages.reduce(nil as TrustMessage?) { kept, message in
        kept.map { message.date >= $0.date } ?? true ? message : kept
    }
}
