// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

public enum Broad: String, CaseIterable, Sendable {
    case publicSuffix = "PublicSuffix"
    case freeMail = "FreeMail"
    case sharedHost = "SharedHost"
    case forwarder = "Forwarder"

    public var reason: String {
        switch self {
        case .publicSuffix: "That would trust everyone at a public suffix."
        case .freeMail: "That would trust everyone with a free mail account; add the address instead."
        case .sharedHost: "Anyone can publish there, so it can't be approved."
        case .forwarder: "It forwards to other sites, so approving it would approve them all."
        }
    }

    static let freeMailDomains = lines(GeneratedTables.freeMail)
    static let sharedHosts = lines(GeneratedTables.sharedHosts)
    static let clickTrackers = lines(GeneratedTables.clickTrackers)

    public static func sender(_ entry: String) -> Broad? {
        if entry.unicodeScalars.contains("@") {
            return nil
        }
        if Hosts.isPublicSuffix(entry) {
            return .publicSuffix
        }
        let lowered = TrustText.lowercased(entry)
        return freeMailDomains.contains { Hosts.same($0, lowered) } ? .freeMail : nil
    }

    public static func site(_ host: String) -> Broad? {
        if isSharedHost(host) {
            return .sharedHost
        }
        if isClickTracker(host) {
            return .forwarder
        }
        return Hosts.isPublicSuffix(host) ? .publicSuffix : nil
    }

    public static func isSharedHost(_ host: String) -> Bool {
        listed(sharedHosts, host)
    }

    public static func isClickTracker(_ host: String) -> Bool {
        listed(clickTrackers, host)
    }

    public static func siteMatches(entry: String, host: String) -> Bool {
        let entry = TrustText.lowercased(Hosts.withoutTrailingDots(entry))
        let host = TrustText.lowercased(Hosts.withoutTrailingDots(host))
        return Hosts.same(host, entry) || Hosts.endsWith(host, "." + entry)
    }

    private static func listed(_ table: [String], _ host: String) -> Bool {
        let host = TrustText.lowercased(Hosts.withoutTrailingDots(host))
        return table.contains { Hosts.same(host, $0) || Hosts.endsWith(host, "." + $0) }
    }

    private static func lines(_ text: String) -> [String] {
        text.split(separator: "\n").map(String.init)
    }
}
