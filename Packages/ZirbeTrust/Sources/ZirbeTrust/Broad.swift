// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

public enum Broad: CaseIterable, Error, Sendable {
    case publicSuffix
    case freeMail
    case sharedHost
    case sharedPart
    case forwarder

    var key: String {
        switch self {
        case .publicSuffix: "PublicSuffix"
        case .freeMail: "FreeMail"
        case .sharedHost: "SharedHost"
        case .sharedPart: "SharedPart"
        case .forwarder: "Forwarder"
        }
    }

    public var reason: String {
        switch self {
        case .publicSuffix: GeneratedTables.publicSuffixReason
        case .freeMail: GeneratedTables.freeMailReason
        case .sharedHost: GeneratedTables.sharedHostReason
        case .sharedPart: GeneratedTables.sharedPartReason
        case .forwarder: GeneratedTables.forwarderReason
        }
    }

    private static let freeMailDomains = Set(TrustText.split(GeneratedTables.freeMail, on: "\n").map { Array($0.utf8) })
    static let sharedHosts = TrustText.split(GeneratedTables.sharedHosts, on: "\n")
    static let clickTrackers = TrustText.split(GeneratedTables.clickTrackers, on: "\n")

    static func isFreeMail(_ domain: String) -> Bool {
        freeMailDomains.contains(Array(domain.utf8))
    }

    public static func sender(_ entry: String) -> Broad? {
        if entry.unicodeScalars.contains("@") {
            return nil
        }
        if Hosts.isPublicSuffix(entry) {
            return .publicSuffix
        }
        return isFreeMail(TrustText.lowercased(entry)) ? .freeMail : nil
    }

    public static func site(_ host: String) -> Broad? {
        if isSharedHost(host) {
            return .sharedHost
        }
        if isClickTracker(host) {
            return .forwarder
        }
        if Hosts.isPublicSuffix(host) {
            return .publicSuffix
        }
        return sharedHosts.contains { siteMatches(entry: host, host: $0) } ? .sharedPart : nil
    }

    public static func approvableSite(_ host: String) -> Result<String, Broad> {
        if let broad = site(host) {
            return .failure(broad)
        }
        let host = Hosts.normalized(host)
        let domain = Hosts.registrable(host) ?? host
        switch site(domain) {
        case nil: return .success(domain)
        case .sharedPart: return .success(host)
        case let broad?: return .failure(broad)
        }
    }

    public static func isSharedHost(_ host: String) -> Bool {
        listed(sharedHosts, host)
    }

    public static func isClickTracker(_ host: String) -> Bool {
        listed(clickTrackers, host)
    }

    public static func siteMatches(entry: String, host: String) -> Bool {
        Hosts.within(Hosts.normalized(host), Hosts.normalized(entry))
    }

    static func listed(_ table: [String], _ host: String) -> Bool {
        let host = Hosts.normalized(host)
        return table.contains { Hosts.within(host, $0) }
    }
}
