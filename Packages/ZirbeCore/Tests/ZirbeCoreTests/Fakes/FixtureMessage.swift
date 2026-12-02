// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import Foundation
import XCTest
import ZirbeMail

enum FixtureMessage {
    static func load(_ name: String) throws -> (envelope: MailEnvelope, body: MessageBody) {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "eml", subdirectory: "Fixtures/Invitations"))
        let message = Part(try String(contentsOf: url, encoding: .utf8))
        let leaves = message.leaves
        let calendar = (leaves.first { $0.type == "text/calendar" } ?? leaves.first { $0.type == "application/ics" })?.decoded
        let envelope = MailEnvelope(
            subject: message.header("subject"),
            from: message.header("from"),
            to: message.header("to").map { [$0] } ?? [],
            date: message.header("date").flatMap(date),
            messageID: message.header("message-id"),
            inReplyTo: message.header("in-reply-to"),
            references: message.header("references")?.split(whereSeparator: \.isWhitespace).map(String.init) ?? [],
            parts: calendar.map { [EnvelopePart(mimeType: "text/calendar", calendar: $0)] } ?? []
        )
        return (envelope, MessageBody(text: "", hasHTML: false, calendar: calendar))
    }

    private static func date(_ text: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE, d MMM yyyy HH:mm:ss Z"
        let trimmed = text.components(separatedBy: " (").first ?? text
        return formatter.date(from: trimmed.trimmingCharacters(in: .whitespaces))
    }

    private struct Part {
        let headers: [(name: String, value: String)]
        let lines: [String]

        init(_ text: String) {
            self.init(lines: text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n"))
        }

        init(lines: [String]) {
            let blank = lines.firstIndex(of: "") ?? lines.endIndex
            var headers: [(name: String, value: String)] = []
            for line in lines[..<blank] {
                if let first = line.first, first == " " || first == "\t", !headers.isEmpty {
                    headers[headers.count - 1].value += " " + line.trimmingCharacters(in: .whitespaces)
                } else if let colon = line.firstIndex(of: ":") {
                    headers.append((line[..<colon].lowercased(), line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)))
                }
            }
            self.headers = headers
            self.lines = blank < lines.endIndex ? Array(lines[lines.index(after: blank)...]) : []
        }

        func header(_ name: String) -> String? {
            headers.first { $0.name == name }?.value.trimmingCharacters(in: .whitespaces)
        }

        var type: String {
            (header("content-type") ?? "text/plain").split(separator: ";").first.map {
                $0.trimmingCharacters(in: .whitespaces).lowercased()
            } ?? "text/plain"
        }

        var leaves: [Part] {
            guard type.hasPrefix("multipart/"), let boundary else { return [self] }
            var parts: [[String]] = []
            var current: [String]?
            for line in lines {
                if line.hasPrefix("--\(boundary)") {
                    if let current { parts.append(current) }
                    current = line.hasPrefix("--\(boundary)--") ? nil : []
                } else {
                    current?.append(line)
                }
            }
            return parts.flatMap { Part(lines: $0).leaves }
        }

        private var boundary: String? {
            guard let contentType = header("content-type"),
                  let range = contentType.range(of: "boundary=", options: .caseInsensitive) else { return nil }
            let value = contentType[range.upperBound...].split(separator: ";").first ?? ""
            return value.trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
        }

        var decoded: String? {
            if header("content-transfer-encoding")?.lowercased() == "base64" {
                return Data(base64Encoded: lines.joined(), options: .ignoreUnknownCharacters)
                    .flatMap { String(data: $0, encoding: .utf8) }
            }
            return lines.joined(separator: "\r\n")
        }
    }
}
