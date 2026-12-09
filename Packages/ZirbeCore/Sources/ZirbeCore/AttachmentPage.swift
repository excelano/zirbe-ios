// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import Foundation
import ZirbeTrust

public enum AttachmentPage {
    public static func opensOnDesktopOnly(_ name: String) -> Bool {
        ["mht", "mhtml"].contains(Attachments.realExtension(name))
    }

    public static func html(name: String, data: Data) -> String {
        if ["svg", "svgz"].contains(Attachments.realExtension(name)) {
            return "<img src=\"data:image/svg+xml;base64,\(data.base64EncodedString())\">"
        }
        if let charset = declaredCharset(data) {
            let encoding = CFStringConvertIANACharSetNameToEncoding(charset as CFString)
            if encoding != kCFStringEncodingInvalidId,
               let decoded = String(data: data, encoding: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(encoding))) {
                return decoded
            }
        }
        return String(decoding: data, as: UTF8.self)
    }

    private static func declaredCharset(_ data: Data) -> String? {
        let head = String(decoding: data.prefix(1024), as: UTF8.self).lowercased()
        for meta in head.components(separatedBy: "<meta").dropFirst() {
            let tag = meta.prefix { $0 != ">" }
            guard let start = tag.range(of: "charset=") else { continue }
            let value = tag[start.upperBound...].drop { "\"' ".contains($0) }
            let charset = value.prefix { !"\"'; /".contains($0) }
            if !charset.isEmpty {
                return String(charset)
            }
        }
        return nil
    }
}
