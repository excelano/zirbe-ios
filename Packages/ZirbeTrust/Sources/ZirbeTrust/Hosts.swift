// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

public enum Hosts {
    public static func ascii(_ host: String) -> String? {
        let host = withoutTrailingDots(host)
        let ascii = TrustText.invisible(host) ? TrustText.lowercased(host) : IDNA.toASCII(host)
        return ascii?.isEmpty == false ? ascii : nil
    }

    public static func unicode(_ host: String) -> String {
        IDNA.toUnicode(host).text
    }

    public static func registrable(_ host: String) -> String? {
        guard !isNumeric(host), let ascii = ascii(host), let domain = PublicSuffixList.shared.domain(Array(ascii.utf8)) else { return nil }
        return String(decoding: domain, as: UTF8.self)
    }

    public static func isPublicSuffix(_ host: String) -> Bool {
        guard let ascii = ascii(host) else { return false }
        return PublicSuffixList.shared.suffix(Array(ascii.utf8)) == Array(ascii.utf8)
    }

    public static func hostOf(_ address: String) -> String {
        normalized(TrustText.trimmed(split(address)?.domain ?? address))
    }

    public static func addressDomain(_ address: String) -> String {
        let host = hostOf(address)
        return registrable(host) ?? host
    }

    public static func shown(_ host: String) -> String {
        if TrustText.invisible(host) {
            return TrustText.visible(TrustText.lowercased(host))
        }
        let (unicode, valid) = IDNA.toUnicode(host)
        let labels = unicode.unicodeScalars.split(separator: ".", omittingEmptySubsequences: false)
        if !valid || !labels.allSatisfy({ AlphabetSet.isSingleScript(String($0)) }) {
            return IDNA.toASCII(host) ?? host
        }
        return unicode
    }

    public static func shownAddress(_ address: String) -> String {
        guard let (local, domain) = split(address) else { return TrustText.visible(shown(address)) }
        return TrustText.shownLocalPart(local) + "@" + TrustText.visible(shown(domain))
    }

    static func split(_ address: String) -> (local: String, domain: String)? {
        let scalars = address.unicodeScalars
        guard let at = scalars.lastIndex(of: "@") else { return nil }
        return (String(scalars[..<at]), String(scalars[scalars.index(after: at)...]))
    }

    static func isNumeric(_ host: String) -> Bool {
        var bytes = Array(withoutTrailingDots(host).utf8)[...]
        if bytes.first == UInt8(ascii: "["), bytes.last == UInt8(ascii: "]") {
            bytes = bytes.dropFirst().dropLast()
        }
        return IPReader.reads(bytes) { $0.ipv4() != nil } || IPReader.reads(bytes) { $0.ipv6() }
    }

    static func withoutTrailingDots(_ host: String) -> String {
        var scalars = host.unicodeScalars
        while scalars.last == "." {
            scalars.removeLast()
        }
        return String(scalars)
    }

    static func normalized(_ host: String) -> String {
        TrustText.lowercased(withoutTrailingDots(host))
    }

    static func within(_ host: String, _ domain: String) -> Bool {
        same(host, domain) || host.utf8.reversed().starts(with: ("." + domain).utf8.reversed())
    }

    static func same(_ host: String, _ other: String) -> Bool {
        TrustText.same(host, other)
    }
}

private struct IPReader {
    private static let colon = UInt8(ascii: ":")

    private let bytes: ArraySlice<UInt8>
    private var at: Int

    static func reads(_ bytes: ArraySlice<UInt8>, _ read: (inout IPReader) -> Bool) -> Bool {
        var reader = IPReader(bytes: bytes, at: bytes.startIndex)
        return read(&reader) && reader.at == bytes.endIndex
    }

    mutating func ipv4() -> [Int]? {
        atomically { reader in
            var octets: [Int] = []
            for index in 0..<4 {
                guard let octet = reader.separated(UInt8(ascii: "."), index, {
                    $0.number(radix: 10, maxDigits: 3, max: 0xFF, zeroPrefix: false)
                }) else { return nil }
                octets.append(octet)
            }
            return octets
        }
    }

    mutating func ipv6() -> Bool {
        atomically { reader -> Bool? in
            let head = reader.groups(limit: 8)
            if head.count == 8 { return true }
            guard !head.ipv4, reader.char(Self.colon), reader.char(Self.colon) else { return nil }
            _ = reader.groups(limit: 8 - (head.count + 1))
            return true
        } ?? false
    }

    private mutating func groups(limit: Int) -> (count: Int, ipv4: Bool) {
        for index in 0..<limit {
            if index < limit - 1, separated(Self.colon, index, { $0.ipv4() }) != nil {
                return (index + 2, true)
            }
            guard separated(Self.colon, index, {
                $0.number(radix: 16, maxDigits: 4, max: 0xFFFF, zeroPrefix: true)
            }) != nil else { return (index, false) }
        }
        return (limit, false)
    }

    private mutating func atomically<T>(_ read: (inout IPReader) -> T?) -> T? {
        let start = at
        let result = read(&self)
        if result == nil { at = start }
        return result
    }

    private mutating func char(_ expected: UInt8) -> Bool {
        guard at < bytes.endIndex, bytes[at] == expected else { return false }
        at += 1
        return true
    }

    private mutating func separated<T>(_ separator: UInt8, _ index: Int, _ read: (inout IPReader) -> T?) -> T? {
        atomically { reader in
            if index > 0, !reader.char(separator) { return nil }
            return read(&reader)
        }
    }

    private mutating func number(radix: Int, maxDigits: Int, max: Int, zeroPrefix: Bool) -> Int? {
        atomically { reader in
            let leadingZero = reader.at < reader.bytes.endIndex && reader.bytes[reader.at] == UInt8(ascii: "0")
            var value = 0
            var digits = 0
            while reader.at < reader.bytes.endIndex, let digit = Self.digit(reader.bytes[reader.at], radix: radix) {
                reader.at += 1
                value = value * radix + digit
                digits += 1
                guard value <= max, digits <= maxDigits else { return nil }
            }
            guard digits > 0, zeroPrefix || !leadingZero || digits == 1 else { return nil }
            return value
        }
    }

    private static func digit(_ byte: UInt8, radix: Int) -> Int? {
        switch byte {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): Int(byte - UInt8(ascii: "0"))
        case UInt8(ascii: "a")...UInt8(ascii: "f") where radix == 16: Int(byte - UInt8(ascii: "a")) + 10
        case UInt8(ascii: "A")...UInt8(ascii: "F") where radix == 16: Int(byte - UInt8(ascii: "A")) + 10
        default: nil
        }
    }
}
