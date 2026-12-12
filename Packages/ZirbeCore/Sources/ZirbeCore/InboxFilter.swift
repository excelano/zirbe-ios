// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

public enum InboxFilter: CaseIterable, Sendable {
    case all
    case unread
    case text
    case voice
    case video

    public func includes(_ summary: ThreadSummary) -> Bool {
        switch self {
        case .all: true
        case .unread: summary.isUnread
        case .text: summary.hasTextMessage
        case .voice: summary.media.contains(.audio)
        case .video: summary.media.contains(.video)
        }
    }
}
