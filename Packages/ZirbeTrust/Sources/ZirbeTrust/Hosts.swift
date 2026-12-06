// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

public enum Hosts {
    public static func ascii(_ host: String) -> String? {
        let host = withoutTrailingDots(host)
        let ascii = TrustText.invisible(host) ? TrustText.lowercased(host) : IDNA.toASCII(host)
        return ascii?.isEmpty == false ? ascii : nil
    }

    public static func unicode(_ host: String) -> String {
        IDNA.toUnicode(host).text
    }

    public static func registrable(_ host: String) -> String? {
        guard let ascii = ascii(host), let domain = PublicSuffixList.shared.domain(Array(ascii.utf8)) else { return nil }
        return String(decoding: domain, as: UTF8.self)
    }

    public static func isPublicSuffix(_ host: String) -> Bool {
        guard let ascii = ascii(host) else { return false }
        return PublicSuffixList.shared.suffix(Array(ascii.utf8)) == Array(ascii.utf8)
    }

    public static func hostOf(_ address: String) -> String {
        normalized(TrustText.trimmed(split(address)?.domain ?? address))
    }

    public static func addressDomain(_ address: String) -> String {
        let host = hostOf(address)
        return registrable(host) ?? host
    }

    public static func shown(_ host: String) -> String {
        if TrustText.invisible(host) {
            return TrustText.visible(TrustText.lowercased(host))
        }
        let (unicode, valid) = IDNA.toUnicode(host)
        let labels = unicode.unicodeScalars.split(separator: ".", omittingEmptySubsequences: false)
        if !valid || !labels.allSatisfy({ AlphabetSet.isSingleScript(String($0)) }) {
            return IDNA.toASCII(host) ?? host
        }
        return unicode
    }

    public static func shownAddress(_ address: String) -> String {
        guard let (local, domain) = split(address) else { return TrustText.visible(shown(address)) }
        return TrustText.shownLocalPart(local) + "@" + TrustText.visible(shown(domain))
    }

    static func split(_ address: String) -> (local: String, domain: String)? {
        let scalars = address.unicodeScalars
        guard let at = scalars.lastIndex(of: "@") else { return nil }
        return (String(scalars[..<at]), String(scalars[scalars.index(after: at)...]))
    }

    static func withoutTrailingDots(_ host: String) -> String {
        var scalars = host.unicodeScalars
        while scalars.last == "." {
            scalars.removeLast()
        }
        return String(scalars)
    }

    static func normalized(_ host: String) -> String {
        TrustText.lowercased(withoutTrailingDots(host))
    }

    static func within(_ host: String, _ domain: String) -> Bool {
        same(host, domain) || host.utf8.reversed().starts(with: ("." + domain).utf8.reversed())
    }

    static func same(_ host: String, _ other: String) -> Bool {
        TrustText.same(host, other)
    }
}
