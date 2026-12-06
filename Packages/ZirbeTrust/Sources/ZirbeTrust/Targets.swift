// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

public struct Targets: Equatable, Sendable {
    private var exact: Set<[UInt8]> = []
    private var bySuffix: [[UInt8]: [Target]] = [:]

    private struct Target: Equatable, Sendable {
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
                    free: Broad.isFreeMail(domain)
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
        let free = Broad.isFreeMail(domain)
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

}

func oneEdit(_ a: String, _ b: String) -> Bool {
    edited(Array(a.unicodeScalars), Array(b.unicodeScalars))
}

private func edited(_ a: [Unicode.Scalar], _ b: [Unicode.Scalar]) -> Bool {
    guard abs(a.count - b.count) <= 1 else { return false }
    let shorter = min(a.count, b.count)
    var common = 0
    while common < shorter, a[common] == b[common] {
        common += 1
    }
    var ending = 0
    while ending < shorter - common, a[a.count - 1 - ending] == b[b.count - 1 - ending] {
        ending += 1
    }
    switch (a.count - common - ending, b.count - common - ending) {
    case (1, 1), (0, 1), (1, 0): return true
    case (2, 2): return a[common] == b[common + 1] && a[common + 1] == b[common]
    default: return false
    }
}

func mixedScript(_ domain: String) -> Bool {
    guard let (label, _) = Targets.firstLabel(Hosts.unicode(domain)) else { return false }
    return !AlphabetSet.isSingleScript(String(String.UnicodeScalarView(label)))
}
