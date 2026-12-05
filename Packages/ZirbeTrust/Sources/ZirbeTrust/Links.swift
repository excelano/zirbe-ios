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

public enum LinkWarning: Equatable, Sendable {
    case numeric
    case encoded(shown: String)
    case wordPress
    case lookAlike(like: String)
    case outsideBrand(brand: String, tracking: Bool)
    case unfollowed

    public var kind: String {
        switch self {
        case .numeric: "Numeric"
        case .encoded: "Encoded"
        case .wordPress: "WordPress"
        case .lookAlike: "LookAlike"
        case .outsideBrand: "OutsideBrand"
        case .unfollowed: "Unfollowed"
        }
    }

    public func text(host: String) -> String {
        let shown = Hosts.shown(host)
        switch self {
        case .numeric:
            return "This link goes to a numeric address, \(shown), not a named site."
        case .encoded(let reads):
            return "The site's name is written with international letters: it reads \(reads) but is \(TrustText.visible(host)). Letters that look alike are a common trick."
        case .wordPress:
            return "This link goes into a website's WordPress files, where a hacked site keeps a phishing page."
        case .lookAlike(let like):
            return "\(shown) looks like \(Hosts.shown(like))."
        case .outsideBrand(let brand, false):
            return "The sender calls itself \(brand), but this link leaves \(brand)'s sites."
        case .outsideBrand(let brand, true):
            return "The sender calls itself \(brand), but this link goes through \(shown), a click-tracking service, so where it ends up isn't known until it opens."
        case .unfollowed:
            return "This link passes through more redirects than Zirbe follows, so where it ends up isn't known."
        }
    }

    private var fields: [String] {
        switch self {
        case .numeric, .wordPress, .unfollowed: []
        case .encoded(let shown): [shown]
        case .lookAlike(let like): [like]
        case .outsideBrand(let brand, let tracking): [brand, String(tracking)]
        }
    }

    public static func == (left: LinkWarning, right: LinkWarning) -> Bool {
        left.kind == right.kind && left.fields.map { Array($0.utf8) } == right.fields.map { Array($0.utf8) }
    }
}

public struct JudgedLink: Sendable {
    public let address: String
    public let host: String
    public let written: String?
    public let approved: Bool
    public let approve: String?
    public let warnings: [LinkWarning]
    public let tracking: Bool
    public let shared: Bool
    public let cleaned: String?

    public var opensAtOnce: Bool {
        approved && warnings.isEmpty
    }
}

public func destination(href: String, text: String) -> WebAddress? {
    guard let (linked, shown) = resolved(href: href, text: text) else { return nil }
    return shown ?? linked
}

public func judgeLink(href: String, text: String, sites: Sites, claimed: String?, targets: Targets) -> JudgedLink? {
    guard let (linked, shown) = resolved(href: href, text: text) else { return nil }
    let written = shown == nil ? nil : linked.host.map(normalized)
    let unfollowed = shown == nil && wrapper(linked) != nil
    let to = shown ?? linked
    guard let toHost = to.host else { return nil }
    let host = normalized(toHost)
    let numeric = to.hostKind == .ipv4 || to.hostKind == .ipv6
    let tracking = Broad.isClickTracker(host)
    let site = Hosts.registrable(host) ?? host
    var warnings: [LinkWarning] = []
    if numeric {
        warnings.append(.numeric)
    }
    if TrustText.split(host, on: ".", keepingEmpty: true).contains(where: { startsWith($0, "xn--") }) {
        warnings.append(.encoded(shown: TrustText.visible(IDNA.toUnicode(host).text)))
    }
    if to.pathSegments?.contains(where: { segment in
        wordPressFolders.contains { Hosts.same(asciiLowercased(segment), $0) }
    }) == true {
        warnings.append(.wordPress)
    }
    if !numeric, let like = targets.lookAlike(site) {
        warnings.append(.lookAlike(like: like))
    }
    if let brand = claimed.flatMap(brandNamed), !brand.domains.contains(where: { Broad.siteMatches(entry: $0, host: host) }) {
        warnings.append(.outsideBrand(brand: brand.names[0], tracking: tracking))
    }
    if unfollowed {
        warnings.append(.unfollowed)
    }
    let approve = !numeric && warnings.isEmpty && Broad.site(host) == nil && Broad.site(site) == nil ? site : nil
    let address = to.serialization
    let cleaned = untracked(to).serialization
    return JudgedLink(
        address: address,
        host: host,
        written: written,
        approved: !unfollowed && sites.approves(host),
        approve: approve,
        warnings: warnings,
        tracking: tracking,
        shared: Broad.isSharedHost(host),
        cleaned: cleaned == address ? nil : cleaned
    )
}

public func namesSite(text: String, host: String) -> Bool {
    shownAddress(text)?.host.map { sameSite($0, host) } ?? false
}

