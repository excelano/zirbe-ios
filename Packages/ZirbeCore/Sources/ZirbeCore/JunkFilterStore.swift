// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import Foundation
import ZirbeTrust

public struct JunkTraining: Sendable {
    public var key: String
    public var tokens: [String]
    public var junkClass: JunkClass

    public init(key: String, tokens: [String], junkClass: JunkClass) {
        self.key = key
        self.tokens = tokens
        self.junkClass = junkClass
    }
}

/// The device's one junk filter, shared by every account and kept in a file in
/// the caches directory. A file that is missing or cannot be read leaves an
/// empty filter and is reported once through `takeLoss`, so the accounts'
/// first training runs again.
public actor JunkFilterStore {
    public static let device = JunkFilterStore(url: defaultURL)

    public static var defaultURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("junk-filter.json")
    }

    private var filter: JunkFilter
    private let url: URL?
    private var lost: Bool
    private var observers: [@Sendable () -> Void] = []

    public init(filter: JunkFilter) {
        url = nil
        self.filter = filter
        lost = false
    }

    public init(url: URL? = nil) {
        self.url = url
        if let url {
            if let data = try? Data(contentsOf: url), let loaded = try? JSONDecoder().decode(JunkFilter.self, from: data) {
                filter = loaded
                lost = false
            } else {
                filter = JunkFilter()
                lost = true
            }
        } else {
            filter = JunkFilter()
            lost = false
        }
    }

    public var current: JunkFilter { filter }

    public func trained(key: String) -> JunkClass? {
        filter.trained(key: key)
    }

    public func observe(_ change: @escaping @Sendable () -> Void) {
        observers.append(change)
    }

    public func takeLoss() -> Bool {
        defer { lost = false }
        return lost
    }

    /// Train every item, a key already held in the same class counting for
    /// nothing, and save once if anything changed. With `keepingTrained`, a
    /// key that already holds a class is left as it is.
    @discardableResult
    public func train(_ items: [JunkTraining], keepingTrained: Bool = false) throws -> Int {
        var changed = 0
        for item in items {
            if keepingTrained, filter.trained(key: item.key) != nil { continue }
            if filter.train(key: item.key, tokens: item.tokens, class: item.junkClass) { changed += 1 }
        }
        guard changed > 0 else { return 0 }
        defer { observers.forEach { $0() } }
        try save()
        return changed
    }

    /// Forget everything learned and delete the file, when the last account signs out.
    public func erase() {
        filter = JunkFilter()
        lost = false
        if let url { try? FileManager.default.removeItem(at: url) }
        observers.forEach { $0() }
    }

    public func save() throws {
        guard let url else { return }
        try JSONEncoder().encode(filter).write(to: url, options: .atomic)
    }
}
