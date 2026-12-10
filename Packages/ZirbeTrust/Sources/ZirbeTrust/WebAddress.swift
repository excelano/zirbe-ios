// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

public struct WebAddress: Sendable, Equatable, CustomStringConvertible {
    public enum HostKind: Sendable {
        case domain
        case ipv4
        case ipv6
    }

    public let hostKind: HostKind?
    public let port: UInt16?
    private var bytes: [UInt8]
    private let schemeEnd: Int
    private let usernameEnd: Int
    private let hostStart: Int
    private let hostEnd: Int
    private let pathStart: Int
    private var queryStart: Int?
    private var fragmentStart: Int?

    public init?(_ text: String) {
        var parser = Parser(text)
        guard let parsed = try? parser.parse() else { return nil }
        self = parsed
    }

    fileprivate init(
        bytes: [UInt8], schemeEnd: Int, usernameEnd: Int, hostStart: Int, hostEnd: Int, hostKind: HostKind?,
        port: UInt16?, pathStart: Int, queryStart: Int?, fragmentStart: Int?
    ) {
        self.bytes = bytes
        self.schemeEnd = schemeEnd
        self.usernameEnd = usernameEnd
        self.hostStart = hostStart
        self.hostEnd = hostEnd
        self.hostKind = hostKind
        self.port = port
        self.pathStart = pathStart
        self.queryStart = queryStart
        self.fragmentStart = fragmentStart
    }

    public var serialization: String { String(decoding: bytes, as: UTF8.self) }

    public var description: String { serialization }

    public var scheme: String { slice(0..<schemeEnd) }

    public var username: String {
        hasAuthority && usernameEnd > schemeEnd + 3 ? slice((schemeEnd + 3)..<usernameEnd) : ""
    }

    public var password: String? {
        guard hasAuthority, usernameEnd != bytes.count, bytes[usernameEnd] == UInt8(ascii: ":") else { return nil }
        return slice((usernameEnd + 1)..<(hostStart - 1))
    }

    public var host: String? {
        hostKind == nil ? nil : slice(hostStart..<hostEnd)
    }

    public var path: String { slice(pathStart..<(queryStart ?? fragmentStart ?? bytes.count)) }

    public var pathSegments: [String]? {
        let path = path
        guard path.utf8.first == UInt8(ascii: "/") else { return nil }
        return TrustText.split(String(path.unicodeScalars.dropFirst()), on: "/", keepingEmpty: true)
    }

    var afterHost: [UInt8] { Array(bytes[pathStart...]) }

    public var query: String? {
        queryStart.map { slice(($0 + 1)..<(fragmentStart ?? bytes.count)) }
    }

    public var fragment: String? {
        fragmentStart.map { slice(($0 + 1)..<bytes.count) }
    }

    public var queryPairs: [(name: String, value: String)] {
        let query = queryStart.map { Array(bytes[($0 + 1)..<(fragmentStart ?? bytes.count)]) } ?? []
        return query.split(separator: UInt8(ascii: "&")).map { sequence in
            let parts = sequence.split(separator: UInt8(ascii: "="), maxSplits: 1, omittingEmptySubsequences: false)
            return (Self.formDecoded(parts[0]), Self.formDecoded(parts.count > 1 ? parts[1] : []))
        }
    }

    public func withoutQuery() -> WebAddress {
        var address = self
        let fragment = address.takeFragment()
        if let start = address.queryStart {
            address.bytes.removeSubrange(start...)
            address.queryStart = nil
        }
        if fragment == nil, address.cannotBeABase {
            while address.bytes.last == UInt8(ascii: " ") {
                address.bytes.removeLast()
            }
        }
        address.restore(fragment)
        return address
    }

    public func withQueryPairs(_ pairs: [(name: String, value: String)]) -> WebAddress {
        var address = self
        let fragment = address.takeFragment()
        let start = address.queryStart ?? address.bytes.count
        address.bytes.removeSubrange(start...)
        address.bytes.append(UInt8(ascii: "?"))
        address.queryStart = start
        for (name, value) in pairs {
            if address.bytes.count > start + 1 {
                address.bytes.append(UInt8(ascii: "&"))
            }
            address.bytes += Array(Self.formEncoded(name).utf8) + [UInt8(ascii: "=")] + Array(Self.formEncoded(value).utf8)
        }
        address.restore(fragment)
        return address
    }