public func qrLinks(_ payloads: [String]) -> [String] {
    var found: [String] = []
    for payload in payloads {
        let payload = TrustText.trimmed(payload)
        guard let address = WebAddress(payload), isWeb(address), address.host?.isEmpty == false else { continue }
        if !found.contains(where: { $0.utf8.elementsEqual(payload.utf8) }) {
            found.append(payload)
        }
    }
    return found
}

private let trackingParameters = TrustText.split(GeneratedTables.trackingParameters, on: "\n")
private let wordPressFolders = TrustText.split(GeneratedTables.wordpressFolders, on: "\n")

private func normalized(_ host: String) -> String {
    TrustText.lowercased(Hosts.withoutTrailingDots(host))
}

private func asciiLowercased(_ text: String) -> String {
    String(String.UnicodeScalarView(text.unicodeScalars.map(Punycode.lowercasedASCII)))
}

private func startsWith(_ text: String, _ prefix: String) -> Bool {
    text.unicodeScalars.starts(with: prefix.unicodeScalars)
}

private func isWeb(_ address: WebAddress) -> Bool {
    Hosts.same(address.scheme, "https") || Hosts.same(address.scheme, "http")
}

private func resolved(href: String, text: String) -> (linked: WebAddress, shown: WebAddress?)? {
    guard let parsed = WebAddress(TrustText.trimmed(href)) else { return nil }
    let linked = unwrapped(parsed)
    guard let host = linked.host else { return nil }
    let shown = shownAddress(text).flatMap { shown in
        shown.host.map { !sameSite($0, host) } == true ? shown : nil
    }
    return (linked, shown)
}

private func shownAddress(_ text: String) -> WebAddress? {
    var scalars = TrustText.trimmed(text).unicodeScalars[...]
    while scalars.first == "(" {
        scalars.removeFirst()
    }
    while let last = scalars.last, ".,;:)".unicodeScalars.contains(last) {
        scalars.removeLast()
    }
    let text = String(String.UnicodeScalarView(scalars))
    if scalars.isEmpty || scalars.contains(where: TrustText.isWhitespace) {
        return nil
    }
    guard let address = WebAddress(TrustText.holds(text, "://") ? text : "https://" + text),
          isWeb(address), address.username.isEmpty, address.password == nil,
          let host = address.host.map(Hosts.withoutTrailingDots),
          let dot = host.unicodeScalars.lastIndex(of: ".") else { return nil }
    let top = String(host.unicodeScalars[host.unicodeScalars.index(after: dot)...])
    let named = top.utf8.count >= 2 && top.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("A"..."Z").contains($0) }
    return named || startsWith(top, "xn--") ? address : nil
}

private func sameSite(_ named: String, _ host: String) -> Bool {
    let bare = { (host: String) -> String in
        let host = asciiLowercased(Hosts.withoutTrailingDots(host))
        return startsWith(host, "www.") ? String(host.unicodeScalars.dropFirst(4)) : host
    }
    let (named, host) = (bare(named), bare(host))
    return Hosts.same(host, named) || Hosts.endsWith(host, "." + named)
}

private func unwrapped(_ address: WebAddress) -> WebAddress {
    var address = address
    for _ in 0..<GeneratedTables.unwrappedLevels {
        guard let inner = wrapped(address) else { break }
        address = inner
    }
    return address
}

private func wrapped(_ address: WebAddress) -> WebAddress? {
    let inner: String?
    switch wrapper(address) {
    case .safeLink: inner = parameter(address, "url")
    case .google: inner = parameter(address, "q") ?? parameter(address, "url")
    case nil: return nil
    }
    guard let inner, let parsed = WebAddress(inner), isWeb(parsed), parsed.host?.isEmpty == false else { return nil }
    return parsed
}

private enum Wrapper {
    case safeLink
    case google
}

private func wrapper(_ address: WebAddress) -> Wrapper? {
    guard let host = address.host.map(normalized) else { return nil }
    if Broad.listed([GeneratedTables.safeLinks], host) {
        return .safeLink
    }
    var path = address.path.unicodeScalars[...]
    while path.last == "/" {
        path.removeLast()
    }
    let isRedirect = Hosts.same(asciiLowercased(String(String.UnicodeScalarView(path))), "/url")
    let google = Hosts.registrable(host).flatMap { TrustText.split($0, on: ".", keepingEmpty: true).first }.map { Hosts.same($0, "google") } == true
    return isRedirect && google ? .google : nil
}

private func untracked(_ address: WebAddress) -> WebAddress {
    let kept = address.queryPairs.filter { pair in
        let name = asciiLowercased(pair.name)
        return !startsWith(name, "utm_") && !trackingParameters.contains { Hosts.same($0, name) }
    }
    return kept.isEmpty ? address.withoutQuery() : address.withQueryPairs(kept)
}

private func parameter(_ address: WebAddress, _ name: String) -> String? {
    address.queryPairs.first { Hosts.same($0.name, name) }?.value
}
