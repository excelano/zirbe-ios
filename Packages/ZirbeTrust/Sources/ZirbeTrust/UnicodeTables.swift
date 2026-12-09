// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

struct RangeTable<Value: Sendable>: Sendable {
    private let firsts: [UInt32]
    private let lasts: [UInt32]
    private let values: [Value]

    init(_ text: String, value: ([Substring]) -> Value) {
        var firsts: [UInt32] = []
        var lasts: [UInt32] = []
        var values: [Value] = []
        for line in text.split(separator: "\n") {
            let fields = line.split(separator: " ")
            firsts.append(hexCode(fields[0]))
            lasts.append(hexCode(fields[1]))
            values.append(value(Array(fields.dropFirst(2))))
        }
        self.firsts = firsts
        self.lasts = lasts
        self.values = values
    }

    func value(for scalar: Unicode.Scalar) -> Value? {
        let code = scalar.value
        var low = 0
        var high = firsts.count
        while low < high {
            let middle = (low + high) / 2
            if firsts[middle] <= code {
                low = middle + 1
            } else {
                high = middle
            }
        }
        guard low > 0, code <= lasts[low - 1] else { return nil }
        return values[low - 1]
    }

    func contains(_ scalar: Unicode.Scalar) -> Bool {
        value(for: scalar) != nil
    }
}

extension RangeTable where Value == Bool {
    init(_ text: String) {
        self.init(text) { _ in true }
    }
}

struct ScalarMap: Sendable {
    private let mapped: [UInt32: [Unicode.Scalar]]

    init(_ text: String) {
        var mapped: [UInt32: [Unicode.Scalar]] = [:]
        for line in text.split(separator: "\n") {
            let fields = line.split(separator: " ")
            mapped[hexCode(fields[0])] = fields.dropFirst().map(hexScalar)
        }
        self.mapped = mapped
    }

    subscript(scalar: Unicode.Scalar) -> [Unicode.Scalar]? {
        mapped[scalar.value]
    }
}

func hexCode(_ text: Substring) -> UInt32 {
    UInt32(text, radix: 16)!
}

func hexScalar(_ text: Substring) -> Unicode.Scalar {
    Unicode.Scalar(hexCode(text))!
}

enum UnicodeTables {
    static let format = RangeTable<Bool>(GeneratedTables.formatRanges)
    static let ignorable = RangeTable<Bool>(GeneratedUnicode.ignorable)
    static let skeletons = ScalarMap(GeneratedUnicode.skeletons)
    static let scripts = RangeTable(GeneratedUnicode.scripts) { AlphabetSet(scripts: $0.map(String.init)) }
    static let alphanumeric = RangeTable<Bool>(GeneratedUnicode.alphanumeric)
    static let whitespace = RangeTable<Bool>(GeneratedUnicode.whitespace)
    static let decompositions = ScalarMap(GeneratedUnicode.decompositions)
    static let compatibility = ScalarMap(GeneratedUnicode.compatibility)
    static let combiningClasses = RangeTable(GeneratedUnicode.combiningClasses) { UInt8($0[0])! }
    static let lowercase = ScalarMap(GeneratedUnicode.lowercase)
    static let extensionFold = ScalarMap(GeneratedUnicode.extensionFold)
    static let caseIgnorable = RangeTable<Bool>(GeneratedUnicode.caseIgnorable)
    static let cased = RangeTable<Bool>(GeneratedUnicode.cased)

    static let compositions: [UInt64: Unicode.Scalar] = {
        var pairs: [UInt64: Unicode.Scalar] = [:]
        for line in GeneratedUnicode.compositions.split(separator: "\n") {
            let fields = line.split(separator: " ")
            pairs[pairKey(hexScalar(fields[0]), hexScalar(fields[1]))] = hexScalar(fields[2])
        }
        return pairs
    }()

    static func pairKey(_ first: Unicode.Scalar, _ second: Unicode.Scalar) -> UInt64 {
        UInt64(first.value) << 32 | UInt64(second.value)
    }
}
