// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)
//
// The rules for replying into a conversation: who a reply-all goes to, the
// threading headers that keep it in the same thread, and a fresh Message-ID. All
// derived from the conversation's most recent message, never an all-time union,
// so a reply addresses whoever is currently on the thread rather than re-adding
// people who were dropped earlier.

import Foundation
import ZirbeTrust

public enum ReplyBuilder {
    /// The recipients of a reply-all into `thread`, sent as `account`.
    ///
    /// To keeps the latest message's sender together with its To recipients; Cc
    /// keeps its Cc. When that message names a `Reply-To` other than the account's
    /// own addresses, those addresses take the sender's place. The account's own address is removed from both (you don't
    /// reply to yourself), and no address appears twice, with To winning over Cc.
    /// In a mailing list's conversation the reply goes to the list's posting
    /// address instead. Returns empty lists for an empty thread. Each recipient is
    /// written with the name `names` shows for it, or the account's name for the
    /// account's own addresses, never the name its header claimed.
    public static func replyAllRecipients(
        to thread: Thread,
        as account: Account,
        names: Trust
    ) -> (to: [Participant], cc: [Participant]) {
        let (to, cc) = recipients(to: thread, as: account)
        let named = { (person: Participant) in
            account.owns(person.address)
                ? Participant(address: person.address, claimedName: account.displayName)
                : person.named(by: names)
        }
        return (to.map(named), cc.map(named))
    }

    static func recipients(
        to thread: Thread,
        as account: Account
    ) -> (to: [Participant], cc: [Participant]) {
        guard let latest = thread.messages.last else { return ([], []) }
        if let list = thread.mailingList, let post = list.post {
            return ([Participant(address: post)], [])
        }
        var placed = Set<String>()

        var to: [Participant] = []
        let replyTo = latest.replyTo.filter { !account.owns($0.address) }
        let answering = replyTo.isEmpty ? [latest.from].compactMap { $0 } : replyTo
        for p in (answering + latest.to) where !account.owns(p.address) && placed.insert(p.address).inserted {
            to.append(p)
        }
        var cc: [Participant] = []
        for p in latest.cc where !account.owns(p.address) && placed.insert(p.address).inserted {
            cc.append(p)
        }

        // A note to self: the only person on the latest message is the account,
        // so dropping yourself left nobody. Email lets you write to yourself, so
        // address the reply back to you rather than to no one.
        if to.isEmpty && cc.isEmpty {
            return ([account.me], [])
        }
        return (to, cc)
    }

    /// The `In-Reply-To` and `References` for a reply into `thread`. In-Reply-To
    /// is the latest message's Message-ID; References extends that message's
    /// chain with its own id, so the reply slots in beneath it.
    public static func threadingHeaders(
        replyingTo thread: Thread
    ) -> (inReplyTo: String?, references: [String]) {
        guard let latest = thread.messages.last else { return (nil, []) }
        var references = latest.references.filter { !$0.isEmpty }
        if let mid = latest.messageID, !mid.isEmpty, references.last != mid {
            references.append(mid)
        }
        return (latest.messageID, references)
    }

    /// The `In-Reply-To` and `References` for a reply aimed at one specific
    /// message (a swipe-to-reply on an earlier bubble), rather than the thread's
    /// latest. In-Reply-To is that message's Message-ID; References extends its
    /// chain with its own id, so the reply slots in beneath it.
    public static func threadingHeaders(
        replyingTo message: Message
    ) -> (inReplyTo: String?, references: [String]) {
        var references = message.references.filter { !$0.isEmpty }
        if let mid = message.messageID, !mid.isEmpty, references.last != mid {
            references.append(mid)
        }
        return (message.messageID, references)
    }

    /// A fresh, globally-unique Message-ID for an outgoing message, in
    /// `<id@domain>` form. The domain comes from the account address so the id is
    /// well-formed; it is generated before sending so the SMTP send and the
    /// Sent-folder copy carry the same value and a retry deduplicates.
    public static func generateMessageID(for account: Account) -> String {
        let domain = account.emailAddress.split(separator: "@").last.map(String.init) ?? "localhost"
        return "<\(UUID().uuidString.lowercased())@\(domain)>"
    }

    /// A reply subject: the thread subject with a single `Re:` prefix. The thread
    /// subject is already normalized (prior `Re:`/`Fwd:` stripped), so this adds
    /// exactly one and never stacks them. A mailing list's conversation is named
    /// for the list, so its reply takes the latest message's subject instead.
    public static func replySubject(for thread: Thread) -> String {
        let base = (thread.mailingList == nil
            ? thread.subject
            : Subject.normalized(thread.messages.last?.subject ?? ""))
            .trimmingCharacters(in: .whitespaces)
        return base.isEmpty ? "Re:" : "Re: \(base)"
    }

    /// A forward subject: the thread subject with a single `Fwd:` prefix. Like the
    /// reply subject, the thread subject is already normalized (prior `Re:`/`Fwd:`
    /// stripped), so this adds exactly one and never stacks them.
    public static func forwardSubject(for thread: Thread) -> String {
        let base = thread.subject.trimmingCharacters(in: .whitespaces)
        return base.isEmpty ? "Fwd:" : "Fwd: \(base)"
    }
}
