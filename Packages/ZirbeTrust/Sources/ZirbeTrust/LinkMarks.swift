// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

public enum LinkMark: Equatable, Sendable {
    case leave
    case red(host: String?)
    case lock
    case asAddress(String, red: Bool)
}

public struct LinkMarks: Sendable {
    public static let shownPath = 60

    public var sites: Sites
    public var claimed: String?
    public var targets: Targets
    public var asAddresses: Bool

    public init(sites: Sites, claimed: String?, targets: Targets, asAddresses: Bool) {
        self.sites = sites
        self.claimed = claimed
        self.targets = targets
        self.asAddresses = asAddresses
    }

    public func judge(href: String, text: String) -> JudgedLink? {
        judgeLink(href: href, text: text, sites: sites, claimed: claimed, targets: targets)
    }

    public func mark(href: String, text: String, holdsElement: Bool, holdsImage: Bool) -> LinkMark {
        guard let href = Self.followable(href), let link = judge(href: href, text: text) else { return .leave }
        let red = !link.opensAtOnce
        if !TrustText.trimmed(text).isEmpty {
            if asAddresses {
                return .asAddress(Self.shownAddress(link), red: red)
            }
            guard red else { return .leave }
            return .red(host: !holdsElement && namesSite(text: text, host: link.host) ? nil : Hosts.shown(link.host))
        }
        guard red else { return .leave }
        return holdsImage ? .lock : .red(host: Hosts.shown(link.host))
    }

    private static func followable(_ href: String) -> String? {
        let href = TrustText.trimmed(href)
        let scheme = href.unicodeScalars.prefix { $0 != ":" }.map(Punycode.lowercasedASCII)
        let lowered = String(String.UnicodeScalarView(scheme))
        guard ["https", "http"].contains(where: { Hosts.same($0, lowered) }), href.unicodeScalars.count > scheme.count + 1 else { return nil }
        return href
    }

    private static func shownAddress(_ link: JudgedLink) -> String {
        let path = WebAddress(link.address)?.path ?? ""
        let shown = Hosts.same(path, "/") ? [] : Array(path.unicodeScalars)
        let cut = String(String.UnicodeScalarView(shown.prefix(shownPath)))
        return Hosts.shown(link.host) + cut + (shown.count > shownPath ? "\u{2026}" : "")
    }
}
