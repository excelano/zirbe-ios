// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import Foundation
import Klartext

public struct ImageCodes: Equatable, Sendable {
    public let source: String
    public let links: [String]

    public init(source: String, links: [String]) {
        self.source = source
        self.links = links
    }
}

enum PageImages {
    private static let imageSource = try? NSRegularExpression(
        pattern: #"<img\b[^>]*?[\s/]src\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+))"#,
        options: [.caseInsensitive]
    )

    static func sources(in html: String) -> [String] {
        guard let imageSource else { return [] }
        var found: [String] = []
        for match in imageSource.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
            let value = (1...3).lazy.compactMap { Range(match.range(at: $0), in: html) }.first.map { String(html[$0]) }
            guard let source = value.map(decoded)?.trimmingCharacters(in: .whitespacesAndNewlines), !source.isEmpty,
                  !found.contains(source) else { continue }
            found.append(source)
        }
        return found
    }

    static func data(for source: String, inlineImages: [InlineImage]) -> Data? {
        let lowered = source.lowercased()
        if lowered.hasPrefix("cid:") {
            let token = String(source.dropFirst(4))
            let wanted = Klartext.normalizeContentID(token.removingPercentEncoding ?? token)
            return inlineImages.first { Klartext.normalizeContentID($0.contentID) == wanted }?.data
        }
        guard lowered.hasPrefix("data:"), let comma = source.firstIndex(of: ",") else { return nil }
        let meta = source[source.index(source.startIndex, offsetBy: 5)..<comma]
        let payload = percentDecoded(source[source.index(after: comma)...])
        guard meta.lowercased().hasSuffix(";base64") else { return payload }
        return Data(base64Encoded: payload, options: .ignoreUnknownCharacters)
    }

    private static let named: [String: String] = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'"]

    private static func decoded(_ value: String) -> String {
        guard value.contains("&") else { return value }
        var result = ""
        var rest = value[...]
        while let ampersand = rest.firstIndex(of: "&") {
            result += rest[..<ampersand]
            let after = rest[rest.index(after: ampersand)...]
            guard let semicolon = after.prefix(10).firstIndex(of: ";"),
                  let character = entity(String(after[..<semicolon])) else {
                result += "&"
                rest = after
                continue
            }
            result += character
            rest = after[after.index(after: semicolon)...]
        }
        return result + rest
    }

    private static func entity(_ name: String) -> String? {
        if let character = named[name] { return character }
        guard name.hasPrefix("#") else { return nil }
        let digits = name.dropFirst()
        let hex = digits.first == "x" || digits.first == "X"
        guard let value = UInt32(hex ? String(digits.dropFirst()) : String(digits), radix: hex ? 16 : 10),
              let scalar = Unicode.Scalar(value) else { return nil }
        return String(Character(scalar))
    }

    private static func percentDecoded(_ text: Substring) -> Data {
        let bytes = Array(text.utf8)
        var decoded = Data(capacity: bytes.count)
        var index = 0
        while index < bytes.count {
            if bytes[index] == UInt8(ascii: "%"), index + 2 < bytes.count,
               let high = hex(bytes[index + 1]), let low = hex(bytes[index + 2]) {
                decoded.append(high << 4 | low)
                index += 3
            } else {
                decoded.append(bytes[index])
                index += 1
            }
        }
        return decoded
    }

    private static func hex(_ byte: UInt8) -> UInt8? {
        switch byte {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): byte - UInt8(ascii: "0")
        case UInt8(ascii: "a")...UInt8(ascii: "f"): byte - UInt8(ascii: "a") + 10
        case UInt8(ascii: "A")...UInt8(ascii: "F"): byte - UInt8(ascii: "A") + 10
        default: nil
        }
    }
}
