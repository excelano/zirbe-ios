// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

public enum SenderView: Hashable, Sendable {
    case known
    case unknown

    public static func of(_ judged: (known: Bool, warned: Bool)?) -> SenderView {
        judged?.known == true ? .known : .unknown
    }

    public func shows(_ judged: (known: Bool, warned: Bool)?, together: Bool, searching: Bool) -> Bool {
        together || searching || Self.of(judged) == self
    }

    public static func unknownTally(
        in summaries: [ThreadSummary],
        filter: InboxFilter,
        judged: (ThreadSummary) -> (known: Bool, warned: Bool)?
    ) -> (conversations: Int, unread: Int) {
        summaries.reduce(into: (conversations: 0, unread: 0)) { tally, summary in
            guard filter.includes(summary), of(judged(summary)) == .unknown else { return }
            tally.conversations += 1
            tally.unread += summary.unreadCount
        }
    }
}
