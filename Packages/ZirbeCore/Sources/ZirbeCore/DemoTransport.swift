// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)
//
// The transports a demo model runs on, so demo mode reaches no server. Sending,
// filing and every other change succeed without leaving the device; a read that
// would need the server throws, which leaves the seeded store as it is.

#if DEBUG
import Foundation
import ZirbeMail

struct DemoTransport: IMAPTransport, SMTPTransport {
    struct Offline: LocalizedError {
        var errorDescription: String? { "Demo mode does not connect to a mail server." }
    }

    func send(_ outgoing: OutgoingMessage, username: String, login: MailLogin) async throws {}

    func connect(username: String, login: MailLogin) async throws {}
    func fetchRecentEnvelopes(in mailbox: String, limit: Int, calendarsHeld: Set<UInt32>) async throws -> [MailEnvelope] { throw Offline() }
    func mailboxState(in mailbox: String) async throws -> MailboxState { throw Offline() }
    func uidValidity(in mailbox: String) async throws -> UInt32 { throw Offline() }
    func searchEnvelopes(in mailbox: String, text: String, limit: Int) async throws -> [MailEnvelope] { throw Offline() }
    func fetchEnvelopes(in mailbox: String, uids: [UInt32], calendarsHeld: Set<UInt32>) async throws -> [MailEnvelope] { throw Offline() }
    func searchMessageIDs(in mailbox: String, messageIDs: [String]) async throws -> [UInt32] { throw Offline() }
    func listMailboxes() async throws -> [MailboxInfo] { throw Offline() }
    func sentMailbox() async throws -> String { "Sent" }
    func fetchTextBodies(in mailbox: String, messages: [(id: String, uid: UInt32)]) async throws -> [String: MessageBody] { throw Offline() }
    func fetchFilterParts(in mailbox: String, uids: [UInt32], wholeHTMLFor: Set<UInt32>) async throws -> [UInt32: FilterPart] { throw Offline() }
    func fetchHTMLBody(in mailbox: String, uid: UInt32) async throws -> HTMLBody? {
        guard uid == DemoData.linksMessageUID else { throw Offline() }
        return HTMLBody(html: DemoData.linksPage)
    }
    func fetchAttachment(in mailbox: String, uid: UInt32, partID: String) async throws -> Data {
        switch partID {
        case DemoData.qrAttachmentPart: return DemoData.qrCode
        case DemoData.longQRAttachmentPart: return DemoData.longQRCode
        default:
            guard let file = DemoData.attachmentFiles.first(where: { $0.attachment.partID == partID }) else { throw Offline() }
            return file.data
        }
    }
    func saveToSent(_ outgoing: OutgoingMessage) async throws {}
    func draftsMailbox() async throws -> String { "Drafts" }
    func saveToDrafts(_ outgoing: OutgoingMessage) async throws -> UInt32? { nil }
    func removeDraft(messageID: String) async throws {}
    func setSeen(_ seen: Bool, in mailbox: String, uids: [UInt32]) async throws {}
    func setFlagged(_ flagged: Bool, in mailbox: String, uids: [UInt32]) async throws {}
    func setAnswered(in mailbox: String, uids: [UInt32]) async throws {}
    func idleChanges(in mailbox: String) async throws -> AsyncStream<Void> { throw Offline() }
    func stopIdle() async {}
    func trash(in mailbox: String, uids: [UInt32]) async throws {}
    func move(in mailbox: String, uids: [UInt32], to destination: String) async throws {}
    func archive(in mailbox: String, uids: [UInt32]) async throws {}
    func markJunk(in mailbox: String, uids: [UInt32]) async throws {}
    func disconnect() async {}
}
#endif
