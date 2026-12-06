// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

public enum SenderView: Hashable, Sendable {
    case known
    case unknown

    public static func of(_ known: Bool?) -> SenderView {
        known == true ? .known : .unknown
    }

    public func shows(_ known: Bool?, together: Bool, searching: Bool) -> Bool {
        together || searching || Self.of(known) == self
    }
}

public struct SenderSplit: Sendable {
    public var shown: [ThreadSummary]
    public var unknownConversations: Int
    public var unknownUnread: Int

    public static func of(
        _ summaries: [ThreadSummary],
        in view: SenderView,
        filter: InboxFilter,
        together: Bool,
        judged: Bool,
        keeping opened: ThreadKey?,
        known: (ThreadSummary) -> Bool?
    ) -> SenderSplit? {
        guard together || judged else { return nil }
        var split = SenderSplit(shown: [], unknownConversations: 0, unknownUnread: 0)
        for summary in summaries {
            let placed = together ? nil : known(summary)
            let passes = filter.includes(summary)
            if passes && view.shows(placed, together: together, searching: false) || summary.key == opened {
                split.shown.append(summary)
            }
            if passes && !together && SenderView.of(placed) == .unknown {
                split.unknownConversations += 1
                split.unknownUnread += summary.unreadCount
            }
        }
        return split
    }
}
