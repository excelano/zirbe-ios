// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

public struct Sites: Sendable {
    public var approved: [String]
    public var vouched: String?

    public init(approved: [String], vouched: String?) {
        self.approved = approved
        self.vouched = vouched
    }

    public func approves(_ host: String) -> Bool {
        if Broad.isSharedHost(host) || Broad.isClickTracker(host) {
            return false
        }
        if approved.contains(where: { Broad.siteMatches(entry: $0, host: host) }) {
            return true
        }
        guard let vouched else { return false }
        let domain = TrustText.lowercased(Hosts.withoutTrailingDots(vouched))
        return Broad.sender(domain) == nil
            && !Broad.isSharedHost(domain)
            && Hosts.registrable(host).map { Hosts.same($0, domain) } == true
    }
}
