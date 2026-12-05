// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

public struct Brand: Sendable {
    public let names: [String]
    public let domains: [String]

    public static let all: [Brand] = GeneratedTables.brands.split(separator: "\n").map { line in
        let fields = line.split(separator: "|")
        return Brand(
            names: fields[0].split(separator: ";").map(String.init),
            domains: fields[1].split(separator: " ").map(String.init)
        )
    }

    public func owns(_ domain: String) -> Bool {
        domains.contains { Hosts.same(domain, $0) || Hosts.endsWith(domain, "." + $0) }
    }
}
