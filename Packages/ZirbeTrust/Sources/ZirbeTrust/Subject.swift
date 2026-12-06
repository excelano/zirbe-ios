// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

public enum Subject {
    public static func normalized(_ subject: String) -> String {
        String(String.UnicodeScalarView(prefixes(subject).rest))
    }

    public static func isReply(_ subject: String) -> Bool {
        prefixes(subject).firstIsReply == true
    }

    private static let marks = words(GeneratedTables.forwardPrefixes).map { ($0, false) }
        + words(GeneratedTables.replyPrefixes).map { ($0, true) }

    private static func prefixes(_ subject: String) -> (firstIsReply: Bool?, rest: ArraySlice<Unicode.Scalar>) {
        var rest = TrustText.trimmed(Array(subject.unicodeScalars)[...])
        var first: Bool?
        while true {
            let lower = rest.map(TrustText.asciiLowercased)
            guard let (prefix, isReply) = marks.first(where: { lower.starts(with: $0.0) }) else { break }
            var at = rest.startIndex + prefix.count
            if rest[at...].first == "[", let close = rest[at...].firstIndex(of: "]"),
               rest[(at + 1)..<close].allSatisfy({ ("0"..."9").contains($0) }) {
                at = close + 1
            }
            guard rest[at...].first == ":" else { break }
            first = first ?? isReply
            rest = rest[(at + 1)...].drop(while: TrustText.isWhitespace)
        }
        return (first, rest)
    }

    private static func words(_ table: String) -> [[Unicode.Scalar]] {
        TrustText.split(table, on: "\n").map { Array($0.unicodeScalars) }
    }
}