    static func formEncoded(_ text: String) -> String {
        var encoded: [UInt8] = []
        for byte in text.utf8 {
            switch byte {
            case UInt8(ascii: "*"), UInt8(ascii: "-"), UInt8(ascii: "."), UInt8(ascii: "_"), 0x30...0x39, 0x41...0x5A, 0x61...0x7A:
                encoded.append(byte)
            case UInt8(ascii: " "):
                encoded.append(UInt8(ascii: "+"))
            default:
                encoded += percentEncoded(byte)
            }
        }
        return String(decoding: encoded, as: UTF8.self)
    }

    private static func formDecoded(_ bytes: ArraySlice<UInt8>) -> String {
        let spaced = bytes.map { $0 == UInt8(ascii: "+") ? UInt8(ascii: " ") : $0 }
        return String(decoding: percentDecoded(spaced), as: UTF8.self)
    }

    private var hasAuthority: Bool {
        bytes[schemeEnd...].starts(with: "://".utf8)
    }

    private var cannotBeABase: Bool {
        !bytes[(schemeEnd + 1)...].starts(with: "/".utf8)
    }

    private func slice(_ range: Range<Int>) -> String {
        String(decoding: bytes[range], as: UTF8.self)
    }

    private mutating func takeFragment() -> [UInt8]? {
        guard let start = fragmentStart else { return nil }
        let fragment = Array(bytes[(start + 1)...])
        bytes.removeSubrange(start...)
        fragmentStart = nil
        return fragment
    }

    private mutating func restore(_ fragment: [UInt8]?) {
        guard let fragment else { return }
        fragmentStart = bytes.count
        bytes += [UInt8(ascii: "#")] + fragment
    }
}

private struct Invalid: Error {}

private struct Parser {
    private enum Kind {
        case file
        case special
        case other
    }

    private let input: [Unicode.Scalar]
    private let breaks: Set<Int>
    private var out: [UInt8] = []
    private var kind = Kind.other
    private var schemeEnd = 0
    private var defaultPort: Int?

    init(_ text: String) {
        var scalars = Array(text.unicodeScalars)[...]
        while let first = scalars.first, first.value <= 0x20 {
            scalars.removeFirst()
        }
        while let last = scalars.last, last.value <= 0x20 {
            scalars.removeLast()
        }
        var kept: [Unicode.Scalar] = []
        var breaks: Set<Int> = []
        for scalar in scalars {
            if scalar == "\t" || scalar == "\n" || scalar == "\r" {
                breaks.insert(kept.count)
            } else {
                kept.append(scalar)
            }
        }
        input = kept
        self.breaks = breaks
    }

    mutating func parse() throws(Invalid) -> WebAddress {
        guard let first = input.first, isASCIIAlpha(first) else { throw Invalid() }
        var index = 0
        while true {
            guard index < input.count else { throw Invalid() }
            let scalar = input[index]
            if scalar == ":" {
                break
            }
            guard isASCIIAlpha(scalar) || asciiDigit(scalar) != nil || scalar == "+" || scalar == "-" || scalar == "." else {
                throw Invalid()
            }
            out.append(UInt8(scalar.value) | (isASCIIAlpha(scalar) ? 0x20 : 0))
            index += 1
        }
        schemeEnd = out.count
        let scheme = String(decoding: out, as: UTF8.self)
        switch scheme {
        case "file": kind = .file
        case "http", "ws": (kind, defaultPort) = (.special, 80)
        case "https", "wss": (kind, defaultPort) = (.special, 443)
        case "ftp": (kind, defaultPort) = (.special, 21)
        default: kind = .other
        }
        out.append(UInt8(ascii: ":"))
        index += 1
        switch kind {
        case .file:
            return try file(from: index)
        case .special:
            while index < input.count, isSlash(input[index]) {
                index += 1
            }
            return try afterDoubleSlash(from: index)
        case .other:
            if starts(at: index, with: "//") {
                return try afterDoubleSlash(from: index + 2)
            }
            let pathStart = out.count
            let rest: Int
            if at(index) == "/" {
                out.append(UInt8(ascii: "/"))
                rest = path(pathStart, from: index + 1)
            } else {
                rest = opaquePath(from: index)
            }
            return finish(usernameEnd: pathStart, hostStart: pathStart, hostEnd: pathStart, host: nil, port: nil, pathStart: pathStart, from: rest)
        }
    }

