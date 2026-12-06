// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

extension TrustText {
    static func nfd(_ text: String) -> String {
        string(decomposed(text.unicodeScalars, compatible: false))
    }

    static func nfkc(_ text: String) -> String {
        string(composed(decomposed(text.unicodeScalars, compatible: true)))
    }

    public static func lowercased(_ text: String) -> String {
        if text.utf8.allSatisfy({ $0 < 0x80 }) {
            return asciiLowercased(text)
        }
        let scalars = Array(text.unicodeScalars)
        var lowered = String.UnicodeScalarView()
        for (at, scalar) in scalars.enumerated() {
            if scalar == "\u{03A3}" {
                lowered.append(endsWord(scalars, at: at) ? "\u{03C2}" : "\u{03C3}")
            } else if let lower = UnicodeTables.lowercase[scalar] {
                lowered.append(contentsOf: lower)
            } else {
                lowered.append(scalar)
            }
        }
        return String(lowered)
    }

    static func nfc(_ scalars: [Unicode.Scalar]) -> [Unicode.Scalar] {
        composed(decomposed(scalars, compatible: false))
    }

    static func decomposed(_ scalars: some Sequence<Unicode.Scalar>, compatible: Bool) -> [Unicode.Scalar] {
        var parts: [Unicode.Scalar] = []
        for scalar in scalars {
            if let syllable = Hangul.decomposed(scalar) {
                parts += syllable
            } else if compatible, let mapped = UnicodeTables.compatibility[scalar] {
                parts += mapped
            } else if let mapped = UnicodeTables.decompositions[scalar] {
                parts += mapped
            } else {
                parts.append(scalar)
            }
        }
        return canonicallyOrdered(parts)
    }

    static func string(_ scalars: [Unicode.Scalar]) -> String {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars)
        return String(view)
    }

    private static func combiningClass(_ scalar: Unicode.Scalar) -> UInt8 {
        UnicodeTables.combiningClasses.value(for: scalar) ?? 0
    }

    private static func canonicallyOrdered(_ scalars: [Unicode.Scalar]) -> [Unicode.Scalar] {
        var ordered = scalars
        var start = 0
        while start < ordered.count {
            guard combiningClass(ordered[start]) != 0 else {
                start += 1
                continue
            }
            var end = start
            while end < ordered.count, combiningClass(ordered[end]) != 0 {
                end += 1
            }
            let marks = ordered[start..<end].enumerated().sorted {
                let (left, right) = (combiningClass($0.element), combiningClass($1.element))
                return left != right ? left < right : $0.offset < $1.offset
            }
            ordered.replaceSubrange(start..<end, with: marks.map(\.element))
            start = end
        }
        return ordered
    }

    private static func composed(_ scalars: [Unicode.Scalar]) -> [Unicode.Scalar] {
        var result: [Unicode.Scalar] = []
        var starter: Int?
        var lastClass: UInt8?
        for scalar in scalars {
            let currentClass = combiningClass(scalar)
            if let starter, lastClass.map({ $0 < currentClass }) ?? true,
               let composite = composition(result[starter], scalar)
            {
                result[starter] = composite
                continue
            }
            if currentClass == 0 {
                starter = result.count
                lastClass = nil
            } else {
                lastClass = currentClass
            }
            result.append(scalar)
        }
        return result
    }

    private static func composition(_ first: Unicode.Scalar, _ second: Unicode.Scalar) -> Unicode.Scalar? {
        Hangul.composed(first, second) ?? UnicodeTables.compositions[UnicodeTables.pairKey(first, second)]
    }

    private static func endsWord(_ scalars: [Unicode.Scalar], at: Int) -> Bool {
        casedPast(scalars[..<at].reversed()) && !casedPast(scalars[(at + 1)...])
    }

    private static func casedPast(_ scalars: some Sequence<Unicode.Scalar>) -> Bool {
        scalars.first { !UnicodeTables.caseIgnorable.contains($0) }.map(UnicodeTables.cased.contains) ?? false
    }
}

private enum Hangul {
    static let syllableBase: UInt32 = 0xAC00
    static let leadingBase: UInt32 = 0x1100
    static let vowelBase: UInt32 = 0x1161
    static let trailingBase: UInt32 = 0x11A7
    static let leadingCount: UInt32 = 19
    static let vowelCount: UInt32 = 21
    static let trailingCount: UInt32 = 28
    static let syllableCount = leadingCount * vowelCount * trailingCount

    static func decomposed(_ scalar: Unicode.Scalar) -> [Unicode.Scalar]? {
        guard (syllableBase..<syllableBase + syllableCount).contains(scalar.value) else { return nil }
        let index = scalar.value - syllableBase
        let leading = leadingBase + index / (vowelCount * trailingCount)
        let vowel = vowelBase + index % (vowelCount * trailingCount) / trailingCount
        let trailing = trailingBase + index % trailingCount
        let parts = trailing == trailingBase ? [leading, vowel] : [leading, vowel, trailing]
        return parts.compactMap(Unicode.Scalar.init)
    }

    static func composed(_ first: Unicode.Scalar, _ second: Unicode.Scalar) -> Unicode.Scalar? {
        let (first, second) = (first.value, second.value)
        if (leadingBase..<leadingBase + leadingCount).contains(first),
           (vowelBase..<vowelBase + vowelCount).contains(second)
        {
            let leading = first - leadingBase
            let vowel = second - vowelBase
            return Unicode.Scalar(syllableBase + (leading * vowelCount + vowel) * trailingCount)
        }
        if (syllableBase..<syllableBase + syllableCount).contains(first),
           (first - syllableBase) % trailingCount == 0,
           (trailingBase + 1..<trailingBase + trailingCount).contains(second)
        {
            return Unicode.Scalar(first + second - trailingBase)
        }
        return nil
    }
}
