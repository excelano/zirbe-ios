// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

enum IDNA {
    static func toASCII(_ domain: String, inURL: Bool = false) -> String? {
        let processed = process(domain, denied: inURL ? deniedInURL : { _ in false })
        guard !processed.hadErrors else { return nil }
        return zip(processed.labels, processed.origins).map { label, origin in
            switch origin {
            case .ascii(let written): return lowercasedASCII(written)
            case .punycode(let written) where !label.allSatisfy(\.isASCII): return lowercasedASCII(written)
            case _ where label.allSatisfy(\.isASCII): return TrustText.string(label)
            default: return "xn--" + Punycode.encode(label)
            }
        }.joined(separator: ".")
    }

    static func toUnicode(_ domain: String) -> (text: String, valid: Bool) {
        let processed = process(domain, denied: { _ in false })
        let text = zip(processed.labels, processed.origins).map { label, origin in
            if case .ascii(let written) = origin {
                return lowercasedASCII(written)
            }
            return TrustText.string(label)
        }.joined(separator: ".")
        return (text, !processed.hadErrors)
    }

    private enum Origin {
        case ascii([Unicode.Scalar])
        case punycode([Unicode.Scalar])
        case other
    }

    private struct Processed {
        var labels: [[Unicode.Scalar]] = []
        var origins: [Origin] = []
        var hadErrors = false

        mutating func mark(_ label: inout [Unicode.Scalar], at index: Int) {
            label[index] = replacement
            hadErrors = true
        }
    }

    private static let replacement = Unicode.Scalar(0xFFFD)!
    private static let longestPunycode = 2000
    private static let longestLabel = 1000

    private static let deniedInURLText = Set("%#/:<>?@[\\]^|".unicodeScalars)

    private static func deniedInURL(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value <= 0x20 || scalar.value == 0x7F || deniedInURLText.contains(scalar)
    }

    private static func process(_ domain: String, denied: (Unicode.Scalar) -> Bool) -> Processed {
        var processed = Processed()
        for written in Array(domain.unicodeScalars).split(separator: ".", omittingEmptySubsequences: false).map(Array.init) {
            if written.isEmpty {
                processed.labels.append([])
                processed.origins.append(.ascii([]))
            } else if written.allSatisfy(\.isASCII) {
                processASCII(written, denied: denied, into: &processed)
            } else {
                processUnicode(written, denied: denied, into: &processed)
            }
        }
        checkBidi(&processed)
        return processed
    }

    private static func hasPunycodePrefix(_ label: [Unicode.Scalar]) -> Bool {
        label.count >= 4 && Punycode.lowercasedASCII(label[0]) == "x" && Punycode.lowercasedASCII(label[1]) == "n"
            && label[2] == "-" && label[3] == "-"
    }

    private static func allowed(
        _ scalars: some Sequence<Unicode.Scalar>, denied: (Unicode.Scalar) -> Bool, into processed: inout Processed
    ) -> [Unicode.Scalar] {
        scalars.map { scalar in
            guard denied(scalar) else { return Punycode.lowercasedASCII(scalar) }
            processed.hadErrors = true
            return replacement
        }
    }

    private static func processASCII(
        _ written: [Unicode.Scalar], denied: (Unicode.Scalar) -> Bool, into processed: inout Processed
    ) {
        guard hasPunycodePrefix(written) else {
            processed.labels.append(allowed(written, denied: denied, into: &processed))
            processed.origins.append(processed.hadErrors ? .other : .ascii(written))
            return
        }
        guard written.last != "-", written.count - 4 <= longestPunycode else {
            var label = allowed(written, denied: denied, into: &processed)
            checkPunycodeInBuffer(&label, firstMark: false, contextJ: false, denied: denied, into: &processed)
            processed.labels.append(label)
            processed.origins.append(.other)
            return
        }
        var label: [Unicode.Scalar]
        if let decoded = Punycode.decode(Array(written[4...]), fromASCII: true) {
            label = afterDecoding(decoded, denied: denied, into: &processed)
            checkLabel(&label, firstMark: true, contextJ: true, into: &processed)
        } else {
            processed.hadErrors = true
            label = [replacement] + allowed(written.dropFirst(), denied: denied, into: &processed)
        }
        processed.labels.append(label)
        processed.origins.append(.punycode(written))
    }

