// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

struct PublicSuffixList: Sendable {
    private struct Node: Sendable {
        var isRule = false
        var wildcard = false
        var exceptions: Set<[UInt8]> = []
        var children: [[UInt8]: Int] = [:]
    }

    private var nodes = [Node()]

    static let shared = PublicSuffixList(GeneratedPublicSuffixes.rules)

    init(_ rules: String) {
        for line in rules.split(separator: "\n") {
            insert(String(line))
            if !line.allSatisfy(\.isASCII), let ascii = Self.asciiRule(String(line)) {
                insert(ascii)
            }
        }
    }

    private static func asciiRule(_ rule: String) -> String? {
        for prefix in ["!", "*."] where rule.utf8.starts(with: prefix.utf8) {
            return IDNA.toASCII(String(rule.unicodeScalars.dropFirst(prefix.unicodeScalars.count))).map { prefix + $0 }
        }
        return IDNA.toASCII(rule)
    }

    private mutating func insert(_ rule: String) {
        var labels = Array(rule.utf8).split(separator: UInt8(ascii: "."), omittingEmptySubsequences: false).map(Array.init)
        let leftmost = labels.removeFirst()
        var node = 0
        for label in labels.reversed() {
            node = child(of: node, label)
        }
        switch leftmost {
        case Array("*".utf8): nodes[node].wildcard = true
        case _ where leftmost.first == UInt8(ascii: "!"): nodes[node].exceptions.insert(Array(leftmost.dropFirst()))
        default: nodes[child(of: node, leftmost)].isRule = true
        }
    }

    private mutating func child(of node: Int, _ label: [UInt8]) -> Int {
        if let existing = nodes[node].children[label] {
            return existing
        }
        nodes.append(Node())
        nodes[node].children[label] = nodes.count - 1
        return nodes.count - 1
    }

    func suffix(_ name: [UInt8]) -> [UInt8]? {
        var labels = Array(name.split(separator: UInt8(ascii: "."), omittingEmptySubsequences: false).reversed())
        let fullyQualified = name.last == UInt8(ascii: ".")
        if fullyQualified {
            labels.removeFirst()
        }
        var length = find(labels.map(Array.init))
        if fullyQualified {
            length += 1
        }
        guard length > 0 else { return nil }
        return Array(name.suffix(length))
    }

    func domain(_ name: [UInt8]) -> [UInt8]? {
        guard let suffix = suffix(name), name.count >= suffix.count + 2 else { return nil }
        let subdomain = name[..<(name.count - 1 - suffix.count)]
        let root = subdomain.split(separator: UInt8(ascii: "."), omittingEmptySubsequences: false).last ?? []
        return Array(name.suffix(root.count + 1 + suffix.count))
    }

    private func find(_ labels: [[UInt8]]) -> Int {
        guard let top = labels.first else { return 0 }
        guard var node = nodes[0].children[top] else { return top.count }
        var length = top.count
        var found = length
        for label in labels.dropFirst() {
            if nodes[node].exceptions.contains(label) {
                return length
            }
            if let next = nodes[node].children[label] {
                node = next
                length += 1 + label.count
                if nodes[node].isRule {
                    found = length
                }
                continue
            }
            return nodes[node].wildcard ? length + 1 + label.count : found
        }
        return found
    }
}
