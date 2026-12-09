// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import Foundation
import Observation
import ZirbeTrust

@MainActor
@Observable
public final class AttachmentVerdicts {
    struct Key: Hashable {
        let account: String
        let held: String
        let index: Int
    }

    private var raised: [Key: AttachmentVerdict] = [:]

    public init() {}

    static func key(account: String, message: Message, index: Int) -> Key {
        let held: String
        if let uid = message.uid, uid != 0 {
            held = "uid \(uid) \(message.mailboxName ?? "")"
        } else if let id = message.messageID, !id.isEmpty {
            held = "id \(id)"
        } else {
            held = "unsynced \(message.date?.timeIntervalSince1970 ?? 0) \(message.subject ?? "")"
        }
        return Key(account: account, held: held, index: index)
    }

    public func verdict(account: String, message: Message, index: Int) -> AttachmentVerdict {
        if let found = raised[Self.key(account: account, message: message, index: index)] {
            return found
        }
        guard message.attachments.indices.contains(index) else { return Attachments.byName("", mime: "") }
        let attachment = message.attachments[index]
        return Attachments.byName(attachment.judgedName, mime: attachment.mimeType)
    }

    public func judged(_ data: Data, account: String, message: Message, index: Int) async -> AttachmentVerdict {
        guard message.attachments.indices.contains(index) else {
            return verdict(account: account, message: message, index: index)
        }
        let attachment = message.attachments[index]
        let name = attachment.judgedName
        let mime = attachment.mimeType
        let found = await Task.detached(priority: .userInitiated) {
            Attachments.byBytes(name, mime: mime, bytes: Array(data))
        }.value
        let latest = verdict(account: account, message: message, index: index)
        guard found.group >= latest.group else { return latest }
        if found.group > latest.group {
            raised[Self.key(account: account, message: message, index: index)] = found
        }
        return found
    }
}

extension MessageAttachment {
    public var judgedName: String {
        AttachmentCache.judgedName(filename: filename, mimeType: mimeType)
    }

    public func warning(_ verdict: AttachmentVerdict) -> [String] {
        [verdict.text] + (Attachments.hiddenType(filename).map { [$0] } ?? [])
    }
}