    private static func processUnicode(
        _ written: [Unicode.Scalar], denied: (Unicode.Scalar) -> Bool, into processed: inout Processed
    ) {
        let firstNonASCII = written.firstIndex { !$0.isASCII }!
        let split = max(firstNonASCII - 1, 0)
        var label = allowed(written[..<split], denied: denied, into: &processed)
        var firstMark = split == 0
        var contextJ = true
        for scalar in mapped(Array(written[split...]), ignoredAsReplacement: false) + ["."] {
            guard scalar == "." else {
                if scalar == replacement || (0x41...0x5A).contains(scalar.value) || denied(scalar) {
                    processed.hadErrors = true
                    label.append(replacement)
                } else {
                    label.append(scalar)
                }
                continue
            }
            checkPunycodeInBuffer(&label, firstMark: firstMark, contextJ: contextJ, denied: denied, into: &processed)
            processed.labels.append(label)
            processed.origins.append(.other)
            label = []
            firstMark = true
            contextJ = true
        }
    }

    private static func checkPunycodeInBuffer(
        _ label: inout [Unicode.Scalar],
        firstMark: Bool,
        contextJ: Bool,
        denied: (Unicode.Scalar) -> Bool,
        into processed: inout Processed
    ) {
        var firstMark = firstMark
        var contextJ = contextJ
        if label.starts(with: ["x", "n", "-", "-"]) {
            var failed = false
            for index in 4..<label.count where !label[index].isASCII {
                processed.mark(&label, at: index)
                failed = true
            }
            if label.last == "-" {
                processed.mark(&label, at: label.count - 1)
                failed = true
            }
            if label.count - 4 > longestPunycode {
                processed.mark(&label, at: 4 + longestPunycode)
                failed = true
            }
            if failed {
                firstMark = false
                contextJ = false
            } else if let decoded = Punycode.decode(Array(label[4...]), fromASCII: false) {
                firstMark = true
                contextJ = true
                label = afterDecoding(decoded, denied: denied, into: &processed)
            } else {
                processed.mark(&label, at: 0)
                firstMark = false
                contextJ = false
            }
        }
        checkLabel(&label, firstMark: firstMark, contextJ: contextJ, into: &processed)
    }

    private static func afterDecoding(
        _ decoded: [Unicode.Scalar], denied: (Unicode.Scalar) -> Bool, into processed: inout Processed
    ) -> [Unicode.Scalar] {
        var label = mapped(decoded, ignoredAsReplacement: true).map { scalar in
            scalar == "." || (0x41...0x5A).contains(scalar.value) || denied(scalar) ? replacement : scalar
        }
        if label.contains(replacement) {
            processed.hadErrors = true
        }
        if let index = label.indices.first(where: { $0 < decoded.count && label[$0] != decoded[$0] }) {
            processed.mark(&label, at: index)
        }
        return label
    }

    private static func checkLabel(
        _ label: inout [Unicode.Scalar], firstMark: Bool, contextJ: Bool, into processed: inout Processed
    ) {
        if firstMark, let first = label.first, IDNATables.marks.contains(first) {
            processed.mark(&label, at: 0)
        }
        if contextJ {
            for index in label.indices where (0x200C...0x200D).contains(label[index].value) {
                guard index > 0 else {
                    processed.mark(&label, at: index)
                    continue
                }
                if UnicodeTables.combiningClasses.value(for: label[index - 1]) == 9 {
                    continue
                }
                if label[index] == "\u{200D}" {
                    processed.mark(&label, at: index)
                    continue
                }
                if !joins(label[..<index].reversed(), [.left, .dual]) || !joins(label[(index + 1)...], [.right, .dual]) {
                    processed.mark(&label, at: index)
                }
            }
        }
        if !label.allSatisfy(\.isASCII), label.count > longestLabel {
            processed.mark(&label, at: longestLabel)
        }
    }

    private static func joins(_ scalars: some Sequence<Unicode.Scalar>, _ wanted: Set<Joining>) -> Bool {
        for scalar in scalars {
            let joining = IDNATables.joining.value(for: scalar)
            if let joining, wanted.contains(joining) {
                return true
            }
            if joining != .transparent {
                return false
            }
        }
        return false
    }

    private static func checkBidi(_ processed: inout Processed) {
        guard processed.labels.contains(where: { $0.contains(where: isRightToLeftScalar) }) else { return }
        for index in processed.labels.indices {
            var label = processed.labels[index]
            checkBidi(&label, into: &processed)
            processed.labels[index] = label
        }
    }

