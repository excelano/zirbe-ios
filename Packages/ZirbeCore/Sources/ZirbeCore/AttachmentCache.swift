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

    private static func fileURL(messageID: String, filename: String, mimeType: String) throws -> URL {
        let key = Data("\(messageID)\n\(filename)".utf8)
        let folder = SHA256.hash(data: key).map { String(format: "%02x", $0) }.joined()
        return try directory()
            .appendingPathComponent(folder, isDirectory: true)
            .appendingPathComponent(writtenName(filename: filename, mimeType: mimeType))
    }

    public static func data(messageID: String, filename: String, mimeType: String) -> Data? {
        guard let url = try? fileURL(messageID: messageID, filename: filename, mimeType: mimeType) else { return nil }
        return try? Data(contentsOf: url)
    }

    public static func removeAll() {
        guard let directory = try? directory() else { return }
        try? FileManager.default.removeItem(at: directory)
    }

    @discardableResult
    public static func save(_ data: Data, messageID: String, filename: String, mimeType: String) -> URL? {
        guard let url = try? fileURL(messageID: messageID, filename: filename, mimeType: mimeType) else { return nil }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }
}
