// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

public enum TrustText {
    public static func isFormat(_ scalar: Unicode.Scalar) -> Bool {
        UnicodeTables.format.contains(scalar)
    }

    public static func invisible(_ text: String) -> Bool {
        text.unicodeScalars.contains(where: isFormat)
    }

    public static func visible(_ text: String) -> String {
        writtenOut(text, hidden: isFormat)
    }

    public static func writtenOut(_ text: String, hidden: (Unicode.Scalar) -> Bool) -> String {
        var written = ""
        for scalar in text.unicodeScalars {
            if hidden(scalar) {
                let code = String(scalar.value, radix: 16, uppercase: true)
                written += "<U+\(String(repeating: "0", count: max(0, 4 - code.count)))\(code)>"
            } else {
                written.unicodeScalars.append(scalar)
            }
        }
        return written
    }

    public static func skeleton(_ text: String) -> String {
        var shapes: [Unicode.Scalar] = []
        for scalar in decomposed(text.unicodeScalars, compatible: false)
        where !UnicodeTables.ignorable.contains(scalar) {
            shapes += UnicodeTables.skeletons[scalar] ?? [scalar]
        }
        return string(decomposed(shapes, compatible: false))
    }

    public static func shownLocalPart(_ local: String) -> String {
        if AlphabetSet.isSingleScript(local) {
            return visible(local)
        }
        let main = AlphabetSet.mainAlphabet(local)
        return writtenOut(local) { scalar in
            isFormat(scalar) || AlphabetSet.letter(scalar).map { !$0.shares(main) } ?? false
        }
    }

    public static func isAlphanumeric(_ scalar: Unicode.Scalar) -> Bool {
        UnicodeTables.alphanumeric.contains(scalar)
    }

    public static func isWhitespace(_ scalar: Unicode.Scalar) -> Bool {
        UnicodeTables.whitespace.contains(scalar)
    }

    static func trimmed(_ text: String) -> String {
        let scalars = text.unicodeScalars
        let start = scalars.firstIndex { !isWhitespace($0) } ?? scalars.endIndex
        let end = scalars.lastIndex { !isWhitespace($0) }.map(scalars.index(after:)) ?? start
        return String(scalars[start..<max(start, end)])
    }

    static func split(_ text: String, on separator: Unicode.Scalar, limit: Int = .max, keepingEmpty: Bool = false) -> [String] {
        text.unicodeScalars
            .split(separator: separator, maxSplits: limit, omittingEmptySubsequences: !keepingEmpty)
            .map { String(String.UnicodeScalarView($0)) }
    }

    static func holds(_ text: String, _ part: String) -> Bool {
        let text = Array(text.unicodeScalars)
        let part = Array(part.unicodeScalars)
        guard part.count <= text.count else { return false }
        return (0...(text.count - part.count)).contains { text[$0..<($0 + part.count)].elementsEqual(part) }
    }

    static func precedes(_ text: String, _ other: String) -> Bool {
        text.utf8.lexicographicallyPrecedes(other.utf8)
    }
}

public struct AlphabetSet: Equatable, Sendable {
    public static let all = AlphabetSet(isAll: true, scripts: [])

    private let isAll: Bool
    private let scripts: [String]

    private init(isAll: Bool, scripts: [String]) {
        self.isAll = isAll
        self.scripts = scripts
    }

    init(scripts: [String]) {
        self.init(isAll: false, scripts: scripts)
    }

    public init(_ text: String) {
        self = text.unicodeScalars.reduce(.all) { $0.intersection(.of($1)) }
    }

    public static func of(_ scalar: Unicode.Scalar) -> AlphabetSet {
        UnicodeTables.scripts.value(for: scalar) ?? .all
    }

    public var names: [String] {
        isAll ? ["All"] : scripts
    }

    public var isEmpty: Bool {
        !isAll && scripts.isEmpty
    }

    public func intersection(_ other: AlphabetSet) -> AlphabetSet {
        if isAll { return other }
        if other.isAll { return self }
        return AlphabetSet(scripts: scripts.filter(other.scripts.contains))
    }

    public func shares(_ other: AlphabetSet) -> Bool {
        !intersection(other).isEmpty
    }

    public static func isSingleScript(_ text: String) -> Bool {
        !AlphabetSet(text).isEmpty
    }

    public static func mainAlphabet(_ text: String) -> AlphabetSet {
        let letters: [AlphabetSet] = text.unicodeScalars.compactMap(letter)
        let sharing: [Int] = letters.map { scripts in letters.filter(scripts.shares).count }
        let ranked = letters.indices.sorted { left, right in
            sharing[left] != sharing[right] ? sharing[left] > sharing[right] : left < right
        }
        var main = AlphabetSet.all
        for index in ranked {
            let narrowed = main.intersection(letters[index])
            if !narrowed.isEmpty {
                main = narrowed
            }
        }
        return main
    }

    static func letter(_ scalar: Unicode.Scalar) -> AlphabetSet? {
        let scripts = of(scalar)
        return scripts.isAll ? nil : scripts
    }
}