    private mutating func afterDoubleSlash(from index: Int) throws(Invalid) -> WebAddress {
        out += Array("//".utf8)
        let before = out.count
        let (usernameEnd, afterUserinfo) = try userinfo(from: index)
        let hasAuthority = before != out.count
        let hostStart = out.count
        let (hostEnd, host, port, afterHost) = try hostAndPort(from: afterUserinfo)
        if host == nil, hasAuthority {
            throw Invalid()
        }
        let pathStart = out.count
        let rest = pathStartState(from: afterHost)
        return finish(usernameEnd: usernameEnd, hostStart: hostStart, hostEnd: hostEnd, host: host, port: port, pathStart: pathStart, from: rest)
    }

    private mutating func userinfo(from index: Int) throws(Invalid) -> (usernameEnd: Int, rest: Int) {
        var lastAt: Int?
        var scan = index
        while scan < input.count, !endsAuthority(input[scan]) {
            if input[scan] == "@" {
                lastAt = scan
            }
            scan += 1
        }
        guard let at = lastAt else { return (out.count, index) }
        if at == index {
            if let next = self.at(at + 1), endsAuthority(next) {
                throw Invalid()
            }
            return (out.count, at + 1)
        }
        var usernameEnd: Int?
        var hasUsername = false
        var hasPassword = false
        for position in index..<at {
            let scalar = input[position]
            if scalar == ":", usernameEnd == nil {
                usernameEnd = out.count
                if position + 1 < at {
                    out.append(UInt8(ascii: ":"))
                    hasPassword = true
                }
            } else {
                hasUsername = hasUsername || !hasPassword
                encode(scalar, Encode.userinfo)
            }
        }
        let end = usernameEnd ?? out.count
        if hasUsername || hasPassword {
            out.append(UInt8(ascii: "@"))
        }
        return (end, at + 1)
    }

    private mutating func hostAndPort(from index: Int) throws(Invalid) -> (Int, WebAddress.HostKind?, UInt16?, Int) {
        var end = index
        var inBrackets = false
        while end < input.count {
            let scalar = input[end]
            if (scalar == ":" && !inBrackets) || endsAuthority(scalar) {
                break
            }
            if scalar == "[" {
                inBrackets = true
            } else if scalar == "]" {
                inBrackets = false
            }
            end += 1
        }
        let written = input[index..<end]
        if kind == .special, written.isEmpty {
            throw Invalid()
        }
        let (text, host) = kind == .other ? try opaqueHost(written) : try specialHost(written)
        out += Array(text.utf8)
        let hostEnd = out.count
        if host == nil, at(end) == ":" || kind == .special {
            throw Invalid()
        }
        guard at(end) == ":" else { return (hostEnd, host, nil, end) }
        var value = 0
        var hasDigit = false
        var rest = end + 1
        while let scalar = at(rest) {
            if let digit = asciiDigit(scalar) {
                value = value * 10 + digit
                if value > Int(UInt16.max) {
                    throw Invalid()
                }
                hasDigit = true
            } else if !(scalar == "/" || scalar == "?" || scalar == "#" || (scalar == "\\" && defaultPort != nil)) {
                throw Invalid()
            } else {
                break
            }
            rest += 1
        }
        let port = hasDigit && value != defaultPort ? UInt16(value) : nil
        if let port {
            out += Array(":\(port)".utf8)
        }
        return (hostEnd, host, port, rest)
    }

