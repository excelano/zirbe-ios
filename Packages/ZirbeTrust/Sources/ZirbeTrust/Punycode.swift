// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

enum Punycode {
    private static let base: UInt32 = 36
    private static let tMin: UInt32 = 1
    private static let tMax: UInt32 = 26
    private static let skew: UInt32 = 38
    private static let damp: UInt32 = 700
    private static let initialBias: UInt32 = 72
    private static let initialN: UInt32 = 0x80

    static func decode(_ input: [Unicode.Scalar], fromASCII: Bool) -> [Unicode.Scalar]? {
        var basic: [Unicode.Scalar] = []
        var digits = input[...]
        if let delimiter = input.lastIndex(of: "-") {
            basic = Array(input[..<delimiter])
            if delimiter > 0 {
                digits = input[(delimiter + 1)...]
            }
        }
        if fromASCII {
            basic = basic.map(lowercasedASCII)
        }
        var output = basic
        var codePoint = initialN
        var bias = initialBias
        var i: UInt32 = 0
        var iterator = digits.makeIterator()
        while let first = iterator.next() {
            let previous = i
            var weight: UInt32 = 1
            var k = base
            var scalar = first
            while true {
                guard let digit = digit(scalar, fromASCII: fromASCII) else { return nil }
                let (product, productOverflow) = digit.multipliedReportingOverflow(by: weight)
                guard !productOverflow else { return nil }
                let (sum, sumOverflow) = i.addingReportingOverflow(product)
                guard !sumOverflow else { return nil }
                i = sum
                let t = k <= bias ? tMin : (k >= bias + tMax ? tMax : k - bias)
                if digit < t { break }
                let (nextWeight, weightOverflow) = weight.multipliedReportingOverflow(by: base - t)
                guard !weightOverflow else { return nil }
                weight = nextWeight
                k += base
                guard let next = iterator.next() else { return nil }
                scalar = next
            }
            let length = UInt32(output.count)
            bias = adapt(i - previous, length + 1, previous == 0)
            let (next, overflow) = codePoint.addingReportingOverflow(i / (length + 1))
            guard !overflow, let decoded = Unicode.Scalar(next) else { return nil }
            codePoint = next
            i %= length + 1
            output.insert(decoded, at: Int(i))
            i += 1
        }
        return output
    }

    static func encode(_ input: [Unicode.Scalar]) -> String {
        var output = String.UnicodeScalarView()
        let basic = input.filter(\.isASCII)
        output.append(contentsOf: basic)
        if !basic.isEmpty {
            output.append("-")
        }
        var codePoint = initialN
        var delta: UInt32 = 0
        var bias = initialBias
        var processed = UInt32(basic.count)
        while processed < UInt32(input.count) {
            let next = input.map(\.value).filter { $0 >= codePoint }.min()!
            delta &+= (next - codePoint) &* (processed + 1)
            codePoint = next
            for scalar in input.map(\.value) {
                if scalar < codePoint {
                    delta &+= 1
                }
                if scalar == codePoint {
                    var q = delta
                    var k = base
                    while true {
                        let t = k <= bias ? tMin : (k >= bias + tMax ? tMax : k - bias)
                        if q < t { break }
                        let value = t + (q - t) % (base - t)
                        output.append(character(value))
                        q = (q - t) / (base - t)
                        k += base
                    }
                    output.append(character(q))
                    bias = adapt(delta, processed + 1, processed == UInt32(basic.count))
                    delta = 0
                    processed += 1
                }
            }
            delta &+= 1
            codePoint += 1
        }
        return String(output)
    }

    private static func adapt(_ delta: UInt32, _ points: UInt32, _ first: Bool) -> UInt32 {
        var delta = first ? delta / damp : delta / 2
        delta += delta / points
        var k: UInt32 = 0
        while delta > ((base - tMin) * tMax) / 2 {
            delta /= base - tMin
            k += base
        }
        return k + ((base - tMin + 1) * delta) / (delta + skew)
    }

    private static func digit(_ scalar: Unicode.Scalar, fromASCII: Bool) -> UInt32? {
        switch scalar.value {
        case 0x30...0x39: scalar.value - 0x30 + 26
        case 0x61...0x7A: scalar.value - 0x61
        case 0x41...0x5A where fromASCII: scalar.value - 0x41
        default: nil
        }
    }

    private static func character(_ value: UInt32) -> Unicode.Scalar {
        Unicode.Scalar(value < 26 ? value + 0x61 : value - 26 + 0x30)!
    }

    static func lowercasedASCII(_ scalar: Unicode.Scalar) -> Unicode.Scalar {
        (0x41...0x5A).contains(scalar.value) ? Unicode.Scalar(scalar.value + 0x20)! : scalar
    }
}
