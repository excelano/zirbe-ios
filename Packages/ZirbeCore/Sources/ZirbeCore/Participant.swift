// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)
//
// A person on a message's From/To/Cc. The domain layer's parsed view of the
// raw address strings the mail engine surfaces.

import Foundation

/// One participant in a conversation: an email address and the name its header
/// gave, if any. Identity is the lowercased address, so the same person is one
/// member no matter how their name is capitalized or formatted across messages.
/// The header's name is what the sender claims and is never shown as who the
/// person is; `shown(in:)` names a person.
public struct Participant: Sendable, Hashable, Codable, Identifiable {
    /// The address, lowercased for stable identity. Email addresses are treated
    /// case-insensitively in practice, which is what users expect.
    public var address: String
    /// The name the header gave, never lowercased: what the sender claims for a
    /// received message, and what Zirbe writes for an outgoing one.
    public var claimedName: String?

    private enum CodingKeys: String, CodingKey {
        case address
        case claimedName = "displayName"
    }

    public init(address: String, claimedName: String? = nil) {
        self.address = address.lowercased()
        let trimmed = claimedName?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.claimedName = (trimmed?.isEmpty == false) ? trimmed : nil
    }

    public var id: String { address }

    /// The RFC 5322 address rendering: `Name <addr>` when a name is present, else
    /// the bare address. Used in quote attributions and the compose recipient
    /// fields, on participants already named by `named(by:)` or by the user.
    public var addressLabel: String {
        claimedName.map { "\($0) <\(address)>" } ?? address
    }
}