    private static func isRightToLeftScalar(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case ..<0x0590, 0x0900...0xFB1C, 0x1F000...0x3FFFF, 0xFF00...0x107FF, 0x11000...0x1E7FF: false
        default: [.rightToLeft, .arabicLetter, .arabicNumber].contains(bidi(scalar))
        }
    }

    private static func checkBidi(_ label: inout [Unicode.Scalar], into processed: inout Processed) {
        guard let first = label.first else { return }
        let firstClass = bidi(first)
        guard [.leftToRight, .rightToLeft, .arabicLetter].contains(firstClass) else {
            processed.mark(&label, at: 0)
            return
        }
        let leftToRight = firstClass == .leftToRight
        var end = label.count
        while end > 1, bidi(label[end - 1]) == .nonspacingMark {
            end -= 1
        }
        guard end > 1 else { return }
        let last = end - 1
        let lastClass = bidi(label[last])
        let lastAllowed: Set<BidiClass> = leftToRight
            ? [.leftToRight, .europeanNumber]
            : [.rightToLeft, .arabicLetter, .europeanNumber, .arabicNumber]
        if !lastAllowed.contains(lastClass) {
            processed.mark(&label, at: last)
        }
        let middleAllowed: Set<BidiClass> = leftToRight
            ? [.leftToRight, .europeanNumber, .europeanSeparator, .commonSeparator, .europeanTerminator,
               .otherNeutral, .boundaryNeutral, .nonspacingMark]
            : [.rightToLeft, .arabicLetter, .arabicNumber, .europeanNumber, .europeanSeparator,
               .commonSeparator, .europeanTerminator, .otherNeutral, .boundaryNeutral, .nonspacingMark]
        var numerals: BidiClass?
        for index in 1..<last {
            let middleClass = bidi(label[index])
            guard middleAllowed.contains(middleClass) else {
                processed.mark(&label, at: index)
                continue
            }
            guard !leftToRight, middleClass == .europeanNumber || middleClass == .arabicNumber else { continue }
            if numerals == nil {
                numerals = middleClass
            } else if numerals != middleClass {
                processed.mark(&label, at: index)
            }
        }
        if !leftToRight, let numerals,
           lastClass == .europeanNumber || lastClass == .arabicNumber, lastClass != numerals
        {
            processed.mark(&label, at: last)
        }
    }

    private static func bidi(_ scalar: Unicode.Scalar) -> BidiClass {
        IDNATables.bidi.value(for: scalar) ?? .leftToRight
    }

    private static func mapped(_ scalars: [Unicode.Scalar], ignoredAsReplacement: Bool) -> [Unicode.Scalar] {
        var result: [Unicode.Scalar] = []
        for scalar in scalars {
            if IDNATables.valid.contains(scalar) {
                result.append(scalar)
            } else if IDNATables.ignored.contains(scalar) {
                if ignoredAsReplacement {
                    result.append(replacement)
                }
            } else if let mapped = IDNATables.mapped[scalar] {
                result += mapped
            } else {
                result.append(replacement)
            }
        }
        return TrustText.nfc(result)
    }

    private static func lowercasedASCII(_ scalars: [Unicode.Scalar]) -> String {
        TrustText.string(scalars.map(Punycode.lowercasedASCII))
    }
}

enum BidiClass: String, Sendable {
    case leftToRight = "L"
    case rightToLeft = "R"
    case arabicLetter = "AL"
    case europeanNumber = "EN"
    case europeanSeparator = "ES"
    case europeanTerminator = "ET"
    case arabicNumber = "AN"
    case commonSeparator = "CS"
    case nonspacingMark = "NSM"
    case boundaryNeutral = "BN"
    case otherNeutral = "ON"
    case other
}

enum Joining: String, Sendable {
    case dual = "D"
    case left = "L"
    case right = "R"
    case transparent = "T"
    case causing = "C"
}

enum IDNATables {
    static let valid = RangeTable<Bool>(GeneratedIDNA.valid)
    static let ignored = RangeTable<Bool>(GeneratedIDNA.ignored)
    static let mapped = ScalarMap(GeneratedIDNA.mapped)
    static let bidi = RangeTable(GeneratedIDNA.bidiClasses) { BidiClass(rawValue: String($0[0])) ?? .other }
    static let joining = RangeTable(GeneratedIDNA.joiningTypes) { Joining(rawValue: String($0[0]))! }
    static let marks = RangeTable<Bool>(GeneratedIDNA.marks)
}
