// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import ZirbeTrust

extension Participant {
    public func shownName(by trust: Trust) -> String? {
        trust.shown(address)
    }

    public func shown(by trust: Trust) -> String {
        shownName(by: trust) ?? Hosts.shownAddress(address)
    }

    public func named(by trust: Trust) -> Participant {
        Participant(address: address, claimedName: shownName(by: trust))
    }

    @MainActor
    public func shownName(in center: TrustCenter) -> String? {
        shownName(by: center.trust)
    }

    @MainActor
    public func shown(in center: TrustCenter) -> String {
        shown(by: center.trust)
    }
}

extension Message {
    public func named(by trust: Trust) -> Message {
        var named = self
        named.from = from?.named(by: trust)
        named.replyTo = replyTo.map { $0.named(by: trust) }
        named.to = to.map { $0.named(by: trust) }
        named.cc = cc.map { $0.named(by: trust) }
        return named
    }
}

extension Invite.Attendee {
    public func shown(by trust: Trust) -> String {
        trust.shown(address) ?? Hosts.shownAddress(address)
    }

    @MainActor
    public func shown(in center: TrustCenter) -> String {
        shown(by: center.trust)
    }
}
