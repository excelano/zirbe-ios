// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

public func listTitle(name: String, id: String, deciding: TrustMessage?, listed: [TrustMessage]) -> String {
    if Hosts.same(name, id) {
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

public func listDeciding(_ held: [TrustMessage], account: TrustAccount) -> TrustMessage? {
    let sentByUser = { (message: TrustMessage) -> Bool in
        guard let from = message.from, account.owns(from.address), let id = message.id else { return false }
        return held.contains { copy in copy.inSent && copy.id.map { Hosts.same($0, id) } == true }
    }
    return held
        .filter { $0.mailingList != nil && !sentByUser($0) }
        .reduce(nil as TrustMessage?) { kept, message in
            kept.map { message.date >= $0.date } == false ? kept : message
        }
}
