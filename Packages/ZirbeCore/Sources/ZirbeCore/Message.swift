// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)
//
// A single email, the domain layer's parsed view of one message. Carries the
// RFC 5322 threading headers the JWZ pass needs, plus the fields the UI shows.

import Foundation
import ZirbeTrust

/// The delivery state of a locally-composed message. Every received or
/// server-synced message is `.sent` (the default), since the server holding it
/// is proof it was delivered. Only a message Zirbe itself composed can be
/// `.failed`: the SMTP send threw, so it sits in the conversation as an
/// undelivered bubble the user can retry. There is no `.sending` case — a reply
/// bubble appears once the send resolves, sent or failed, with the reply bar's
/// own spinner covering the wait.
public enum SendState: String, Sendable, Codable {
    case sent
    case failed
}

/// One message in a conversation. Built from a `MailEnvelope` (see the
/// `MailEnvelope` initializer in MessageMapping); the threading headers decide
/// which `Thread` it lands in, the rest is for display.
public struct Message: Sendable, Hashable, Identifiable {
    /// The message's own `Message-ID`. Absent on messages that arrived without
    /// one (rare, but it happens); identity then falls back to the UID.
    public var messageID: String?
    /// The server UID within its mailbox, when known.
    public var uid: UInt32?
    /// `In-Reply-To`: the single message this one answers.
    public var inReplyTo: String?
    /// `References`: the thread's ancestry chain, oldest first.
    public var references: [String]
    public var subject: String?
    public var from: Participant?
    /// `Reply-To`: where the sender asks replies to go, in place of `from`.
    public var replyTo: [Participant]
    public var to: [Participant]
    public var cc: [Participant]
    public var date: Date?
    public var flags: Set<Flag>
    /// The message's readable text body, when it has been fetched. Nil until the
    /// conversation is opened; bodies load lazily and are then cached in the
    /// store, so this is populated for messages in a conversation the user has
    /// viewed and nil for inbox rows that have only been synced as headers.
    public var bodyText: String?
    /// Whether the message carries an HTML alternative, so the UI can offer the
    /// Web View. Set when the body is fetched; false for header-only rows and for
    /// plain-text-only mail.
    public var hasHTML: Bool
    /// The message's user-facing attachments, for the chips under the bubble.
    /// Read off the MIME structure when the body is fetched and cached alongside
    /// it, so empty for header-only rows and for mail with no real attachments.
    public var attachments: [MessageAttachment]
    /// Delivery state. `.sent` for everything received or synced (the default);
    /// `.failed` only on a locally-composed message whose SMTP send threw, so the
    /// bubble can show "Not Delivered" with a retry.
    public var sendState: SendState
    /// When set, this message is a reaction (tapback) rather than a chat message:
    /// it carries this emoji and reacts to the message named by `inReplyTo`. A
    /// reaction is filtered out of the bubble stream and shown as a badge on its
    /// target instead. Nil for every ordinary message. Set from the
    /// `X-Zirbe-Reaction` header inbound, and on the local copy of one Zirbe sends.
    public var reaction: String?
    public var invite: Invite?
    public var transcript: String?
    public var media: MessageMedia
    /// The mailing list this message came through, when it carries a `List-Id`.
    public var mailingList: MailingList?
    /// The links in the message's `List-Unsubscribe` header, in the order given.
    public var unsubscribe: [String]
    /// Whether the message has a `List-Id` or `List-Unsubscribe` header, in any form.
    public var isListMail: Bool
    /// The kinds the message's structure classifies it as; empty for a message
    /// that did not come from a synced envelope.
    public var kinds: Set<MessageKind>
    /// Whether the message's HTML body is laid out as designed mail; false until
    /// that body is read.
    public var designed: Bool
    public var mailboxName: String?
    /// Whether a copy of the message is held in the account's Sent folder.
    public var inSent: Bool
    /// Whether the message is filed in the account's Drafts folder.
    public var inDrafts: Bool
    /// The tokens the junk filter reads, empty until the message's text part is
    /// fetched.
    public var junkTokens: [String]
    /// When the server received the message (its INTERNALDATE).
    public var arrived: Date?
    /// Whether the account's server received the message from a sender signed
    /// in to it, from its `Received` headers; nil when they do not say.
    public var receipt: Receipt?

