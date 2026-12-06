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
    let listed = held.filter { $0.mailingList != nil }
    let list = newest(listed)?.mailingList ?? TrustMailingList(id: id, name: id)
    return listTitle(name: list.name, id: list.id, deciding: listDeciding(held, account: account), listed: listed)
}

func listDeciding(_ held: [TrustMessage], account: TrustAccount) -> TrustMessage? {
    let sent = Set(held.filter(\.inSent).compactMap { $0.id.map { Array($0.utf8) } })
    let sentByUser = { (message: TrustMessage) -> Bool in
        guard let from = message.from, account.owns(from.address), let id = message.id else { return false }
        return sent.contains(Array(id.utf8))
    }
    return newest(held.filter { $0.mailingList != nil && !sentByUser($0) })
}

func newest(_ messages: [TrustMessage]) -> TrustMessage? {
    messages.reduce(nil as TrustMessage?) { kept, message in
        kept.map { message.date >= $0.date } ?? true ? message : kept
    }
}
