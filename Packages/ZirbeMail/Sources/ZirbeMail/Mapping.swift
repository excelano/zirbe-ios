// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)
//
// Maps SwiftMail's MessageInfo into Zirbe's MailEnvelope. The only file that
// imports SwiftMail's model types; keeping it isolated is what makes the
// engine swappable.

import SwiftMail

extension MailEnvelope {
    init(_ info: MessageInfo) {
        self.init(
            sequenceNumber: info.sequenceNumber.value,
            uid: info.uid?.value,
            subject: info.subject,
            from: info.from,
            replyTo: info.replyTo,
            to: info.to,
            cc: info.cc,
            // Some automated senders (E*TRADE's alerts) omit the Date header;
            // the server's arrival time keeps such mail in its place in the inbox.
            date: info.date ?? info.internalDate,
            arrived: info.internalDate,
            messageID: info.messageId?.description,
            inReplyTo: info.inReplyTo?.description,
            references: (info.references ?? []).map(\.description),
            flags: info.flags.map { String(describing: $0) },
            // Custom header keys arrive lowercased from the parser, so the
            // reaction marker is read by the lowercased name.
            reaction: info.additionalFields?[MailHeader.zirbeReaction.lowercased()],
            parts: info.parts.map(EnvelopePart.init),
            contentType: Self.headerValue(info.additionalFields?["content-type"]),
            precedence: Self.headerValue(info.additionalFields?["precedence"]),
            autoSubmitted: Self.headerValue(info.additionalFields?["auto-submitted"]),
            listID: Self.listIdentity(info.additionalFields?["list-id"])?.id,
            listName: Self.listIdentity(info.additionalFields?["list-id"])?.name,
            listPost: Self.listPostAddress(info.additionalFields?["list-post"]),
            unsubscribe: Self.bracketedLinks(info.additionalFields?["list-unsubscribe"]),
            listHeaders: info.additionalFields?["list-id"] != nil || info.additionalFields?["list-unsubscribe"] != nil,
            spamHeaders: Self.spamHeaders(info.additionalHeaderFields ?? []),
            received: (info.additionalHeaderFields ?? []).filter { $0.name == "received" }.map(\.value)
        )
    }
}

extension MailEnvelope {
    static let spamHeaderNames: Set<String> = ["x-spam-flag", "x-spam-status", "x-spam-score", "x-spam-level"]

    static func spamHeaders(_ fields: [HeaderField]) -> [String: String] {
        var found: [String: String] = [:]
        for field in fields where spamHeaderNames.contains(field.name) && found[field.name] == nil {
            found[field.name] = field.value
        }
        return found
    }

    static func headerValue(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.isEmpty ? nil : trimmed
    }
}

extension EnvelopePart {
    init(_ part: MessagePart) {
        let base = part.contentType.split(separator: ";", maxSplits: 1).first ?? ""
        self.init(
            mimeType: base.trimmingCharacters(in: .whitespaces).lowercased(),
            filename: part.filename,
            disposition: part.disposition?.lowercased(),
            contentID: part.contentId,
            size: part.size.map { Self.decodedSize($0, encoding: part.encoding) }
        )
    }

    /// A base64 part's body-structure size counts encoded octets, 78 per line
    /// including its CRLF; the decoded size is three quarters of the characters.
    static func decodedSize(_ size: Int, encoding: String?) -> Int {
        guard encoding?.lowercased() == "base64" else { return size }
        return (size - size / 78 * 2) * 3 / 4
    }
}

extension MailboxInfo {
    init(_ info: Mailbox.Info) {
        self.init(
            name: info.name,
            specialUse: MailboxSpecialUse(info),
            isSelectable: info.isSelectable,
            hierarchyDelimiter: info.hierarchyDelimiter
        )
    }
}

extension MailboxSpecialUse {
    /// Resolve a folder's role from its RFC 6154 special-use attributes. A folder
    /// literally named INBOX is the inbox even when the server omits the `\Inbox`
    /// attribute (many do); the rest come straight from the advertised flags.
    /// `nil` for an ordinary user folder.
    init?(_ info: Mailbox.Info) {
        if info.name.uppercased() == "INBOX" || info.attributes.contains(.inbox) {
            self = .inbox
        } else if info.attributes.contains(.sent) {
            self = .sent
        } else if info.attributes.contains(.drafts) {
            self = .drafts
        } else if info.attributes.contains(.trash) {
            self = .trash
        } else if info.attributes.contains(.archive) {
            self = .archive
        } else if info.attributes.contains(.junk) {
            self = .junk
        } else {
            return nil
        }
    }
}