    private mutating func file(from index: Int) throws(Invalid) -> WebAddress {
        out = Array("file://".utf8)
        let hostStart = out.count
        var hostEnd = hostStart
        var host: WebAddress.HostKind?
        let rest: Int
        if let first = at(index), isSlash(first), let second = at(index + 1), isSlash(second) {
            var end = index + 2
            while let scalar = at(end), !(isSlash(scalar) || scalar == "?" || scalar == "#") {
                end += 1
            }
            let written = input[(index + 2)..<end]
            var hostRest = end
            if isWindowsDriveLetter(Array(written)) {
                hostRest = index + 2
            } else if !written.isEmpty {
                let (text, found) = try specialHost(written)
                if text != "localhost" {
                    out += Array(text.utf8)
                    host = found
                }
            }
            hostEnd = out.count
            if host == nil {
                out.append(UInt8(ascii: "/"))
                rest = path(hostEnd, from: hostRest)
            } else {
                rest = pathStartState(from: hostRest)
            }
        } else if let first = at(index), isSlash(first) {
            rest = path(hostStart, from: index)
        } else {
            out.append(UInt8(ascii: "/"))
            rest = path(hostStart, from: index)
        }
        return finish(usernameEnd: hostStart, hostStart: hostStart, hostEnd: hostEnd, host: host, port: nil, pathStart: hostEnd, from: rest)
    }

    private mutating func pathStartState(from index: Int) -> Int {
        let pathStart = out.count
        let first = at(index)
        if kind != .other {
            if out.last != UInt8(ascii: "/") {
                out.append(UInt8(ascii: "/"))
                if let first, isSlash(first) {
                    return path(pathStart, from: index + 1)
                }
            }
            return path(pathStart, from: index)
        }
        if first == "?" || first == "#" {
            return index
        }
        if let first, first != "/" {
            out.append(UInt8(ascii: "/"))
        }
        return path(pathStart, from: index)
    }

    private mutating func path(_ pathStart: Int, from start: Int) -> Int {
        var index = start
        while true {
            var segmentStart = out.count
            var endsWithSlash = false
            var pending = index
            while true {
                if breaks.contains(index) {
                    encode(input[pending..<index], Encode.path)
                    pending = index
                }
                guard let scalar = at(index) else {
                    encode(input[pending..<index], Encode.path)
                    break
                }
                if scalar == "/" || (scalar == "\\" && kind != .other) {
                    encode(input[pending..<index], Encode.path)
                    out.append(UInt8(ascii: "/"))
                    endsWithSlash = true
                    index += 1
                    break
                }
                if scalar == "?" || scalar == "#" {
                    encode(input[pending..<index], Encode.path)
                    break
                }
                if kind == .file, out.count > pathStart, isNormalizedWindowsDriveLetter(out[(pathStart + 1)...]) {
                    encode(input[pending..<index], Encode.path)
                    pending = index
                    out.append(UInt8(ascii: "/"))
                    segmentStart += 1
                }
                index += 1
            }
            let segment = Array(out[segmentStart..<(endsWithSlash ? out.count - 1 : out.count)])
            switch String(decoding: segment, as: UTF8.self) {
            case "..", "%2e%2e", "%2e%2E", "%2E%2e", "%2E%2E", "%2e.", "%2E.", ".%2e", ".%2E":
                out.removeSubrange(segmentStart...)
                if out.last == UInt8(ascii: "/"), lastSlashCanBeRemoved(pathStart) {
                    out.removeLast()
                }
                shortenPath(pathStart)
                if endsWithSlash, out.last != UInt8(ascii: "/") {
                    out.append(UInt8(ascii: "/"))
                }
            case ".", "%2e", "%2E":
                out.removeSubrange(segmentStart...)
                if out.last != UInt8(ascii: "/") {
                    out.append(UInt8(ascii: "/"))
                }
            default:
                if kind == .file, segmentStart == pathStart + 1, isWindowsDriveLetter(scalars(segment)) {
                    out.removeSubrange(segmentStart...)
                    out += [segment[0], UInt8(ascii: ":")] + (endsWithSlash ? [UInt8(ascii: "/")] : [])
                }
            }
            if !endsWithSlash {
                break
            }
        }
        if kind == .file {
            let path = out[pathStart...].drop { $0 == UInt8(ascii: "/") }
            out = Array(out[..<pathStart]) + [UInt8(ascii: "/")] + path
        }
        return index
    }

