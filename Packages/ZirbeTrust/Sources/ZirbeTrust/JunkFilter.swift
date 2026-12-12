// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

public enum JunkClass: String, Codable, Sendable {
    case junk
    case good
}

public struct JunkFilter: Codable, Sendable {
    private struct Exact: Hashable, Sendable {
        let text: String

        static func == (left: Exact, right: Exact) -> Bool {
            TrustText.same(left.text, right.text)
        }

        func hash(into hasher: inout Hasher) {
            for byte in text.utf8 {
                hasher.combine(byte)
            }
        }
    }

    private struct Counts: Sendable {
        var junk = 0
        var good = 0
    }

    private struct CountsEntry: Codable {
        let token: String
        let junk: Int
        let good: Int
    }

    private struct TrainedEntry: Codable {
        let key: String
        let `class`: JunkClass
    }

    private var junk = 0
    private var good = 0
    private var counts: [Exact: Counts] = [:]
    private var classes: [Exact: JunkClass] = [:]

    public init() {}

    public var isReady: Bool {
        junk >= GeneratedTables.junkMinTrained && good >= GeneratedTables.junkMinTrained
    }

    public func trained(key: String) -> JunkClass? {
        classes[Exact(text: key)]
    }

    @discardableResult
    public mutating func train(key: String, tokens: [String], class junkClass: JunkClass) -> Bool {
        guard !tokens.isEmpty else { return false }
        let key = Exact(text: key)
        if let current = classes[key] {
            if current == junkClass {
                return false
            }
            adjust(tokens, current, add: false)
        }
        adjust(tokens, junkClass, add: true)
        classes[key] = junkClass
        return true
    }

    public func judgesJunk(key: String, tokens: [String]) -> Bool {
        isReady && trained(key: key) != .good && score(tokens) >= GeneratedTables.junkThreshold
    }

    public func score(_ tokens: [String]) -> Double {
        var strengths: [(token: String, strength: Double)] = []
        for token in tokens {
            guard let found = counts[Exact(text: token)] else { continue }
            let seen = found.junk + found.good
            let inJunk = Double(found.junk) / Double(max(junk, 1))
            let inGood = Double(found.good) / Double(max(good, 1))
            if seen == 0 || inJunk + inGood == 0.0 {
                continue
            }
            let probability = inJunk / (inJunk + inGood)
            let seenCount = Double(seen)
            let adjusted = (GeneratedTables.junkStrength * GeneratedTables.junkUnknown + seenCount * probability)
                / (GeneratedTables.junkStrength + seenCount)
            if abs(adjusted - 0.5) >= GeneratedTables.junkMinStrength {
                strengths.append((token, adjusted))
            }
        }
        strengths.sort { left, right in
            let (a, b) = (abs(left.strength - 0.5), abs(right.strength - 0.5))
            return a != b ? a > b : TrustText.precedes(left.token, right.token)
        }
        strengths = Array(strengths.prefix(GeneratedTables.junkMostTokens))
        if strengths.isEmpty {
            return 0.5
        }
        let degrees = 2 * strengths.count
        var logGood = 0.0
        for entry in strengths {
            logGood += JunkMath.ln(1.0 - entry.strength)
        }
        var logJunk = 0.0
        for entry in strengths {
            logJunk += JunkMath.ln(entry.strength)
        }
        let junkEvidence = 1.0 - Self.chiSquareTail(-2.0 * logGood, degrees)
        let goodEvidence = 1.0 - Self.chiSquareTail(-2.0 * logJunk, degrees)
        return (junkEvidence - goodEvidence + 1.0) / 2.0
    }

    public static func messageKey(messageID: String?, from: String?, unixSeconds: Int, subject: String) -> String {
        if let messageID {
            return "id:" + messageID
        }
        let identity = TrustText.lowercased(from ?? "") + "\n" + String(unixSeconds) + "\n" + subject
        let digits = Array("0123456789abcdef".unicodeScalars)
        var key = String.UnicodeScalarView("sha256:".unicodeScalars)
        for byte in Digest.sha256(Array(identity.utf8)) {
            key.append(digits[Int(byte >> 4)])
            key.append(digits[Int(byte & 0x0F)])
        }
        return String(key)
    }

