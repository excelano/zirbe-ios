// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

public struct Brand: Sendable {
    public let names: [String]
    public let domains: [String]

    public static let all: [Brand] = TrustText.split(GeneratedTables.brands, on: "\n").map { line in
        let fields = TrustText.split(line, on: "|")
        return Brand(
            names: TrustText.split(fields.first ?? "", on: ";"),
            domains: TrustText.split(fields.dropFirst().first ?? "", on: " ")
        )
    }

    public func owns(_ domain: String) -> Bool {
        domains.contains { Hosts.same(domain, $0) || Hosts.endsWith(domain, "." + $0) }
    }
}
