// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import Foundation
import Observation
import ZirbeTrust

public enum TrustListKind: Sendable {
    case knownSenders, favorites, approvedSites
}

public enum AddOutcome: Equatable, Sendable {
    case added
    case refused(Broad)
    case listed
    case unreadable

    public func note(for list: TrustListKind) -> String? {
        switch self {
        case .added: nil
        case .refused(let broad): broad.reason
        case .listed: "Already in the list."
        case .unreadable:
            list == .approvedSites ? "Enter a site, such as example.com." : "Enter an address or a domain, with no spaces."
        }
    }
}

extension TrustLists {
    fileprivate func contains(_ entry: String, in list: TrustListKind) -> Bool {
        switch list {
        case .knownSenders: isKnownEntry(entry)
        case .favorites: isFavoriteEntry(entry)
        case .approvedSites: isApprovedEntry(entry)
        }
    }

    fileprivate mutating func add(_ entry: String, to list: TrustListKind) throws(Broad) {
        switch list {
        case .knownSenders: try know(entry)
        case .favorites: try favor(entry)
        case .approvedSites: try approve(entry)
        }
    }
}

@MainActor
@Observable
public final class TrustListsStore {
    public nonisolated static let listsKey = "settings.trustLists"
    public nonisolated static let unreadableKey = "settings.trustLists.unreadable"
    public nonisolated static let favoritesKey = "settings.notifyFavorites"

    public var lists: TrustLists {
        didSet { save(from: oldValue) }
    }

    private let defaults: UserDefaults

    public init(defaults: UserDefaults) {
        self.defaults = defaults
        if let stored = defaults.object(forKey: Self.listsKey), Self.decode(stored) == nil,
           defaults.object(forKey: Self.unreadableKey) == nil {
            defaults.set(stored, forKey: Self.unreadableKey)
        }
        lists = Self.saved(in: defaults)
    }

    public nonisolated static func saved(in defaults: UserDefaults) -> TrustLists {
        var lists = TrustLists(favorites: SenderList.entries(defaults.string(forKey: favoritesKey) ?? ""))
        if let saved = defaults.object(forKey: listsKey).flatMap(decode) {
            lists.knownSenders = saved.knownSenders
            lists.approvedSites = saved.approvedSites
        }
        return lists
    }

    public func add(_ entry: String, to list: TrustListKind) -> AddOutcome {
        let listed = lists.contains(entry, in: list)
        do {
            try lists.add(entry, to: list)
        } catch {
            return .refused(error)
        }
        if listed { return .listed }
        return lists.contains(entry, in: list) ? .added : .unreadable
    }

    private func save(from old: TrustLists) {
        let favorites = Data(lists.favorites.joined(separator: "\n").utf8)
        if favorites != Data(old.favorites.joined(separator: "\n").utf8) {
            defaults.set(String(decoding: favorites, as: UTF8.self), forKey: Self.favoritesKey)
        }
        if let saved = Self.encode(Saved(lists)), saved != Self.encode(Saved(old)) {
            defaults.set(String(decoding: saved, as: UTF8.self), forKey: Self.listsKey)
        }
    }

    private nonisolated static func decode(_ stored: Any) -> Saved? {
        let data: Data
        switch stored {
        case let text as String: data = Data(text.utf8)
        case let bytes as Data: data = bytes
        default: return nil
        }
        return try? JSONDecoder().decode(Saved.self, from: data)
    }

    private nonisolated static func encode(_ saved: Saved) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try? encoder.encode(saved)
    }

    private struct Saved: Codable {
        var knownSenders: [KnownSender]
        var approvedSites: [String]

        private enum CodingKeys: String, CodingKey {
            case knownSenders = "known_senders"
            case approvedSites = "approved_sites"
        }

        init(_ lists: TrustLists) {
            knownSenders = lists.knownSenders
            approvedSites = lists.approvedSites
        }

        init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            knownSenders = try values.decodeIfPresent([KnownSender].self, forKey: .knownSenders) ?? []
            approvedSites = try values.decodeIfPresent([String].self, forKey: .approvedSites) ?? []
        }
    }
}
