// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

struct ParsedURL {
    var host: String?

    private struct Invalid: Error {}

    private typealias Scalars = ArraySlice<Unicode.Scalar>

    private static let specialSchemes: Set<String> = ["http", "https", "ws", "wss", "ftp"]

    static func parse(_ text: String) -> ParsedURL? {
        var scalars = Array(text.unicodeScalars)[...]
        while let first = scalars.first, first.value <= 0x20 {
            scalars.removeFirst()
        }
        while let last = scalars.last, last.value <= 0x20 {
            scalars.removeLast()
        }
        let cleaned = Array(scalars.filter { $0 != "\t" && $0 != "\n" && $0 != "\r" })[...]
        guard let colon = schemeEnd(cleaned) else { return nil }
        let scheme = String(String.UnicodeScalarView(cleaned[..<colon].map(Punycode.lowercasedASCII)))
        let rest = cleaned[(colon + 1)...]
        do {
            switch scheme {
            case "file":
                return ParsedURL(host: try fileHost(rest))
            case _ where specialSchemes.contains(scheme):
                return ParsedURL(host: try authority(rest.drop { $0 == "/" || $0 == "\\" }, special: true))
            default:
                let host = rest.starts(with: ["/", "/"]) ? try authority(rest.dropFirst(2), special: false) : nil
                return ParsedURL(host: host)
            }
        } catch {
            return nil
        }
    }

    private static func schemeEnd(_ scalars: Scalars) -> Int? {
        guard let first = scalars.first, isASCIIAlpha(first) else { return nil }
        for index in scalars.indices {
            let scalar = scalars[index]
            if scalar == ":" {
                return index
            }
            if !(isASCIIAlpha(scalar) || ("0"..."9").contains(scalar) || scalar == "+" || scalar == "-" || scalar == ".") {
                return nil
            }
        }
        return nil
    }

    private static func authority(_ input: Scalars, special: Bool) throws(Invalid) -> String? {
        let ends = { (scalar: Unicode.Scalar) in
            scalar == "/" || scalar == "?" || scalar == "#" || (special && scalar == "\\")
        }
        let end = input.firstIndex(where: ends) ?? input.endIndex
        var start = input.startIndex
        var hasCredentials = false
        if let at = input[..<end].lastIndex(of: "@") {
            let credentials = input[..<at]
            if credentials.isEmpty, let next = input[(at + 1)...].first, ends(next) {
                throw Invalid()
            }
            hasCredentials = !credentials.isEmpty && !credentials.elementsEqual([":"])
            start = at + 1
        }
        var inBrackets = false
        var hostEnd = start
        while hostEnd < input.endIndex {
            let scalar = input[hostEnd]
            if (scalar == ":" && !inBrackets) || ends(scalar) {
                break
            }
            if scalar == "[" {
                inBrackets = true
            } else if scalar == "]" {
                inBrackets = false
            }
            hostEnd += 1
        }
        let written = input[start..<hostEnd]
        if special, written.isEmpty {
            throw Invalid()
        }
        let host = special ? try parseHost(written) : try opaqueHost(written)
        let rest = input[hostEnd...]
        if host.isEmpty, rest.first == ":" {
            throw Invalid()
        }
        if rest.first == ":" {
            try checkPort(rest.dropFirst(), special: special)
        }
        if host.isEmpty, hasCredentials {
            throw Invalid()
        }
        return host.isEmpty ? nil : host
    }

    private static func checkPort(_ input: Scalars, special: Bool) throws(Invalid) {
        var port = 0
        for scalar in input {
            if let digit = asciiDigit(scalar) {
                port = port * 10 + digit
                if port > Int(UInt16.max) {
                    throw Invalid()
                }
            } else if scalar == "/" || scalar == "?" || scalar == "#" || (special && scalar == "\\") {
                return
            } else {
                throw Invalid()
            }
        }
    }

    private static func fileHost(_ input: Scalars) throws(Invalid) -> String? {
        let slash = { (scalar: Unicode.Scalar) in scalar == "/" || scalar == "\\" }
        guard input.count >= 2, slash(input[input.startIndex]), slash(input[input.startIndex + 1]) else { return nil }
        let after = input.dropFirst(2)
        let written = after.prefix { !(slash($0) || $0 == "?" || $0 == "#") }
        if written.isEmpty || isWindowsDriveLetter(written) {
            return nil
        }
        let host = try parseHost(written)
        return host == "localhost" ? nil : host
    }

