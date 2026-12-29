// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

public enum Receipt: String, Sendable, Codable {
    case authenticated = "Authenticated"
    case unauthenticated = "Unauthenticated"
}

public enum Received {
    static let smtpProtocols: [(name: String, authenticated: Bool)] = TrustText.split(GeneratedTables.smtpProtocols, on: "\n").map { line in
        let parts = TrustText.split(line, on: "|")
        return (parts[0], parts[1] == "true")
    }

    public static func receipt(_ received: some Sequence<String>) -> Receipt? {
        for value in received {
            guard let word = protocolWord(value) else { continue }
            let lowered = TrustText.asciiLowercased(word)
            if let found = smtpProtocols.first(where: { $0.name == lowered }) {
                return found.authenticated ? .authenticated : .unauthenticated
            }
        }
        return nil
    }

    private static func protocolWord(_ value: String) -> String? {
        var plain = String.UnicodeScalarView()
        var depth = 0
        var scalars = value.unicodeScalars.makeIterator()
        while let scalar = scalars.next() {
            switch scalar {
            case "\\" where depth > 0:
                _ = scalars.next()
            case "(":
                depth += 1
            case ")" where depth > 0:
                depth -= 1
                plain.append(" ")
            case ";" where depth == 0:
                return following("with", in: String(plain))
            default:
                if depth == 0 {
                    plain.append(scalar)
                }
            }
        }
        return following("with", in: String(plain))
    }

    private static func following(_ keyword: String, in text: String) -> String? {
        let words = text.unicodeScalars
            .split { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" || $0 == "\u{0C}" }
            .map { String(String.UnicodeScalarView($0)) }
        guard let at = words.firstIndex(where: { TrustText.asciiLowercased($0) == keyword }), at + 1 < words.count else {
            return nil
        }
        return words[at + 1]
    }
}
