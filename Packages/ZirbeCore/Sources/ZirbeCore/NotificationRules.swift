// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)
//
// Which new messages notify. zirbe-desktop's CONVERSATIONS.md § Notifications
// defines the rules.

import Foundation
import ZirbeTrust

public enum NotifyWho: String, CaseIterable, Sendable {
    case everyone, knownSenders, favorites, nobody

    public var label: String {
        switch self {
        case .everyone: "Everyone"
        case .knownSenders: "Known senders"
        case .favorites: "Favorites"
        case .nobody: "Nobody"
        }
    }
}

public enum ConversationAlert: String, CaseIterable, Sendable {
    case `default`, always, mute

    public var label: String {
        switch self {
        case .default: "Default"
        case .always: "Always Notify"
        case .mute: "Mute"
        }
    }
}

public struct NotificationRules: Sendable, Equatable {
    public static let enabledKey = "settings.newMailNotifications"

    public static func whoKey(_ kind: MessageKind) -> String {
        "settings.notifyWho.\(kind.rawValue)"
    }

    public var enabled: Bool
    /// Who may notify per kind; a kind that is absent notifies for everyone.
    public var who: [MessageKind: NotifyWho]

    public init(enabled: Bool = true, who: [MessageKind: NotifyWho] = [:]) {
        self.enabled = enabled
        self.who = who
    }

    public init(defaults: UserDefaults) {
        var who: [MessageKind: NotifyWho] = [:]
        for kind in MessageKind.allCases {
            if let stored = defaults.string(forKey: Self.whoKey(kind)), let choice = NotifyWho(rawValue: stored) {
                who[kind] = choice
            }
        }
        self.init(enabled: defaults.object(forKey: Self.enabledKey) as? Bool ?? true, who: who)
    }

    public func who(_ kind: MessageKind) -> NotifyWho {
        who[kind] ?? .everyone
    }

    public func notifies(_ item: NewMailItem, by trust: Trust) -> Bool {
        guard enabled, !item.likelyJunk, item.senderAddress.map({ !trust.owns($0, account: item.accountAddress) }) ?? true else { return false }
        switch item.alert {
        case .mute: return false
        case .always: return true
        case .default:
            return item.kinds.contains { kind in
                switch who(kind) {
                case .everyone: true
                case .knownSenders: item.senderAddress.map(trust.knows) ?? false
                case .favorites: item.senderAddress.map(trust.isFavorite) ?? false
                case .nobody: false
                }
            }
        }
    }

    public func badge(_ unread: [NewMailItem], by trust: Trust) -> Int {
        unread.filter { notifies($0, by: trust) }.count
    }
}
