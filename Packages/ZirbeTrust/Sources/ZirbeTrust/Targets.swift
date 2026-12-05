// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

public struct Targets: Sendable {
    private var exact: Set<[UInt8]> = []
    private var bySuffix: [[UInt8]: [Target]] = [:]

    private struct Target: Sendable {
        let domain: String
        let label: [Unicode.Scalar]
        let long: Bool
        let skeleton: [UInt8]
        let free: Bool
    }

    static let brands = Targets(Brand.all.flatMap(\.domains))

    public init(_ domains: some Sequence<String>) {
        for entry in domains {
            let domain = Hosts.addressDomain(entry)
            guard exact.insert(Array(domain.utf8)).inserted else { continue }
            let shown = Hosts.unicode(domain)
            guard let (label, suffix) = Self.firstLabel(shown) else { continue }
            bySuffix[Array(suffix.utf8), default: []].append(
                Target(
                    domain: domain,
                    label: label,
                    long: label.count >= GeneratedTables.shortestEdited,
                    skeleton: Array(TrustText.skeleton(shown).utf8),
                    free: Self.isFreeMail(domain)
                )
            )
        }
    }

    public func lookAlike(_ domain: String) -> String? {
        if exact.contains(Array(domain.utf8)) {
            return nil
        }
        let shown = Hosts.unicode(domain)
        guard let (label, suffix) = Self.firstLabel(shown), let targets = bySuffix[Array(suffix.utf8)] else {
            return nil
        }
        let free = Self.isFreeMail(domain)
        let long = label.count >= GeneratedTables.shortestEdited
        let shape = Array(TrustText.skeleton(shown).utf8)
        return targets.first { target in
            !(free && target.free)
                && ((long && target.long && edited(label, target.label)) || target.skeleton == shape)
        }?.domain
    }

    static func firstLabel(_ text: String) -> (label: [Unicode.Scalar], suffix: String)? {
        let scalars = text.unicodeScalars
        guard let dot = scalars.firstIndex(of: ".") else { return nil }
        return (Array(scalars[..<dot]), String(scalars[scalars.index(after: dot)...]))
    }

    private static func isFreeMail(_ domain: String) -> Bool {
        Broad.freeMailDomains.contains { Hosts.same($0, domain) }
    }
}

public func oneEdit(_ a: String, _ b: String) -> Bool {
    edited(Array(a.unicodeScalars), Array(b.unicodeScalars))
}

private func edited(_ a: [Unicode.Scalar], _ b: [Unicode.Scalar]) -> Bool {
    let common = zip(a, b).prefix { $0 == $1 }.count
    let (a, b) = (a[common...], b[common...])
    let ending = min(zip(a.reversed(), b.reversed()).prefix { $0 == $1 }.count, min(a.count, b.count))
    let (x, y) = (Array(a.dropLast(ending)), Array(b.dropLast(ending)))
    switch (x.count, y.count) {
    case (1, 1), (0, 1), (1, 0): return true
    case (2, 2): return x[0] == y[1] && x[1] == y[0]
    default: return false
    }
}

public func mixedScript(_ domain: String) -> Bool {
    guard let (label, _) = Targets.firstLabel(Hosts.unicode(domain)) else { return false }
    return !AlphabetSet.isSingleScript(String(String.UnicodeScalarView(label)))
}
