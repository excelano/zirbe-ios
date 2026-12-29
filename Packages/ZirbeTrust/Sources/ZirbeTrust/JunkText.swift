// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

public struct JunkFacts: Equatable, Sendable {
    public var from: String?
    public var replyTo: String?
    public var subject: String
    public var text: String
    public var html: Bool
    public var list: Bool
    public var attachmentGroups: [String]
    public var spamFlag: Bool
    public var spamScore: Double?

    public init(
        from: String? = nil, replyTo: String? = nil, subject: String = "", text: String = "", html: Bool = false,
        list: Bool = false, attachmentGroups: [String] = [], spamFlag: Bool = false, spamScore: Double? = nil
    ) {
        self.from = from
        self.replyTo = replyTo
        self.subject = subject
        self.text = text
        self.html = html
        self.list = list
        self.attachmentGroups = attachmentGroups
        self.spamFlag = spamFlag
        self.spamScore = spamScore
    }
}

public enum JunkText {
    public static func filterText(_ part: String, html: Bool) -> String {
        let bytes = Array(part.utf8)
        guard html else { return String(decoding: cut(bytes, GeneratedTables.junkTextCap), as: UTF8.self) }
        let (stripped, addresses) = strip(withoutHidden(cut(bytes, GeneratedTables.junkMarkupCap)))
        var text = cut(stripped, GeneratedTables.junkTextCap)
        for address in addresses {
            text.append(0x0A)
            text += address
        }
        return String(decoding: text, as: UTF8.self)
    }

    public static func spamFacts(_ headers: [(String, String)]) -> (Bool, Double?) {
        func header(_ name: String) -> String? {
            headers.first { TrustText.asciiLowercased($0.0) == TrustText.asciiLowercased(name) }
                .map { TrustText.trimmed($0.1) }
        }
        let flag = header("X-Spam-Flag").map { TrustText.asciiLowercased($0) == "yes" } ?? false
        let score = header("X-Spam-Status").flatMap(statusScore)
            ?? header("X-Spam-Score").flatMap(number)
            ?? header("X-Spam-Level").map { Double($0.utf8.filter { $0 == UInt8(ascii: "*") }.count) }
        return (flag, score)
    }

    public static func tokens(_ facts: JunkFacts) -> [String] {
        var tokens: [String] = []
        let from = facts.from.map(TrustText.trimmed).flatMap { $0.isEmpty ? nil : $0 }
        let fromDomain = from.flatMap(senderDomain)
        if let from {
            tokens.append("from:" + lowered(from))
        }
        if let fromDomain {
            tokens.append("from-domain:" + fromDomain)
        }
        if let domain = facts.replyTo.flatMap(senderDomain), fromDomain.map({ !TrustText.same($0, domain) }) ?? true {
            tokens.append("reply-to-domain:" + domain)
        }
        words(Array(facts.subject.unicodeScalars)) { tokens.append("subject:" + $0) }
        var plain: [Unicode.Scalar] = []
        let scalars = Array(facts.text.unicodeScalars)
        var at = 0
        while let start = nextAddress(scalars, from: at) {
            plain += scalars[at..<start]
            plain.append(" ")
            var end = start
            while end < scalars.count, !TrustText.isWhitespace(scalars[end]), !["<", ">", "\""].contains(scalars[end]) {
                end += 1
            }
            var address = scalars[start..<end]
            while let last = address.last, GeneratedTables.junkTrailingPunctuation.unicodeScalars.contains(last) {
                address.removeLast()
            }
            let domain = urlDomain(String(String.UnicodeScalarView(address)))
            if !domain.isEmpty {
                tokens.append("url:" + domain)
            }
            at = end
        }
        plain += scalars[at...]
        words(plain) { tokens.append($0) }
        if facts.list {
            tokens.append("list:yes")
        }
        if facts.html {
            tokens.append("html:yes")
        }
        for group in facts.attachmentGroups {
            tokens.append("attachment:" + group)
        }
        if facts.spamFlag {
            tokens.append("spam-flag:yes")
        }
        if let score = facts.spamScore, score >= GeneratedTables.junkSpamScoreHigh {
            tokens.append("spam-score:high")
        }
        tokens.sort(by: TrustText.precedes)
        var unique: [String] = []
        for token in tokens where unique.last.map({ !TrustText.same($0, token) }) ?? true {
            unique.append(token)
        }
        return unique
    }

