// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

public enum Tracker: Equatable, Sendable {
    case size
    case hidden
    case host
    case recipient
}

let trackerHosts = TrustText.split(GeneratedTables.trackerHosts, on: "\n")
let trackerSizeProperties = TrustText.split(GeneratedTables.trackerSizeProperties, on: "\n")
let trackerHiddenDeclarations = TrustText.split(GeneratedTables.trackerHiddenDeclarations, on: "\n").map { line in
    let parts = TrustText.split(line, on: "|", limit: 1, keepingEmpty: true)
    return (property: parts[0], value: parts[1])
}

public struct Recipient: Equatable, Sendable {
    let lowercase: [[UInt8]]
    let asWritten: [[UInt8]]
    let inWebAddress: [[UInt8]]

    public init(_ addresses: [String]) {
        var lowercase: Set<[UInt8]> = []
        var asWritten: Set<[UInt8]> = []
        var inWebAddress: Set<[UInt8]> = []
        for address in addresses {
            let address = TrustText.asciiLowercased(TrustText.trimmed(address))
            guard !address.isEmpty else { continue }
            let bytes = Array(address.utf8)
            lowercase.insert(percentEncodedAddress(bytes))
            lowercase.insert(hex(Digest.md5(bytes)))
            lowercase.insert(hex(Digest.sha256(bytes)))
            for prefix in 0..<3 {
                let standard = base64Inner(bytes, prefix: prefix)
                asWritten.insert(urlSafe(standard))
                asWritten.insert(standard)
            }
            lowercase.insert(bytes)
            inWebAddress.formUnion(WebAddress.writtenForms(address).map { Array($0.utf8) })
        }
        self.lowercase = lowercase.sorted { $0.lexicographicallyPrecedes($1) }
        self.asWritten = asWritten.sorted { $0.lexicographicallyPrecedes($1) }
        self.inWebAddress = inWebAddress.subtracting(lowercase).sorted { $0.lexicographicallyPrecedes($1) }
    }

    public func named(in url: String) -> Bool {
        WebAddress(TrustText.trimmed(url)).map { isWeb($0) && names($0) } ?? false
    }

    func names(_ url: WebAddress) -> Bool {
        let afterHost = url.afterHost
        let decoded = Array(String(decoding: percentDecoded(afterHost), as: UTF8.self).utf8)
        return [afterHost, decoded].contains { text in
            let lowered = text.map { (0x41...0x5A).contains($0) ? $0 + 0x20 : $0 }
            return lowercase.contains { TrustText.holds(lowered, $0) } || asWritten.contains { TrustText.holds(text, $0) }
        }
    }
}

public func declaredTracker(width: String?, height: String?, style: String?, hidden: Bool) -> Tracker? {
    let declarations = declarations(style)
    let tiny = [width, height].compactMap { $0 }.contains(where: atMostOnePixel)
        || declarations.contains { property, value in
            trackerSizeProperties.contains { TrustText.same($0, property) } && atMostOnePixel(value)
        }
    if tiny {
        return .size
    }
    return hidden || invisible(declarations) ? .hidden : nil
}

func hides(style: String?, hidden: Bool) -> Bool {
    let declarations = declarations(style)
    return hidden || invisible(declarations)
        || declarations.contains { property, value in TrustText.same(property, "font-size") && zeroLength(value) }
}

private func declarations(_ style: String?) -> [(String, String)] {
    TrustText.split(style ?? "", on: ";", keepingEmpty: true).compactMap { declaration -> (String, String)? in
        let parts = TrustText.split(declaration, on: ":", limit: 1, keepingEmpty: true)
        guard parts.count == 2 else { return nil }
        let value = TrustText.trimmed(TrustText.asciiLowercased(parts[1]))
        let important = withoutSuffix(value, "important").flatMap { withoutSuffix(TrustText.trimmed($0), "!") }
        return (TrustText.asciiLowercased(TrustText.trimmed(parts[0])), TrustText.trimmed(important ?? value))
    }
}

