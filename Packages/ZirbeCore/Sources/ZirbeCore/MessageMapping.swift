// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)
//
// Maps a ZirbeMail MailEnvelope into a domain Message. The one place ZirbeCore
// touches the mail layer's types, so the rest of the core is independent of how
// mail is fetched.

import ZirbeMail

extension Message {
    /// Build a domain message from a fetched envelope, parsing the raw address
    /// strings into participants and normalizing the flags.
    public init(_ envelope: MailEnvelope, in mailbox: String) {
        self.init(
            messageID: envelope.messageID,
            uid: envelope.uid,
            inReplyTo: envelope.inReplyTo,
            references: envelope.references,
            subject: envelope.subject,
            from: AddressParser.parseList(envelope.from).first,
            replyTo: envelope.replyTo.flatMap(AddressParser.parseList),
            to: envelope.to.flatMap(AddressParser.parseList),
            cc: envelope.cc.flatMap(AddressParser.parseList),
            date: envelope.date,
            flags: Set(envelope.flags.map(Flag.init(imap:))),
            reaction: envelope.reaction,
            invite: envelope.parts.lazy.compactMap(\.calendar).first.flatMap { InviteParser.parse(iCalendar: $0) },
            media: MessageMedia(mimeTypes: envelope.parts.map(\.mimeType)),
            mailingList: envelope.listID.map {
                MailingList(id: $0, name: envelope.listName ?? $0, post: envelope.listPost)
            },
            unsubscribe: envelope.unsubscribe,
            isListMail: envelope.listHeaders,
            kinds: MessageKind.classify(MessageKind.facts(of: envelope)),
            mailboxName: mailbox
        )
    }
}

extension MessageAttachment {
    /// Build a domain attachment from the mail layer's resolved transport value.
    init(_ info: AttachmentInfo) {
        self.init(filename: info.filename, mimeType: info.mimeType, partID: info.partID)
    }
}
