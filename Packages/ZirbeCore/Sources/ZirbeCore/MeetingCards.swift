// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import Foundation
import ZirbeTrust

public struct MeetingCard: Sendable, Hashable {
    public enum State: Sendable, Hashable {
        case live, replaced, cancelled
    }

    public var title: String
    public var state: State
    public var mine: MyAnswer?
    public var invitedAs: String?
    public var updated: Bool

    public init(title: String, state: State, mine: MyAnswer? = nil, invitedAs: String? = nil, updated: Bool = false) {
        self.title = title
        self.state = state
        self.mine = mine
        self.invitedAs = invitedAs
        self.updated = updated
    }
}

public struct MyAnswer: Sendable, Hashable {
    public var status: Invite.ParticipationStatus
    public var address: String

    public init(status: Invite.ParticipationStatus, address: String) {
        self.status = status
        self.address = address
    }
}

public enum MeetingCards {
    private static let titlePrefixes = [
        "Canceled: ",
        "Cancelled: ",
        "Accepted: ",
        "Declined: ",
        "Tentative: ",
        "Tentatively accepted: ",
    ]

    private typealias Newness = (Int, Date, Date)

    public static func mark(_ messages: [Message], account: Account, draftsFolder: String?) -> [String: MeetingCard] {
        var cards: [String: MeetingCard] = [:]
        for index in messages.indices {
            if let card = card(messages, index, account: account, draftsFolder: draftsFolder) {
                cards[messages[index].id] = card
            }
        }
        return cards
    }

    public static func relayedOrganizer(of message: Message) -> Invite.Attendee? {
        guard let invite = message.invite, !invite.isAnswer,
              let organizer = invite.organizer, let from = message.from
        else { return nil }
        let known = same(organizer.address, from.address)
            || invite.attendees.contains { same($0.address, from.address) }
        return known ? nil : organizer
    }

    public static func line(for message: Message, title: String, mine: Bool, names: Trust) -> String? {
        guard let invite = message.invite else { return nil }
        if invite.isAnswer {
            guard let attendee = invite.answer(from: message.from?.address) else { return nil }
            let said: String
            switch attendee.status {
            case _ where invite.method == .counter: said = "proposed a new time for"
            case .accepted: said = "accepted"
            case .declined: said = "declined"
            case .tentative: said = "said maybe to"
            default: said = "answered"
            }
            return "\(mine ? "You" : attendee.shown(by: names)) \(said) \(title)"
        }
        return invite.isCancelled || invite.method == .cancel ? "Cancelled: \(title)" : title
    }

    static func title(of message: Message, in messages: [Message]) -> String {
        guard let invite = message.invite else { return "" }
        let summary = invite.summary ?? ""
        switch (invite.method, invitationHeld(messages, invite)) {
        case (.cancel, nil), (.reply, nil): return withoutPrefix(summary)
        case (.cancel, let held?), (.reply, let held?), (.counter, let held?): return held.summary ?? ""
        default: return summary
        }
    }

    private static func card(_ messages: [Message], _ index: Int, account: Account, draftsFolder: String?) -> MeetingCard? {
        guard let invite = messages[index].invite else { return nil }
        let title = title(of: messages[index], in: messages)
        guard takesPart(invite) else { return MeetingCard(title: title, state: .live) }
        guard let newestIndex = newestOfGroup(messages, invite), let newestInvite = messages[newestIndex].invite else { return nil }
        let newest = messages[newestIndex]
        let seriesCancelled = messages.contains { message in
            guard let other = message.invite else { return false }
            return other.isCancelled && other.recurrenceID == nil && other.uid == invite.uid
                && stamped(message) > stamped(newest)
        }
        let state: MeetingCard.State
        if seriesCancelled {
            state = .cancelled
        } else if sameMessage(messages, index, newestIndex) {
            state = .live
        } else if newestInvite.isCancelled {
            state = .cancelled
        } else {
            state = .replaced
        }
        let updated = invite.sequence > 0 || messages.contains { other in
            guard let otherInvite = other.invite, takesPart(otherInvite), inGroup(otherInvite, invite) else { return false }
            return newness(other) < newness(messages[index])
        }
        let mine = state == .live ? myAnswer(messages, live: newest, account: account, draftsFolder: draftsFolder) : nil
        return MeetingCard(title: title, state: state, mine: mine, invitedAs: invitedAs(invite, account: account), updated: updated)
    }