    static func lowered(_ text: String) -> String {
        var result = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            result.append(contentsOf: UnicodeTables.lowercase[scalar] ?? [scalar])
        }
        return String(result)
    }

    private static func senderDomain(_ address: String) -> String? {
        let address = TrustText.trimmed(address)
        guard address.unicodeScalars.contains("@") else { return nil }
        let domain = Hosts.addressDomain(address)
        return domain.isEmpty ? nil : domain
    }

    private static func urlDomain(_ address: String) -> String {
        guard let host = WebAddress(address)?.host else { return "" }
        let lowerHost = lowered(host)
        return Hosts.registrable(lowerHost) ?? lowerHost
    }

    private static func words(_ text: [Unicode.Scalar], each: (String) -> Void) {
        var run = String.UnicodeScalarView()
        func finish() {
            guard !run.isEmpty else { return }
            let word = lowered(String(run))
            run = String.UnicodeScalarView()
            let length = word.unicodeScalars.count
            if (GeneratedTables.junkShortestWord...GeneratedTables.junkLongestWord).contains(length) {
                each(word)
            } else if length > GeneratedTables.junkLongestWord {
                each("long:" + String(String.UnicodeScalarView(word.unicodeScalars.prefix(GeneratedTables.junkLongPrefixChars))))
            }
        }
        for scalar in text {
            if TrustText.isAlphanumeric(scalar) {
                run.append(scalar)
            } else if !TrustText.isFormat(scalar) {
                finish()
            }
        }
        finish()
    }

    private static func nextAddress(_ text: [Unicode.Scalar], from: Int) -> Int? {
        var at = from
        while at < text.count {
            if text[at] == "h" || text[at] == "H", startsAddress(text[at...]) {
                return at
            }
            at += 1
        }
        return nil
    }

    private static func startsAddress(_ text: ArraySlice<Unicode.Scalar>) -> Bool {
        ["http://", "https://"].contains { scheme in
            text.count >= scheme.unicodeScalars.count
                && zip(text, scheme.unicodeScalars).allSatisfy { TrustText.asciiLowercased($0) == $1 }
        }
    }

    private static func startsAddress(_ bytes: ArraySlice<UInt8>) -> Bool {
        ["http://", "https://"].contains { scheme in
            bytes.count >= scheme.utf8.count && zip(bytes, scheme.utf8).allSatisfy { lowerByte($0) == $1 }
        }
    }

    private static func statusScore(_ status: String) -> Double? {
        let bytes = Array(status.utf8)
        let marker = Array("score=".utf8)
        guard bytes.count >= marker.count,
              let found = (0...(bytes.count - marker.count)).first(where: { bytes[$0..<($0 + marker.count)].elementsEqual(marker) })
        else { return nil }
        let rest = bytes[(found + marker.count)...]
        let digits = rest.prefix { isDigit($0) || $0 == UInt8(ascii: "-") || $0 == UInt8(ascii: "+") || $0 == UInt8(ascii: ".") }
        return number(String(decoding: digits, as: UTF8.self))
    }

    private static func number(_ text: String) -> Double? {
        var digits = Array(text.utf8)[...]
        if let first = digits.first, first == UInt8(ascii: "+") || first == UInt8(ascii: "-") {
            digits = digits.dropFirst()
        }
        let dots = digits.filter { $0 == UInt8(ascii: ".") }.count
        guard digits.allSatisfy({ isDigit($0) || $0 == UInt8(ascii: ".") }), dots <= 1, digits.contains(where: isDigit) else {
            return nil
        }
        return Double(text)
    }

    private static func isDigit(_ byte: UInt8) -> Bool {
        (0x30...0x39).contains(byte)
    }

    private static func lowerByte(_ byte: UInt8) -> UInt8 {
        (0x41...0x5A).contains(byte) ? byte + 0x20 : byte
    }

    private static func isSpace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0C || byte == 0x0D
    }

    private static func isAlphabetic(_ byte: UInt8) -> Bool {
        (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte)
    }

    private static func isAlphanumericByte(_ byte: UInt8) -> Bool {
        isAlphabetic(byte) || isDigit(byte)
    }

    private static func cut(_ bytes: [UInt8], _ cap: Int) -> [UInt8] {
        var end = min(bytes.count, cap)
        while end < bytes.count, bytes[end] & 0xC0 == 0x80 {
            end -= 1
        }
        return Array(bytes[..<end])
    }

    private static let voidElements = TrustText.split(GeneratedTables.junkVoidElements, on: "\n")
    private static let rawTextElements = ["script", "style"]

    private static func strip(_ html: [UInt8]) -> (text: [UInt8], addresses: [[UInt8]]) {
        var text: [UInt8] = []
        var addresses: [[UInt8]] = []
        var at = 0
        while at < html.count {
            if html[at] != UInt8(ascii: "<") {
                let end = html[at...].firstIndex(of: UInt8(ascii: "<")) ?? html.count
                text += decodeEntities(html[at..<end])
                at = end
                continue
            }
            let (found, next) = markup(html, at: at)
            switch found {
            case let .tag(closing, _, attributes):
                text.append(0x20)
                if !closing {
                    addresses += attributeAddresses(html[attributes])
                }
            case .skipped:
                break
            case .lessThan:
                text.append(UInt8(ascii: "<"))
            }
            at = next
        }
        return (text, addresses)
    }

    private struct OpenElement {
        let name: String
        let hidden: Bool
        let start: Int
    }

    static func withoutHidden(_ html: [UInt8]) -> [UInt8] {
        var open: [OpenElement] = []
        var hidden: [(Int, Int)] = []
        var at = 0
        while let start = html[at...].firstIndex(of: UInt8(ascii: "<")) {
            let (found, next) = markup(html, at: start)
            at = next
            guard case let .tag(closing, name, attributes) = found else { continue }
            if closing {
                if let index = open.lastIndex(where: { $0.name == name }) {
                    if open[index].hidden {
                        hidden.append((open[index].start, at))
                    }
                    open.removeSubrange(index...)
                }
            } else if !rawTextElements.contains(name), !voidElements.contains(name) {
                var style: [UInt8]?
                var hiddenAttribute = false
                eachAttribute(html[attributes]) { attribute, value in
                    if attribute == "style" {
                        if style == nil {
                            style = decodeEntities(value ?? [])
                        }
                    } else if attribute == "hidden" {
                        hiddenAttribute = true
                    }
                }
                let concealed = hides(style: style.map { String(decoding: $0, as: UTF8.self) }, hidden: hiddenAttribute)
                open.append(OpenElement(name: name, hidden: concealed, start: start))
            }
        }
        hidden.sort(by: <)
        var kept: [UInt8] = []
        kept.reserveCapacity(html.count)
        var from = 0
        for (start, end) in hidden {
            if start >= from {
                kept += html[from..<start]
            }
            from = max(from, end)
        }
        kept += html[from...]
        return kept
    }

    private enum Markup {
        case tag(closing: Bool, name: String, attributes: Range<Int>)
        case skipped
        case lessThan
    }

    private static func markup(_ html: [UInt8], at: Int) -> (Markup, Int) {
        let rest = html[at...]
        if rest.starts(with: "<!--".utf8) {
            return (.skipped, find("-->", in: html, from: at + 4).map { $0 + 3 } ?? html.count)
        }
        if rest.starts(with: "<!".utf8) || rest.starts(with: "<?".utf8) {
            return (.skipped, html[at...].firstIndex(of: UInt8(ascii: ">")).map { $0 + 1 } ?? html.count)
        }
        guard isTagStart(html, at) else {
            return (.lessThan, at + 1)
        }
        let closing = html[at + 1] == UInt8(ascii: "/")
        let nameStart = at + 1 + (closing ? 1 : 0)
        let nameEnd = html[nameStart...].firstIndex { !isAlphanumericByte($0) } ?? html.count
        let end = tagEnd(html, from: nameEnd)
        let name = String(decoding: html[nameStart..<nameEnd].map(lowerByte), as: UTF8.self)
        var next = min(end + 1, html.count)
        if !closing, rawTextElements.contains(name) {
            next = closingTag(html, from: next, name: name)
        }
        return (.tag(closing: closing, name: name, attributes: nameEnd..<end), next)
    }

    private static func find(_ needle: String, in bytes: [UInt8], from: Int) -> Int? {
        let needle = Array(needle.utf8)
        guard from <= bytes.count, bytes.count - from >= needle.count else { return nil }
        return (from...(bytes.count - needle.count)).first { bytes[$0..<($0 + needle.count)].elementsEqual(needle) }
    }

    private static func isTagStart(_ html: [UInt8], _ at: Int) -> Bool {
        guard at + 1 < html.count else { return false }
        if isAlphabetic(html[at + 1]) {
            return true
        }
        return html[at + 1] == UInt8(ascii: "/") && at + 2 < html.count && isAlphabetic(html[at + 2])
    }

    private static func tagEnd(_ html: [UInt8], from: Int) -> Int {
        var quote: UInt8?
        var previous = UInt8(ascii: " ")
        for at in from..<html.count {
            let byte = html[at]
            if let open = quote {
                if byte == open {
                    quote = nil
                }
            } else if byte == UInt8(ascii: ">") {
                return at
            } else if byte == UInt8(ascii: "'") || byte == UInt8(ascii: "\""), previous == UInt8(ascii: "=") {
                quote = byte
            }
            if quote == nil, !isSpace(byte) {
                previous = byte
            }
        }
        return html.count
    }

    private static func closingTag(_ html: [UInt8], from: Int, name: String) -> Int {
        let needle = Array("</\(name)".utf8)
        guard from <= html.count, html.count - from >= needle.count else { return html.count }
        return (from...(html.count - needle.count)).first { start in
            zip(html[start..<(start + needle.count)], needle).allSatisfy { lowerByte($0) == lowerByte($1) }
        } ?? html.count
    }

    private static func attributeAddresses(_ attributes: ArraySlice<UInt8>) -> [[UInt8]] {
        var addresses: [[UInt8]] = []
        eachAttribute(attributes) { name, value in
            guard name == "href" || name == "src" else { return }
            let value = decodeEntities(value ?? [])
            if startsAddress(value[...]) {
                addresses.append(value)
            }
        }
        return addresses
    }

    private static func eachAttribute(_ attributes: ArraySlice<UInt8>, _ each: (String, ArraySlice<UInt8>?) -> Void) {
        let bytes = Array(attributes)
        var at = 0
        while at < bytes.count {
            while at < bytes.count, isSpace(bytes[at]) || bytes[at] == UInt8(ascii: "/") {
                at += 1
            }
            let nameStart = at
            while at < bytes.count, bytes[at] != UInt8(ascii: "="), bytes[at] != UInt8(ascii: "/"), !isSpace(bytes[at]) {
                at += 1
            }
            let name = String(decoding: bytes[nameStart..<at].map(lowerByte), as: UTF8.self)
            while at < bytes.count, isSpace(bytes[at]) {
                at += 1
            }
            guard at < bytes.count, bytes[at] == UInt8(ascii: "=") else {
                if !name.isEmpty {
                    each(name, nil)
                }
                continue
            }
            at += 1
            while at < bytes.count, isSpace(bytes[at]) {
                at += 1
            }
            let start: Int
            let end: Int
            if at < bytes.count, bytes[at] == UInt8(ascii: "'") || bytes[at] == UInt8(ascii: "\"") {
                let quote = bytes[at]
                start = at + 1
                end = bytes[start...].firstIndex(of: quote) ?? bytes.count
                at = min(end + 1, bytes.count)
            } else {
                start = at
                while at < bytes.count, !isSpace(bytes[at]) {
                    at += 1
                }
                end = at
            }
            each(name, bytes[start..<end])
        }
    }

    private static func decodeEntities(_ text: ArraySlice<UInt8>) -> [UInt8] {
        var decoded: [UInt8] = []
        var rest = text
        while let ampersand = rest.firstIndex(of: UInt8(ascii: "&")) {
            decoded += rest[..<ampersand]
            rest = rest[(ampersand + 1)...]
            let bodyEnd = rest.firstIndex { !(isAlphanumericByte($0) || $0 == UInt8(ascii: "#")) } ?? rest.endIndex
            if bodyEnd < rest.endIndex, rest[bodyEnd] == UInt8(ascii: ";"), let character = entity(rest[..<bodyEnd]) {
                decoded += Array(String(Character(character)).utf8)
                rest = rest[(bodyEnd + 1)...]
            } else {
                decoded.append(UInt8(ascii: "&"))
            }
        }
        decoded += rest
        return decoded
    }

    private static func entity(_ body: ArraySlice<UInt8>) -> Unicode.Scalar? {
        guard body.first == UInt8(ascii: "#") else {
            return entities[String(decoding: body, as: UTF8.self)]
        }
        var digits = body.dropFirst()
        var radix: UInt32 = 10
        if let first = digits.first, first == UInt8(ascii: "x") || first == UInt8(ascii: "X") {
            digits = digits.dropFirst()
            radix = 16
        }
        guard !digits.isEmpty else { return nil }
        var code: UInt32 = 0
        var overflow = false
        for byte in digits {
            let value: UInt32
            switch byte {
            case 0x30...0x39: value = UInt32(byte - 0x30)
            case 0x41...0x46: value = UInt32(byte - 0x41 + 10)
            case 0x61...0x66: value = UInt32(byte - 0x61 + 10)
            default: return nil
            }
            guard value < radix else { return nil }
            if !overflow {
                code = code * radix + value
                overflow = code > 0x10FFFF
            }
        }
        guard !overflow, code != 0 else { return "\u{FFFD}" }
        return Unicode.Scalar(code) ?? "\u{FFFD}"
    }

    private static let entities: [String: Unicode.Scalar] = {
        var table: [String: Unicode.Scalar] = [:]
        for line in GeneratedTables.junkEntities.split(separator: "\n") {
            let fields = line.split(separator: " ")
            table[String(fields[0])] = hexScalar(fields[1])
        }
        return table
    }()
}