    private func lastSlashCanBeRemoved(_ pathStart: Int) -> Bool {
        let lastSlash = out.count - 1
        guard lastSlash > pathStart, let slash = out[pathStart..<lastSlash].lastIndex(of: UInt8(ascii: "/")) else {
            return false
        }
        let after = out[slash...]
        return !("/\\?#".utf8.contains(after[slash]) && startsWithWindowsDriveLetter(scalars(after.dropFirst())))
    }

    private mutating func shortenPath(_ pathStart: Int) {
        if out.count == pathStart || (kind == .file && isNormalizedWindowsDriveLetter(out[pathStart...])) {
            return
        }
        guard let slash = out[pathStart...].lastIndex(of: UInt8(ascii: "/")) else { return }
        if !(kind == .file && isNormalizedWindowsDriveLetter(out[(slash + 1)...])) {
            out.removeSubrange((slash + 1)...)
        }
    }

    private mutating func opaquePath(from start: Int) -> Int {
        var index = start
        while let scalar = at(index), scalar != "?", scalar != "#" {
            encode(scalar, Encode.controls)
            index += 1
        }
        return index
    }

    private mutating func finish(
        usernameEnd: Int, hostStart: Int, hostEnd: Int, host: WebAddress.HostKind?, port: UInt16?, pathStart: Int, from start: Int
    ) -> WebAddress {
        var pathStart = pathStart
        if pathStart == schemeEnd + 1, out[pathStart...].starts(with: "//".utf8) {
            out.insert(contentsOf: "/.".utf8, at: pathStart)
            pathStart += 2
        }
        var queryStart: Int?
        var fragmentStart: Int?
        var index = start
        if at(index) == "?" {
            queryStart = out.count
            out.append(UInt8(ascii: "?"))
            let end = input[(index + 1)...].firstIndex(of: "#") ?? input.count
            encode(input[(index + 1)..<end], kind == .other ? Encode.query : Encode.specialQuery)
            index = end
        }
        if at(index) == "#" {
            fragmentStart = out.count
            out.append(UInt8(ascii: "#"))
            encode(input[(index + 1)...], Encode.fragment)
        }
        return WebAddress(
            bytes: out, schemeEnd: schemeEnd, usernameEnd: usernameEnd, hostStart: hostStart, hostEnd: hostEnd, hostKind: host,
            port: port, pathStart: pathStart, queryStart: queryStart, fragmentStart: fragmentStart
        )
    }

    private func specialHost(_ written: ArraySlice<Unicode.Scalar>) throws(Invalid) -> (String, WebAddress.HostKind) {
        if written.first == "[" {
            return (try bracketed(written), .ipv6)
        }
        let decoded = percentDecoded(Array(String(String.UnicodeScalarView(written)).utf8))
        guard let domain = IDNA.toASCII(String(decoding: decoded, as: UTF8.self), inURL: true), !domain.isEmpty else {
            throw Invalid()
        }
        return endsInANumber(domain) ? (try ipv4(domain), .ipv4) : (domain, .domain)
    }

    private static let forbiddenInOpaqueHost = Set("\0\t\n\r #/:<>?@[\\]^|".unicodeScalars)

    private func opaqueHost(_ written: ArraySlice<Unicode.Scalar>) throws(Invalid) -> (String, WebAddress.HostKind?) {
        if written.first == "[" {
            return (try bracketed(written), .ipv6)
        }
        if written.contains(where: Self.forbiddenInOpaqueHost.contains) {
            throw Invalid()
        }
        var host: [UInt8] = []
        for scalar in written {
            host += Encode.encoded(scalar, Encode.controls)
        }
        return (String(decoding: host, as: UTF8.self), host.isEmpty ? nil : .domain)
    }

    private func bracketed(_ written: ArraySlice<Unicode.Scalar>) throws(Invalid) -> String {
        guard written.last == "]", written.count >= 2 else { throw Invalid() }
        return "[" + (try ipv6(Array(String(String.UnicodeScalarView(written.dropFirst().dropLast())).utf8))) + "]"
    }

    private mutating func encode(_ scalar: Unicode.Scalar, _ set: (UInt8) -> Bool) {
        out += Encode.encoded(scalar, set)
    }

    private mutating func encode(_ scalars: ArraySlice<Unicode.Scalar>, _ set: (UInt8) -> Bool) {
        for scalar in scalars {
            encode(scalar, set)
        }
    }

