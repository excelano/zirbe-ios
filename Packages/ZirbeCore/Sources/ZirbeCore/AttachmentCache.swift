// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import Foundation
import CryptoKit
import UniformTypeIdentifiers
import ZirbeTrust

public enum AttachmentCache {
    private static func directory() throws -> URL {
        let base = try FileManager.default.url(
            for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )
        let directory = base.appendingPathComponent("ZirbeAttachments", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    public static func judgedName(filename: String, mimeType: String) -> String {
        guard Attachments.realExtension(filename) == nil,
              let found = UTType(mimeType: mimeType)?.preferredFilenameExtension else { return filename }
        return "\(filename).\(found)"
    }

    public static func writtenName(filename: String, mimeType: String) -> String {
        Attachments.diskName(judgedName(filename: filename, mimeType: mimeType))
    }

    public struct Entry: Sendable {
        public let accountID: String
        public let messageID: String
        public let index: Int
        public let filename: String
        public let mimeType: String

        public init(accountID: String, messageID: String, index: Int, filename: String, mimeType: String) {
            self.accountID = accountID
            self.messageID = messageID
            self.index = index
            self.filename = filename
            self.mimeType = mimeType
        }

        public init(accountID: String, message: Message, index: Int) {
            let attachment = message.attachments[index]
            self.init(accountID: accountID, messageID: message.id, index: index, filename: attachment.filename, mimeType: attachment.mimeType)
        }
    }

    private static func fileURL(_ entry: Entry) throws -> URL {
        let key = Data([entry.accountID, entry.messageID, String(entry.index), entry.filename].joined(separator: "\n").utf8)
        let folder = SHA256.hash(data: key).map { String(format: "%02x", $0) }.joined()
        return try directory()
            .appendingPathComponent(folder, isDirectory: true)
            .appendingPathComponent(writtenName(filename: entry.filename, mimeType: entry.mimeType))
    }

    public static func data(_ entry: Entry) -> Data? {
        guard let url = try? fileURL(entry) else { return nil }
        return try? Data(contentsOf: url)
    }

    public static func removeAll() {
        guard let directory = try? directory() else { return }
        try? FileManager.default.removeItem(at: directory)
    }

    @discardableResult
    public static func save(_ data: Data, as entry: Entry) -> URL? {
        guard let url = try? fileURL(entry) else { return nil }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }
}
