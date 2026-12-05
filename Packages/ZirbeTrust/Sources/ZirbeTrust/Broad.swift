// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

public enum Broad: CaseIterable, Error, Sendable {
    case publicSuffix
    case freeMail
    case sharedHost
    case forwarder

    public var key: String {
        switch self {
        case .publicSuffix: "PublicSuffix"
        case .freeMail: "FreeMail"
        case .sharedHost: "SharedHost"
        case .forwarder: "Forwarder"
        }
    }

    public var reason: String {
        Self.reasons[key] ?? ""
    }

    private static let reasons: [String: String] = Dictionary(
        TrustText.split(GeneratedTables.broadReasons, on: "\n").compactMap { line in
            let fields = TrustText.split(line, on: "|", limit: 1)
            return fields.count == 2 ? (fields[0], fields[1]) : nil
        },
        uniquingKeysWith: { first, _ in first }
    )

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
}