private func invisible(_ declarations: [(String, String)]) -> Bool {
    declarations.contains { property, value in
        trackerHiddenDeclarations.contains { TrustText.same($0.property, property) && sameValue(value, $0.value) }
    }
}

private func zeroLength(_ value: String) -> Bool {
    var scalars = Array(value.unicodeScalars)
    while let last = scalars.last, last.isASCII, (0x41...0x5A).contains(last.value) || (0x61...0x7A).contains(last.value) || last == "%" {
        scalars.removeLast()
    }
    return float(TrustText.trimmed(String(String.UnicodeScalarView(scalars)))) == 0
}

public func tracker(url: String, recipient: Recipient) -> Tracker? {
    guard let parsed = WebAddress(TrustText.trimmed(url)), isWeb(parsed) else { return nil }
    if let host = parsed.host, isTrackerHost(host) {
        return .host
    }
    return recipient.names(parsed) ? .recipient : nil
}

public func isTrackerHost(_ host: String) -> Bool {
    Broad.listed(trackerHosts, host)
}

public func trackerBlockRules(_ recipient: Recipient) -> String? {
    trackerBlockRules(from: trackerHosts, recipient: recipient)
}

func trackerBlockRules(from hosts: [String], recipient: Recipient) -> String? {
    var rules = hosts.map { host in
        blockRule(#"^https?://([^/@]*@)?([^/:@]+\.)?"# + regexEscaped(host) + #"\.*(:[0-9]+)?/"#, caseSensitive: false)
    }
    let afterHost = "^https?://[^/]+/.*"
    for needle in (recipient.lowercase + recipient.inWebAddress).map(text) where needle.unicodeScalars.allSatisfy(\.isASCII) {
        rules.append(blockRule(afterHost + regexEscaped(needle), caseSensitive: false))
    }
    for needle in recipient.asWritten.map(text) {
        rules.append(blockRule(afterHost + regexEscaped(needle), caseSensitive: true))
        let escaped = TrustText.split(needle, on: "+", keepingEmpty: true).joined(separator: "%2B")
        let encoded = TrustText.split(escaped, on: "/", keepingEmpty: true).joined(separator: "%2F")
        if !TrustText.same(encoded, needle) {
            rules.append(blockRule(afterHost + regexEscaped(encoded), caseSensitive: true))
        }
    }
    return rules.isEmpty ? nil : "[" + rules.joined(separator: ",") + "]"
}

private func blockRule(_ filter: String, caseSensitive: Bool) -> String {
    let sensitivity = caseSensitive ? #","url-filter-is-case-sensitive":true"# : ""
    return #"{"trigger":{"url-filter":"# + jsonString(filter) + sensitivity + #","resource-type":["image"]},"action":{"type":"block"}}"#
}

private func regexEscaped(_ text: String) -> String {
    var escaped = ""
    for scalar in text.unicodeScalars {
        if #"\^$.|?*+()[]{}"#.unicodeScalars.contains(scalar) {
            escaped.unicodeScalars.append("\\")
        }
        escaped.unicodeScalars.append(scalar)
    }
    return escaped
}

private func jsonString(_ text: String) -> String {
    var written = "\""
    for scalar in text.unicodeScalars {
        switch scalar {
        case "\"": written += "\\\""
        case "\\": written += "\\\\"
        case _ where scalar.value < 0x20:
            written += "\\u00" + String(decoding: hex([UInt8(scalar.value)]), as: UTF8.self)
        default: written.unicodeScalars.append(scalar)
        }
    }
    return written + "\""
}

private func isWeb(_ url: WebAddress) -> Bool {
    url.scheme == "https" || url.scheme == "http"
}

private func text(_ bytes: [UInt8]) -> String {
    String(decoding: bytes, as: UTF8.self)
}

