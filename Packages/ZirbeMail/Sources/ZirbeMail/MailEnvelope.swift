// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)
//
// Zirbe-owned value types for the mail layer. These deliberately do not expose
// any SwiftMail type, so the engine behind ZirbeMail can be replaced without
// touching the rest of the app.

import Foundation

/// Where and how to reach a mail server.
public struct MailServerConfig: Sendable, Hashable {
    public var host: String
    public var port: Int

    public init(host: String, port: Int = 993) {
        self.host = host
        self.port = port
    }
}

/// A snapshot of a mailbox used to reconcile the local cache against the server:
/// its UID-validity (a generation marker the server bumps when it renumbers) and
/// the full set of UIDs it currently holds. A cached message whose UID is absent
/// here was deleted on the server and should be pruned locally.
public struct MailboxState: Sendable, Hashable {
    /// The server's UIDVALIDITY for the mailbox. When this changes, every UID the
    /// server ever issued is invalidated and the whole cache must be rebuilt.
    public var uidValidity: UInt32
    /// Every UID the mailbox holds right now.
    public var uids: Set<UInt32>

    public init(uidValidity: UInt32, uids: Set<UInt32>) {
        self.uidValidity = uidValidity
        self.uids = uids
    }
}

/// One user-facing attachment, resolved for display and on-demand opening: the
/// name to show, the MIME type the UI picks an icon from, and the MIME part
/// identifier the bytes are fetched by. The bytes themselves are not carried
/// here; this is the metadata extracted from the message's MIME structure during
/// the body fetch, and the `partID` lets the byte fetch target the right part
/// when the chip is tapped. "User-facing" means the cid join already dropped the
/// inline parts the body references (signature logos, embedded images), so only
/// real attachments remain.
public struct AttachmentInfo: Sendable, Hashable {
    public var filename: String
    public var mimeType: String
    /// The IMAP body section of this part (e.g. "2" or "3.1"), so its bytes can
    /// be fetched on demand. Stable for the message's lifetime on the server.
    public var partID: String

    public init(filename: String, mimeType: String, partID: String) {
        self.filename = filename
        self.mimeType = mimeType
        self.partID = partID
    }
}

/// A fetched message body: the readable text the bubble shows, whether the
/// message also carries an HTML alternative, and its user-facing attachments.
/// `hasHTML` is what gates the Web View control, so it is recorded even when the
/// plain text won as the display body, because the richer HTML is still there to
/// open on demand. The attachments come free with the same fetch (read off the
/// MIME structure, no extra round trip).
public struct MessageBody: Sendable, Hashable {
    public var text: String
    public var hasHTML: Bool
    public var attachments: [AttachmentInfo]
    /// The message's `text/calendar` part, verbatim, when it carries one: a
    /// meeting invitation, update, cancellation, or an attendee's answer. The
    /// domain layer parses it; this layer only fetches. A message with only
    /// this part has an empty `text`.
    public var calendar: String?
    /// The message's `text/html` body parts, decoded and joined whole; nil when
    /// it has none.
    public var html: String?

    public init(text: String, hasHTML: Bool, attachments: [AttachmentInfo] = [], calendar: String? = nil, html: String? = nil) {
        self.text = text
        self.hasHTML = hasHTML
        self.attachments = attachments
        self.calendar = calendar
        self.html = html
    }
}

/// One MIME leaf of a message, as its body structure declares it.
public struct EnvelopePart: Sendable, Hashable {
    /// The base type, lowercased, without parameters.
    public var mimeType: String
    public var filename: String?
    /// The `Content-Disposition` type, lowercased.
    public var disposition: String?
    public var contentID: String?
    /// The part's size in octets after transfer decoding.
    public var size: Int?
    /// The text of a `text/calendar` part, filled by the engine.
    public var calendar: String?

    public init(
        mimeType: String,
        filename: String? = nil,
        disposition: String? = nil,
        contentID: String? = nil,
        size: Int? = nil,
        calendar: String? = nil
    ) {
        self.mimeType = mimeType
        self.filename = filename
        self.disposition = disposition
        self.contentID = contentID
        self.size = size
        self.calendar = calendar
    }
}

/// The text a junk filter reads from a message: its first text part, decoded
/// and cut to `MailEngine.filterTextCap` bytes, and whether that part is HTML.
public struct FilterPart: Sendable, Hashable {
    public var text: String
    public var html: Bool
    /// The message's `text/html` body parts, decoded and joined whole, when the
    /// fetch was asked for them and the message has some.
    public var wholeHTML: String?

    public init(text: String, html: Bool, wholeHTML: String? = nil) {
        self.text = text
        self.html = html
        self.wholeHTML = wholeHTML
    }
}

