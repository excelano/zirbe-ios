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

    static func writtenOut(_ text: String, hidden: (Unicode.Scalar) -> Bool) -> String {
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

    static func skeleton(_ text: String) -> String {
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

    static func isAlphanumeric(_ scalar: Unicode.Scalar) -> Bool {
        UnicodeTables.alphanumeric.contains(scalar)
    }

    public static func isWhitespace(_ scalar: Unicode.Scalar) -> Bool {
        UnicodeTables.whitespace.contains(scalar)
    }

    public static func addressKey(_ address: String) -> String {
        lowercased(trimmed(address))
    }

    static func trimmed(_ text: String) -> String {
        String(trimmed(text.unicodeScalars))
    }

    static func trimmed<Scalars: BidirectionalCollection<Unicode.Scalar>>(_ scalars: Scalars) -> Scalars.SubSequence {
        let start = scalars.firstIndex { !isWhitespace($0) } ?? scalars.endIndex
        let end = scalars[start...].lastIndex { !isWhitespace($0) }.map(scalars.index(after:)) ?? start
        return scalars[start..<end]
    }

    static func asciiLowercased(_ scalar: Unicode.Scalar) -> Unicode.Scalar {
        (0x41...0x5A).contains(scalar.value) ? Unicode.Scalar(scalar.value + 0x20)! : scalar
    }

    static func asciiLowercased(_ text: String) -> String {
        String(decoding: text.utf8.map { (0x41...0x5A).contains($0) ? $0 + 0x20 : $0 }, as: UTF8.self)
    }

    static func same(_ text: String, _ other: String) -> Bool {
        text.utf8.elementsEqual(other.utf8)
    }

    static func split(_ text: String, on separator: Unicode.Scalar, limit: Int = .max, keepingEmpty: Bool = false) -> [String] {
        text.unicodeScalars
            .split(separator: separator, maxSplits: limit, omittingEmptySubsequences: !keepingEmpty)
            .map { String(String.UnicodeScalarView($0)) }
    }

    static func holds(_ text: String, _ part: String) -> Bool {
        holds(Array(text.unicodeScalars), Array(part.unicodeScalars))
    }

    static func holds<Element: Equatable>(_ text: [Element], _ part: [Element]) -> Bool {
        guard part.count <= text.count else { return false }
        return (0...(text.count - part.count)).contains { text[$0..<($0 + part.count)].elementsEqual(part) }
    }

    static func precedes(_ text: String, _ other: String) -> Bool {
        text.utf8.lexicographicallyPrecedes(other.utf8)
    }
}

struct AlphabetSet: Equatable, Sendable {
    static let all = AlphabetSet(isAll: true, scripts: [])

    private let isAll: Bool
    private let scripts: [String]

    private init(isAll: Bool, scripts: [String]) {
        self.isAll = isAll
        self.scripts = scripts
    }

    init(scripts: [String]) {
        self.init(isAll: false, scripts: scripts)
    }

    init(_ text: String) {
        self = text.unicodeScalars.reduce(.all) { $0.intersection(.of($1)) }
    }

    static func of(_ scalar: Unicode.Scalar) -> AlphabetSet {
        UnicodeTables.scripts.value(for: scalar) ?? .all
    }

    var names: [String] {
        isAll ? ["All"] : scripts
    }

    var isEmpty: Bool {
        !isAll && scripts.isEmpty
    }

    func intersection(_ other: AlphabetSet) -> AlphabetSet {
        if isAll { return other }
        if other.isAll { return self }
        return AlphabetSet(scripts: scripts.filter(other.scripts.contains))
    }

    func shares(_ other: AlphabetSet) -> Bool {
        !intersection(other).isEmpty
    }

    static func isSingleScript(_ text: String) -> Bool {
        !AlphabetSet(text).isEmpty
    }

    static func mainAlphabet(_ text: String) -> AlphabetSet {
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