    private func at(_ index: Int) -> Unicode.Scalar? {
        index < input.count ? input[index] : nil
    }

    private func starts(at index: Int, with text: String) -> Bool {
        input[min(index, input.count)...].starts(with: text.unicodeScalars)
    }

    private func endsAuthority(_ scalar: Unicode.Scalar) -> Bool {
        scalar == "/" || scalar == "?" || scalar == "#" || (scalar == "\\" && kind != .other)
    }
}

extension WebAddress {
    static func writtenForms(_ text: String) -> Set<String> {
        Set([Encode.path, Encode.specialQuery, Encode.fragment].map { set in
            String(decoding: text.unicodeScalars.flatMap { Encode.encoded($0, set) }, as: UTF8.self)
        })
    }
}

private enum Encode {
    static func controls(_ byte: UInt8) -> Bool { byte < 0x20 || byte == 0x7F }
    static func fragment(_ byte: UInt8) -> Bool { controls(byte) || " \"<>`".utf8.contains(byte) }
    static func query(_ byte: UInt8) -> Bool { controls(byte) || " \"#<>".utf8.contains(byte) }
    static func specialQuery(_ byte: UInt8) -> Bool { query(byte) || byte == UInt8(ascii: "'") }
    static func path(_ byte: UInt8) -> Bool { query(byte) || "?^`{}".utf8.contains(byte) }
    static func userinfo(_ byte: UInt8) -> Bool { path(byte) || "/:;=@[\\]|".utf8.contains(byte) }

    static func encoded(_ scalar: Unicode.Scalar, _ set: (UInt8) -> Bool) -> [UInt8] {
        var bytes: [UInt8] = []
        UTF8.encode(scalar) { byte in
            bytes += byte >= 0x80 || set(byte) ? percentEncoded(byte) : [byte]
        }
        return bytes
    }
}

private func percentEncoded(_ byte: UInt8) -> [UInt8] {
    let digits = Array("0123456789ABCDEF".utf8)
    return [UInt8(ascii: "%"), digits[Int(byte >> 4)], digits[Int(byte & 0x0F)]]
}

private func isSlash(_ scalar: Unicode.Scalar) -> Bool {
    scalar == "/" || scalar == "\\"
}

private func isWindowsDriveLetter(_ scalars: [Unicode.Scalar]) -> Bool {
    scalars.count == 2 && startsWithWindowsDriveLetter(scalars)
}

private func isNormalizedWindowsDriveLetter(_ bytes: ArraySlice<UInt8>) -> Bool {
    isWindowsDriveLetter(scalars(bytes)) && bytes.last == UInt8(ascii: ":")
}

private func startsWithWindowsDriveLetter(_ scalars: [Unicode.Scalar]) -> Bool {
    scalars.count >= 2 && isASCIIAlpha(scalars[0]) && (scalars[1] == ":" || scalars[1] == "|")
        && (scalars.count == 2 || "/\\?#".unicodeScalars.contains(scalars[2]))
}

private func scalars(_ bytes: some Sequence<UInt8>) -> [Unicode.Scalar] {
    bytes.map(Unicode.Scalar.init)
}

private func isASCIIAlpha(_ scalar: Unicode.Scalar) -> Bool {
    ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar)
}

private func asciiDigit(_ scalar: Unicode.Scalar) -> Int? {
    ("0"..."9").contains(scalar) ? Int(scalar.value - 0x30) : nil
}

private func hexDigit(_ byte: UInt8) -> Int? {
    switch byte {
    case 0x30...0x39: Int(byte - 0x30)
    case 0x41...0x46: Int(byte - 0x41 + 10)
    case 0x61...0x66: Int(byte - 0x61 + 10)
    default: nil
    }
}

func percentDecoded(_ bytes: [UInt8]) -> [UInt8] {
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

private func endsInANumber(_ domain: String) -> Bool {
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

private let overflow: UInt64 = 1 << 32

private func ipv4Number(_ text: String) -> UInt64? {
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

private func ipv4(_ domain: String) throws(Invalid) -> String {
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

private func ipv6(_ input: [UInt8]) throws(Invalid) -> String {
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

private func serialized(_ pieces: [UInt16]) -> String {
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

