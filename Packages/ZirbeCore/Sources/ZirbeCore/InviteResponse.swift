// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import Foundation
import ZirbeTrust

public struct InviteResponse: Sendable, Hashable, Identifiable {
    /// The id of the answer message.
    public var messageID: String
    public var attendee: Invite.Attendee
    public var date: Date?
    public var text: String

    public init(messageID: String, attendee: Invite.Attendee, date: Date?, text: String) {
        self.messageID = messageID
        self.attendee = attendee
        self.date = date
        self.text = text
    }

    public var id: String { messageID }

    public static func responses(in messages: [Message], cards: [String: MeetingCard], account: Account, names: Trust) -> [InviteResponse] {
        messages.compactMap { message in
            guard let invite = message.invite, let attendee = invite.answer(from: message.from?.address) else { return nil }
            let title = cards[message.id]?.title ?? invite.summary ?? ""
            let mine = message.from.map { account.owns($0.address) } ?? true
            guard let text = MeetingCards.line(for: message, title: title, mine: mine, names: names) else { return nil }
            return InviteResponse(messageID: message.id, attendee: attendee, date: message.date, text: text)
        }
        .sorted { ($0.date ?? .distantPast) < ($1.date ?? .distantPast) }
    }

    /// The answers grouped under the visible message each one follows: the
    /// latest chat message dated at or before the answer, else the first. The
    /// view renders each group below that bubble.
    public static func byPrecedingMessage(_ responses: [InviteResponse], visible: [Message]) -> Placement {
        guard let first = visible.first else { return Placement(alone: responses) }
        var placement = Placement()
        for response in responses {
            let anchor = visible.last { ($0.date ?? .distantPast) <= (response.date ?? .distantFuture) } ?? first
            placement.underMessage[anchor.id, default: []].append(response)
        }
        return placement
    }

    public struct Placement: Sendable, Equatable {
        public var alone: [InviteResponse]
        public var underMessage: [String: [InviteResponse]]

        public init(alone: [InviteResponse] = [], underMessage: [String: [InviteResponse]] = [:]) {
            self.alone = alone
            self.underMessage = underMessage
        }
    }
}