    private static func isWindowsDriveLetter(_ scalars: Scalars) -> Bool {
        scalars.count == 2 && isASCIIAlpha(scalars[scalars.startIndex])
            && (scalars[scalars.startIndex + 1] == ":" || scalars[scalars.startIndex + 1] == "|")
    }

    private static func parseHost(_ written: Scalars) throws(Invalid) -> String {
        if written.first == "[" {
            guard written.last == "]", written.count >= 2 else { throw Invalid() }
            return "[" + (try ipv6(Array(String(String.UnicodeScalarView(written.dropFirst().dropLast())).utf8))) + "]"
        }
        let decoded = percentDecoded(Array(String(String.UnicodeScalarView(written)).utf8))
        guard let domain = IDNA.toASCII(String(decoding: decoded, as: UTF8.self), inURL: true), !domain.isEmpty else {
            throw Invalid()
        }
        return endsInANumber(domain) ? try ipv4(domain) : domain
    }

    private static let forbiddenInOpaqueHost = Set("\0\t\n\r #/:<>?@[\\]^|".unicodeScalars)

    private static func opaqueHost(_ written: Scalars) throws(Invalid) -> String {
        if written.first == "[" {
            guard written.last == "]", written.count >= 2 else { throw Invalid() }
            return "[" + (try ipv6(Array(String(String.UnicodeScalarView(written.dropFirst().dropLast())).utf8))) + "]"
        }
        if written.contains(where: forbiddenInOpaqueHost.contains) {
            throw Invalid()
        }
        var host = ""
        for scalar in written {
            if scalar.value < 0x20 || scalar.value >= 0x7F {
                for byte in String(scalar).utf8 {
                    let code = String(byte, radix: 16, uppercase: true)
                    host += "%" + (code.count == 1 ? "0" + code : code)
                }
            } else {
                host.unicodeScalars.append(scalar)
            }
        }
        return host
    }

    private static func percentDecoded(_ bytes: [UInt8]) -> [UInt8] {
        var decoded: [UInt8] = []
        var index = 0
        while index < bytes.count {
            if bytes[index] == UInt8(ascii: "%"), index + 2 < bytes.count,
               let high = hexDigit(bytes[index + 1]), let low = hexDigit(bytes[index + 2]) {
                decoded.append(UInt8(high * 16 + low))
                index += 3
            } else {
                decoded.append(bytes[index])
                index += 1
            }
        }
        return decoded
    }

    private static func endsInANumber(_ domain: String) -> Bool {
        var parts = TrustText.split(domain, on: ".", keepingEmpty: true)
        if parts.last?.isEmpty == true {
            guard parts.count > 1 else { return false }
            parts.removeLast()
        }
        guard let last = parts.last else { return false }
        if !last.isEmpty, last.utf8.allSatisfy({ (0x30...0x39).contains($0) }) {
            return true
        }
        return ipv4Number(last) != nil
    }

    private static let overflow: UInt64 = 1 << 32

    private static func ipv4Number(_ text: String) -> UInt64? {
        var digits = Array(text.utf8)[...]
        guard !digits.isEmpty else { return nil }
        var radix: UInt64 = 10
        if digits.starts(with: Array("0x".utf8)) || digits.starts(with: Array("0X".utf8)) {
            digits = digits.dropFirst(2)
            radix = 16
        } else if digits.count >= 2, digits.first == UInt8(ascii: "0") {
            digits = digits.dropFirst()
            radix = 8
        }
        var value: UInt64 = 0
        for byte in digits {
            guard let digit = hexDigit(byte).map(UInt64.init), digit < radix else { return nil }
            value = min(value * radix + digit, overflow)
        }
        return value
    }