private func percentEncodedAddress(_ bytes: [UInt8]) -> [UInt8] {
    bytes.flatMap { byte -> [UInt8] in
        switch byte {
        case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "0")...UInt8(ascii: "9"),
             UInt8(ascii: "-"), UInt8(ascii: "."), UInt8(ascii: "_"), UInt8(ascii: "~"):
            [byte]
        default:
            [UInt8(ascii: "%")] + hex([byte])
        }
    }
}

private func hex(_ bytes: [UInt8]) -> [UInt8] {
    let digits = Array("0123456789abcdef".utf8)
    return bytes.flatMap { [digits[Int($0 >> 4)], digits[Int($0 & 0x0F)]] }
}

private func base64Inner(_ address: [UInt8], prefix: Int) -> [UInt8] {
    let bytes = [UInt8](repeating: 0, count: prefix) + address
    return Array(base64(bytes)[((prefix * 8 + 5) / 6)..<(bytes.count * 8 / 6)])
}

private func base64(_ bytes: [UInt8]) -> [UInt8] {
    let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".utf8)
    var encoded: [UInt8] = []
    for start in stride(from: 0, to: bytes.count, by: 3) {
        let chunk = Array(bytes[start..<min(start + 3, bytes.count)])
        let joined = chunk.enumerated().reduce(UInt32(0)) { $0 | UInt32($1.element) << (16 - 8 * $1.offset) }
        for index in 0...chunk.count {
            encoded.append(alphabet[Int(joined >> (18 - 6 * index) & 0x3F)])
        }
    }
    return encoded
}

private func urlSafe(_ standard: [UInt8]) -> [UInt8] {
    standard.map { byte in
        switch byte {
        case UInt8(ascii: "+"): UInt8(ascii: "-")
        case UInt8(ascii: "/"): UInt8(ascii: "_")
        default: byte
        }
    }
}

private func withoutSuffix(_ text: String, _ suffix: String) -> String? {
    guard text.utf8.reversed().starts(with: suffix.utf8.reversed()) else { return nil }
    return String(String.UnicodeScalarView(text.unicodeScalars.dropLast(suffix.unicodeScalars.count)))
}

private func atMostOnePixel(_ length: String) -> Bool {
    let length = TrustText.asciiLowercased(TrustText.trimmed(length))
    let number = TrustText.trimmed(withoutSuffix(length, "px") ?? length)
    return float(number).map { $0 <= 1 } ?? false
}

private func sameValue(_ value: String, _ expected: String) -> Bool {
    let number = { (text: String) in float(TrustText.trimmed(withoutSuffix(text, "%") ?? text)) }
    if let value = number(value), let expected = number(expected) {
        return value == expected
    }
    return TrustText.same(value, expected)
}

private func float(_ text: String) -> Float? {
    var bytes = Array(text.utf8)[...]
    if bytes.first == UInt8(ascii: "+") || bytes.first == UInt8(ascii: "-") {
        bytes = bytes.dropFirst()
    }
    let word = TrustText.asciiLowercased(String(decoding: bytes, as: UTF8.self))
    if ["inf", "infinity", "nan"].contains(word) {
        return Float(text)
    }
    let isDigit = { (byte: UInt8) in (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) }
    let whole = bytes.prefix(while: isDigit)
    bytes = bytes.dropFirst(whole.count)
    var fraction = ArraySlice<UInt8>()
    if bytes.first == UInt8(ascii: ".") {
        bytes = bytes.dropFirst()
        fraction = bytes.prefix(while: isDigit)
        bytes = bytes.dropFirst(fraction.count)
    }
    guard !whole.isEmpty || !fraction.isEmpty else { return nil }
    if bytes.first == UInt8(ascii: "e") || bytes.first == UInt8(ascii: "E") {
        bytes = bytes.dropFirst()
        if bytes.first == UInt8(ascii: "+") || bytes.first == UInt8(ascii: "-") {
            bytes = bytes.dropFirst()
        }
        let exponent = bytes.prefix(while: isDigit)
        guard !exponent.isEmpty else { return nil }
        bytes = bytes.dropFirst(exponent.count)
    }
    return bytes.isEmpty ? Float(text) : nil
}