/// A message's envelope, including the RFC 5322 threading headers that decide
/// which conversation a message belongs to. `from`/`to` are raw header strings
/// for now; parsing into participants belongs to the domain layer.
public struct MailEnvelope: Sendable, Hashable, Identifiable {
    public var sequenceNumber: UInt32?
    public var uid: UInt32?
    public var subject: String?
    public var from: String?
    /// `Reply-To`: where the sender asks replies to go, raw like `to`.
    public var replyTo: [String]
    public var to: [String]
    public var cc: [String]
    public var date: Date?
    /// The server's arrival time for the message (its INTERNALDATE).
    public var arrived: Date?
    /// The message's own `Message-ID`.
    public var messageID: String?
    /// `In-Reply-To`: the single message this one answers.
    public var inReplyTo: String?
    /// `References`: the full ancestry chain of the thread.
    public var references: [String]
    public var flags: [String]
    /// The `X-Zirbe-Reaction` header value when present: this message reacts to
    /// the one named by `inReplyTo`, with this emoji. Nil for ordinary mail
    /// (including reactions from clients that don't set the header). Read off the
    /// full header block the fetch already pulls, so it needs no extra round trip.
    public var reaction: String?
    /// The message's MIME leaves, in body-structure order.
    public var parts: [EnvelopePart]
    /// The root `Content-Type` header value, lowercased, parameters kept.
    public var contentType: String?
    /// `Precedence`, trimmed and lowercased.
    public var precedence: String?
    /// `Auto-Submitted`, trimmed and lowercased.
    public var autoSubmitted: String?
    /// The mailing list from `List-Id`: its lowercased identifier and its name
    /// (the identifier when the header has no phrase). Nil for other mail.
    public var listID: String?
    public var listName: String?
    /// The list's posting address from a `mailto:` in `List-Post`, lowercased.
    public var listPost: String?
    /// The links in `List-Unsubscribe` (RFC 2369), in the order given.
    public var unsubscribe: [String]
    /// Whether the message has a `List-Id` or `List-Unsubscribe` header, in any form.
    public var listHeaders: Bool
    /// The spam headers the message arrived with (`X-Spam-Flag`, `X-Spam-Status`,
    /// `X-Spam-Score`, `X-Spam-Level`), keyed by lowercased name.
    public var spamHeaders: [String: String]
    /// The `Received` header values, topmost first.
    public var received: [String]

    /// Stable identity for SwiftUI lists: the UID when present, else the
    /// Message-ID, else the sequence number.
    public var id: String {
        if let uid { return "uid:\(uid)" }
        if let messageID { return "mid:\(messageID)" }
        return "seq:\(sequenceNumber.map(String.init) ?? "?")"
    }

    public init(
        sequenceNumber: UInt32? = nil,
        uid: UInt32? = nil,
        subject: String? = nil,
        from: String? = nil,
        replyTo: [String] = [],
        to: [String] = [],
        cc: [String] = [],
        date: Date? = nil,
        arrived: Date? = nil,
        messageID: String? = nil,
        inReplyTo: String? = nil,
        references: [String] = [],
        flags: [String] = [],
        reaction: String? = nil,
        parts: [EnvelopePart] = [],
        contentType: String? = nil,
        precedence: String? = nil,
        autoSubmitted: String? = nil,
        listID: String? = nil,
        listName: String? = nil,
        listPost: String? = nil,
        unsubscribe: [String] = [],
        listHeaders: Bool = false,
        spamHeaders: [String: String] = [:],
        received: [String] = []
    ) {
        self.sequenceNumber = sequenceNumber
        self.uid = uid
        self.subject = subject
        self.from = from
        self.replyTo = replyTo
        self.to = to
        self.cc = cc
        self.date = date
        self.arrived = arrived
        self.messageID = messageID
        self.inReplyTo = inReplyTo
        self.references = references
        self.flags = flags
        self.reaction = reaction
        self.parts = parts
        self.contentType = contentType
        self.precedence = precedence
        self.autoSubmitted = autoSubmitted
        self.listID = listID
        self.listName = listName
        self.listPost = listPost
        self.unsubscribe = unsubscribe
        self.listHeaders = listHeaders
        self.spamHeaders = spamHeaders
        self.received = received
    }
}

extension MailEnvelope {
    /// The identifier and name a `List-Id` value carries: `"Hiking Club"
    /// <hiking.lists.example.org>` gives the bracketed identifier, lowercased,
    /// and the phrase before it, unquoted, or the identifier when there is none.
    static func listIdentity(_ value: String?) -> (id: String, name: String)? {
        guard let value,
              let open = value.lastIndex(of: "<"),
              let close = value[open...].firstIndex(of: ">")
        else { return nil }
        let id = value[value.index(after: open)..<close]
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard !id.isEmpty else { return nil }
        let phrase = value[..<open]
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            .trimmingCharacters(in: .whitespaces)
        return (id, phrase.isEmpty ? id : phrase)
    }

    /// The posting address in a `List-Post` value: the first bracketed `mailto:`,
    /// without any query, lowercased. `List-Post: NO` and web-only lists give nil.
    static func listPostAddress(_ value: String?) -> String? {
        for link in bracketedLinks(value) where link.lowercased().hasPrefix("mailto:") {
            let address = link.dropFirst("mailto:".count)
                .split(separator: "?", maxSplits: 1).first.map(String.init)?
                .removingPercentEncoding?
                .lowercased()
            if let address, address.contains("@") { return address }
        }
        return nil
    }

    /// The links an RFC 2369 header lists, each in angle brackets, folding
    /// whitespace removed.
    static func bracketedLinks(_ value: String?) -> [String] {
        guard let value else { return [] }
        return value.split(separator: "<", omittingEmptySubsequences: false).dropFirst().compactMap { piece in
            guard let end = piece.firstIndex(of: ">") else { return nil }
            let link = piece[..<end].filter { !$0.isWhitespace }
            return link.isEmpty ? nil : String(link)
        }
    }
}