    private static func ipv4(_ domain: String) throws(Invalid) -> String {
        var parts = TrustText.split(domain, on: ".", keepingEmpty: true)
        if parts.last?.isEmpty == true {
            parts.removeLast()
        }
        guard parts.count <= 4 else { throw Invalid() }
        var numbers: [UInt64] = []
        for part in parts {
            guard let number = ipv4Number(part), number < overflow else { throw Invalid() }
            numbers.append(number)
        }
        guard var address = numbers.popLast(),
              address <= UInt64(UInt32.max >> (8 * UInt32(numbers.count))),
              numbers.allSatisfy({ $0 <= 255 }) else {
            throw Invalid()
        }
        for (counter, number) in numbers.enumerated() {
            address += number << (8 * (3 - UInt64(counter)))
        }
        return [24, 16, 8, 0].map { String((address >> $0) & 0xFF) }.joined(separator: ".")
    }

    private static func ipv6(_ input: [UInt8]) throws(Invalid) -> String {
        let length = input.count
        var pieces = [UInt16](repeating: 0, count: 8)
        var piece = 0
        var compress: Int?
        var index = 0
        var embedsIPv4 = false
        let colon = UInt8(ascii: ":")
        let dot = UInt8(ascii: ".")
        guard length >= 2 else { throw Invalid() }
        if input[0] == colon {
            guard input[1] == colon else { throw Invalid() }
            index = 2
            piece = 1
            compress = 1
        }
        while index < length {
            guard piece < 8 else { throw Invalid() }
            if input[index] == colon {
                guard compress == nil else { throw Invalid() }
                index += 1
                piece += 1
                compress = piece
                continue
            }
            let start = index
            let end = min(length, start + 4)
            var value: UInt16 = 0
            while index < end, let digit = hexDigit(input[index]) {
                value = value * 0x10 + UInt16(digit)
                index += 1
            }
            if index < length {
                if input[index] == dot {
                    guard index != start, piece <= 6 else { throw Invalid() }
                    index = start
                    embedsIPv4 = true
                } else if input[index] == colon {
                    index += 1
                    guard index != length else { throw Invalid() }
                } else {
                    throw Invalid()
                }
            }
            if embedsIPv4 {
                break
            }
            pieces[piece] = value
            piece += 1
        }
        if embedsIPv4 {
            guard piece <= 6 else { throw Invalid() }
            var seen = 0
            while index < length {
                if seen > 0 {
                    guard seen < 4, input[index] == dot else { throw Invalid() }
                    index += 1
                }
                var number: UInt16?
                while index < length, let digit = asciiDigit(Unicode.Scalar(input[index])) {
                    if let current = number {
                        let next = current * 10 + UInt16(digit)
                        guard current != 0, next <= 255 else { throw Invalid() }
                        number = next
                    } else {
                        number = UInt16(digit)
                    }
                    index += 1
                }
                guard let number else { throw Invalid() }
                pieces[piece] = pieces[piece] * 0x100 + number
                seen += 1
                if seen == 2 || seen == 4 {
                    piece += 1
                }
            }
            guard seen == 4 else { throw Invalid() }
        }
        guard index >= length else { throw Invalid() }
        if let compress {
            var swaps = piece - compress
            piece = 7
            while swaps > 0 {
                pieces.swapAt(piece, compress + swaps - 1)
                swaps -= 1
                piece -= 1
            }
        } else if piece != 8 {
            throw Invalid()
        }
        return serialized(pieces)
    }

    private static func serialized(_ pieces: [UInt16]) -> String {
        var longest = (start: -1, length: 1)
        var run: Int?
        for index in 0...8 {
            if index < 8, pieces[index] == 0 {
                run = run ?? index
            } else if let start = run {
                if index - start > longest.length {
                    longest = (start, index - start)
                }
                run = nil
            }
        }
        var text = ""
        var index = 0
        while index < 8 {
            if index == longest.start {
                text += index == 0 ? "::" : ":"
                index += longest.length
                continue
            }
            text += String(pieces[index], radix: 16)
            if index < 7 {
                text += ":"
            }
            index += 1
        }
        return text
    }

    private static func isASCIIAlpha(_ scalar: Unicode.Scalar) -> Bool {
        ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar)
    }

    private static func asciiDigit(_ scalar: Unicode.Scalar) -> Int? {
        ("0"..."9").contains(scalar) ? Int(scalar.value - 0x30) : nil
    }

    private static func hexDigit(_ byte: UInt8) -> Int? {
        switch byte {
        case 0x30...0x39: Int(byte - 0x30)
        case 0x41...0x46: Int(byte - 0x41 + 10)
        case 0x61...0x66: Int(byte - 0x61 + 10)
        default: nil
        }
    }
}
