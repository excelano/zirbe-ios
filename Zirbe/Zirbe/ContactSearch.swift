// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)
//
// Type-ahead over the local address book for the recipient fields. As the user
// types a name or an email in To, Cc, or Bcc, this searches the on-device
// Contacts store and offers matches to tap. Like the avatar lookup, the read is
// local and display-only: the address book is loaded once into memory, searched
// there, and nothing ever leaves the device. A denied Contacts permission simply
// yields no suggestions, and the field still takes a typed address.

import Foundation
import Contacts
import ZirbeCore

/// Whether the local Contacts store may be read, asking once if it has never been
/// asked. Shared by the avatar lookup, the recipient type-ahead and the address
/// book the trust rules read, so they agree on what counts as access (limited
/// access is enough to read what the user shared).
enum ContactsAuthorization {
    static let didGrant = Notification.Name("ZirbeContactsGranted")

    nonisolated static var access: ContactAccess {
        switch CNContactStore.authorizationStatus(for: .contacts) {
        case .authorized: .full
        case .limited: .limited
        default: .none
        }
    }

    static func granted(_ store: CNContactStore) async -> Bool {
        // Demo/screenshot mode never touches Contacts, so no permission alert can
        // land on a capture. Avatars fall back to monograms, which is the intent.
        if DemoMode.isActive { return false }
        guard CNContactStore.authorizationStatus(for: .contacts) == .notDetermined else {
            return access != .none
        }
        let granted = (try? await store.requestAccess(for: .contacts)) ?? false
        if granted {
            NotificationCenter.default.post(name: didGrant, object: nil)
        }
        return granted
    }
}

/// One address-book match offered under a recipient field: a name (possibly
/// empty) and the email it resolves to. One suggestion per email, so a contact
/// with several addresses offers each.
struct ContactSuggestion: Identifiable, Hashable {
    let name: String
    let email: String

    var id: String { "\(email)|\(name)" }

    /// The recipient token this fills into the field, in the `Name <addr>` form
    /// `RecipientParsing` round-trips (or the bare address when unnamed).
    var token: String {
        AddressParser.written(participant)
    }

    var participant: Participant { Participant(address: email, claimedName: name.isEmpty ? nil : name) }
}

/// Searches the local Contacts store by name or email for the recipient
/// type-ahead. The address book is enumerated once (lazily, off the main thread
/// on this actor) into a flat list of name/email pairs, then every keystroke
/// filters that list in memory, so typing stays instant. A denied store yields an
/// empty list. The cache is dropped by `forget()` when the address book changes
/// or access is granted.
actor ContactSearchService {
    static let shared = ContactSearchService()

    private let store = CNContactStore()
    private var entries: [ContactSuggestion]?

    /// Drops the cached list so the next search reads the address book again.
    func forget() {
        entries = nil
    }

    /// The best matches for `query`, ranked prefix-first, capped to a short list.
    /// Matches a prefix of the name, any name word, or the email; an empty or
    /// too-short query returns nothing.
    func search(_ query: String, limit: Int = 6) async -> [ContactSuggestion] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return [] }

        let all = await loadEntries()
        var scored: [(entry: ContactSuggestion, rank: Int)] = []
        var seen = Set<String>()
        for entry in all {
            let name = entry.name.lowercased()
            let email = entry.email.lowercased()
            let rank: Int
            if name.hasPrefix(q) || email.hasPrefix(q) {
                rank = 0
            } else if name.split(separator: " ").contains(where: { $0.hasPrefix(q) }) {
                rank = 1
            } else if name.contains(q) || email.contains(q) {
                rank = 2
            } else {
                continue
            }
            // One row per email; the first (best-ranked after sort) wins.
            scored.append((entry, rank))
        }
        return scored
            .sorted { lhs, rhs in
                if lhs.rank != rhs.rank { return lhs.rank < rhs.rank }
                return lhs.entry.name.localizedCaseInsensitiveCompare(rhs.entry.name) == .orderedAscending
            }
            .compactMap { scored in
                seen.insert(scored.entry.email.lowercased()).inserted ? scored.entry : nil
            }
            .prefix(limit)
            .map { $0 }
    }

    /// Load and cache the flat name/email list from the address book, once.
    private func loadEntries() async -> [ContactSuggestion] {
        if let entries { return entries }
        guard await ContactsAuthorization.granted(store) else {
            entries = []
            return []
        }
        let keys: [CNKeyDescriptor] = [
            CNContactEmailAddressesKey as CNKeyDescriptor,
            CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
        ]
        var result: [ContactSuggestion] = []
        let request = CNContactFetchRequest(keysToFetch: keys)
        try? store.enumerateContacts(with: request) { contact, _ in
            let name = CNContactFormatter.string(from: contact, style: .fullName) ?? ""
            for email in contact.emailAddresses {
                let address = (email.value as String).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !address.isEmpty else { continue }
                result.append(ContactSuggestion(name: name, email: address))
            }
        }
        entries = result
        return result
    }
}

/// The text bookkeeping for a recipient field that holds several comma-separated
/// recipients: which fragment is being typed now, and how to complete it with a
/// chosen contact.
enum RecipientDraftText {
    /// The fragment currently being typed: the text after the last comma or
    /// semicolon outside a quoted name, trimmed. Empty when the field ends on a
    /// separator.
    static func currentFragment(_ text: String) -> String {
        (AddressParser.fieldPieces(text).last ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Replace the in-progress fragment with a completed recipient token, keeping
    /// any earlier recipients and leaving a trailing ", " so the next one can be
    /// typed straight away.
    static func completing(_ text: String, with token: String) -> String {
        let pieces = AddressParser.fieldPieces(text)
        guard pieces.count > 1, let typing = pieces.last else { return "\(token), " }
        let head = String(text[..<typing.startIndex].dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        return head.isEmpty ? "\(token), " : "\(head), \(token), "
    }
}