    private static func chiSquareTail(_ chiSquare: Double, _ degrees: Int) -> Double {
        let half = chiSquare / 2.0
        var term = JunkMath.exp(-half)
        var sum = term
        for index in 1..<max(degrees / 2, 1) {
            term *= half / Double(index)
            sum += term
        }
        return min(sum, 1.0)
    }

    private mutating func adjust(_ tokens: [String], _ class: JunkClass, add: Bool) {
        switch `class` {
        case .junk: junk = add ? junk + 1 : max(junk - 1, 0)
        case .good: good = add ? good + 1 : max(good - 1, 0)
        }
        for token in tokens {
            let key = Exact(text: token)
            var found = counts[key] ?? Counts()
            switch `class` {
            case .junk: found.junk = add ? found.junk + 1 : max(found.junk - 1, 0)
            case .good: found.good = add ? found.good + 1 : max(found.good - 1, 0)
            }
            counts[key] = found.junk == 0 && found.good == 0 ? nil : found
        }
    }

    private enum CodingKeys: String, CodingKey {
        case junk, good, counts, trained
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        junk = try container.decode(Int.self, forKey: .junk)
        good = try container.decode(Int.self, forKey: .good)
        guard junk >= 0, good >= 0 else {
            throw DecodingError.dataCorruptedError(forKey: .junk, in: container, debugDescription: "a class total is negative")
        }
        for entry in try container.decode([CountsEntry].self, forKey: .counts) {
            guard entry.junk >= 0, entry.good >= 0 else {
                throw DecodingError.dataCorruptedError(forKey: .counts, in: container, debugDescription: "a token count is negative")
            }
            counts[Exact(text: entry.token)] = Counts(junk: entry.junk, good: entry.good)
        }
        for entry in try container.decode([TrainedEntry].self, forKey: .trained) {
            classes[Exact(text: entry.key)] = entry.class
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(junk, forKey: .junk)
        try container.encode(good, forKey: .good)
        let ordered = counts.sorted { TrustText.precedes($0.key.text, $1.key.text) }
        try container.encode(ordered.map { CountsEntry(token: $0.key.text, junk: $0.value.junk, good: $0.value.good) }, forKey: .counts)
        let trained = classes.sorted { TrustText.precedes($0.key.text, $1.key.text) }
        try container.encode(trained.map { TrainedEntry(key: $0.key.text, class: $0.value) }, forKey: .trained)
    }
}

enum JunkMath {
    private static let ln2High = 6.93147180369123816490e-01
    private static let ln2Low = 1.90821492927058770002e-10
    private static let sqrt2 = 1.4142135623730951

    static func ln(_ value: Double) -> Double {
        if value.isNaN || value < 0 {
            return .nan
        }
        if value == 0 {
            return -.infinity
        }
        if value.isInfinite {
            return .infinity
        }
        var mantissa = value.significand
        var exponent = Int(value.exponent)
        if mantissa > sqrt2 {
            mantissa /= 2
            exponent += 1
        }
        let ratio = (mantissa - 1) / (mantissa + 1)
        let square = ratio * ratio
        var power = ratio
        var sum = 0.0
        var divisor = 1.0
        while abs(power) > 1e-19 {
            sum += power / divisor
            power *= square
            divisor += 2
        }
        let scale = Double(exponent)
        return scale * ln2High + (2 * sum + scale * ln2Low)
    }

    static func exp(_ value: Double) -> Double {
        if value < -745.2 {
            return 0
        }
        let count = (value / (ln2High + ln2Low)).rounded()
        let remainder = (value - count * ln2High) - count * ln2Low
        var term = 1.0
        var sum = 1.0
        for index in 1...24 {
            term *= remainder / Double(index)
            sum += term
        }
        return Double(sign: .plus, exponent: Int(count), significand: sum)
    }
}