    public init(
        messageID: String? = nil,
        uid: UInt32? = nil,
        inReplyTo: String? = nil,
        references: [String] = [],
        subject: String? = nil,
        from: Participant? = nil,
        replyTo: [Participant] = [],
        to: [Participant] = [],
        cc: [Participant] = [],
        date: Date? = nil,
        flags: Set<Flag> = [],
        bodyText: String? = nil,
        hasHTML: Bool = false,
        attachments: [MessageAttachment] = [],
        sendState: SendState = .sent,
        reaction: String? = nil,
        invite: Invite? = nil,
        transcript: String? = nil,
        media: MessageMedia? = nil,
        mailingList: MailingList? = nil,
        unsubscribe: [String] = [],
        isListMail: Bool = false,
        kinds: Set<MessageKind> = [],
        designed: Bool = false,
        mailboxName: String? = nil,
        inSent: Bool = false,
        inDrafts: Bool = false,
        junkTokens: [String] = [],
        arrived: Date? = nil,
        receipt: Receipt? = nil
    ) {
        self.messageID = messageID
        self.uid = uid
        self.inReplyTo = inReplyTo
        self.references = references
        self.subject = subject
        self.from = from
        self.replyTo = replyTo
        self.to = to
        self.cc = cc
        self.date = date
        self.flags = flags
        self.bodyText = bodyText
        self.hasHTML = hasHTML
        self.attachments = attachments
        self.sendState = sendState
        self.reaction = reaction
        self.invite = invite
        self.transcript = transcript
        self.media = media ?? MessageMedia(mimeTypes: attachments.map(\.mimeType))
        self.mailingList = mailingList
        self.unsubscribe = unsubscribe
        self.isListMail = isListMail
        self.kinds = kinds
        self.designed = designed
        self.mailboxName = mailboxName
        self.inSent = inSent
        self.inDrafts = inDrafts
        self.junkTokens = junkTokens
        self.receipt = receipt
        self.arrived = arrived
    }

    public var isInviteResponse: Bool { invite?.isAnswer ?? false }

    /// Whether the message is written text from a person: plain or formatted
    /// text that is neither designed mail nor list mail.
    public var isTextMessage: Bool {
        (kinds.contains(.plainText) || kinds.contains(.formattedText))
            && !designed && !isListMail && !kinds.contains(.newsletters)
    }

    /// The key the junk filter files this message under.
    public var junkKey: String {
        JunkFilter.messageKey(
            messageID: messageID,
            from: from?.address,
            unixSeconds: Int((date ?? arrived)?.timeIntervalSince1970 ?? 0),
            subject: subject?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        )
    }

    /// Whether this message is a reaction (tapback) rather than a chat message.
    public var isReaction: Bool { reaction != nil }

    /// Whether the message failed to send and is waiting to be retried.
    public var didFailToSend: Bool { sendState == .failed }

    /// Whether the message has been read.
    public var isSeen: Bool { flags.contains(.seen) }

    /// Whether the message is flagged (`\Flagged`), the lightweight triage marker.
    public var isFlagged: Bool { flags.contains(.flagged) }

    /// Stable identity for lists and storage: the Message-ID when present, then
    /// the folder and UID, since a UID is unique only within its folder, then a
    /// content-derived fallback for the rare header-less case.
    public var id: String {
        if let messageID, !messageID.isEmpty { return "mid:\(messageID)" }
        if let uid { return "uid:\(mailboxName ?? ""):\(uid)" }
        return "anon:\(subject ?? "")|\(date?.timeIntervalSince1970 ?? 0)|\(from?.address ?? "")"
    }
}

extension Sequence where Element == Message {
    func chronological(sentMailbox: String?) -> [Message] {
        sorted { lhs, rhs in
            switch (lhs.date, rhs.date) {
            case let (l?, r?) where l != r: return l < r
            case (nil, _?): return false
            case (_?, nil): return true
            default: return lhs.heldOrder(sentMailbox: sentMailbox) < rhs.heldOrder(sentMailbox: sentMailbox)
            }
        }
    }
}

extension Message {
    fileprivate func heldOrder(sentMailbox: String?) -> (Int, String, Int64, String) {
        Self.heldOrder(mailboxName: mailboxName, uid: uid.map(Int64.init), id: id, sentMailbox: sentMailbox)
    }

    static func heldOrder(mailboxName: String?, uid: Int64?, id: String, sentMailbox: String?) -> (Int, String, Int64, String) {
        let rank: Int
        switch mailboxName {
        case let name? where name.caseInsensitiveCompare("INBOX") == .orderedSame: rank = 0
        case let name? where name == sentMailbox: rank = 1
        case .some: rank = 2
        case nil: rank = 3
        }
        return (rank, mailboxName ?? "", uid ?? -1, id)
    }
}