    private static func takesPart(_ invite: Invite) -> Bool {
        invite.method == .request || invite.method == .cancel || invite.method == .publish
    }

    private static func inGroup(_ a: Invite, _ b: Invite) -> Bool {
        a.uid == b.uid && a.recurrenceID == b.recurrenceID
    }

    private static func date(_ message: Message) -> Date {
        message.date ?? .distantPast
    }

    private static func stamped(_ message: Message) -> Date {
        message.invite?.stamp ?? date(message)
    }

    private static func newness(_ message: Message) -> Newness {
        (message.invite?.sequence ?? 0, stamped(message), date(message))
    }

    private static func sameMessage(_ messages: [Message], _ a: Int, _ b: Int) -> Bool {
        if let first = messages[a].messageID, let second = messages[b].messageID { return first == second }
        return a == b
    }

    private static func same(_ a: String, _ b: String) -> Bool {
        a.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(b.trimmingCharacters(in: .whitespaces)) == .orderedSame
    }

    private static func lastMax<T>(_ candidates: [T], by key: (T) -> Newness) -> T? {
        candidates.reduce(nil) { best, candidate in
            guard let best else { return candidate }
            return key(candidate) >= key(best) ? candidate : best
        }
    }

    private static func newestOfGroup(_ messages: [Message], _ invite: Invite) -> Int? {
        let group = messages.indices.filter { index in
            messages[index].invite.map { takesPart($0) && inGroup($0, invite) } ?? false
        }
        return lastMax(group) { newness(messages[$0]) }
    }

    private static func invitationHeld(_ messages: [Message], _ invite: Invite) -> Invite? {
        let held = messages.filter { message in
            guard let other = message.invite else { return false }
            return (other.method == .request || other.method == .publish) && other.uid == invite.uid
                && !(other.summary ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        let inGroupHeld = held.filter { $0.invite.map { inGroup($0, invite) } ?? false }
        return lastMax(inGroupHeld.isEmpty ? held : inGroupHeld, by: newness)?.invite
    }

    private static func withoutPrefix(_ summary: String) -> String {
        let summary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in titlePrefixes {
            if summary.count >= prefix.count,
               summary.prefix(prefix.count).caseInsensitiveCompare(prefix) == .orderedSame {
                return summary.dropFirst(prefix.count).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return summary
    }

    private static func myAnswer(_ messages: [Message], live: Message, account: Account, draftsFolder: String?) -> MyAnswer? {
        guard let liveInvite = live.invite else { return nil }
        var newest: (date: Date, answer: MyAnswer)?
        for message in messages {
            guard let invite = message.invite, let from = message.from, account.owns(from.address),
                  draftsFolder == nil || message.mailboxName != draftsFolder,
                  invite.isAnswer, inGroup(invite, liveInvite),
                  !(invite.sequence < liveInvite.sequence && date(message) <= date(live))
            else { continue }
            let answering = invite.attendees.filter { $0.status != nil }
            guard let attendee = answering.first(where: { account.owns($0.address) })
                ?? (answering.count == 1 ? answering.first : nil),
                let status = attendee.status
            else { continue }
            let address = account.owns(attendee.address) ? attendee.address : from.address
            let answer = MyAnswer(status: status, address: address.trimmingCharacters(in: .whitespaces).lowercased())
            if newest.map({ date(message) >= $0.date }) ?? true {
                newest = (date(message), answer)
            }
        }
        return newest?.answer
    }

    private static func invitedAs(_ invite: Invite, account: Account) -> String? {
        guard takesPart(invite) else { return nil }
        let owned = invite.attendees.map(\.address).filter(account.owns)
        guard let first = owned.first else { return nil }
        let main = account.emailAddress.trimmingCharacters(in: .whitespaces)
        let isMain = { (address: String) in address.caseInsensitiveCompare(main) == .orderedSame }
        return !isMain(first) && !owned.dropFirst().contains(where: isMain) ? first : nil
    }
}
