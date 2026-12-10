// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

public struct KnownSender: Codable, Hashable, Sendable {
    public var entry: String
    public var name: String?

    public init(entry: String, name: String?) {
        self.entry = entry
        self.name = name
    }

    public static func == (left: KnownSender, right: KnownSender) -> Bool {
        Hosts.same(left.entry, right.entry) && left.name.map { Array($0.utf8) } == right.name.map { Array($0.utf8) }
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(Array(entry.utf8))
        hasher.combine(name.map { Array($0.utf8) })
    }
}

public struct TrustLists: Codable, Equatable, Sendable {
    public var knownSenders: [KnownSender]
    public var favorites: [String]
    public var approvedSites: [String]
    public var imageSenders: [String]
    public var imageSites: [String]

    private enum CodingKeys: String, CodingKey {
        case knownSenders = "known_senders"
        case favorites
        case approvedSites = "approved_sites"
    }

    public init(
        knownSenders: [KnownSender] = [],
        favorites: [String] = [],
        approvedSites: [String] = [],
        imageSenders: [String] = [],
        imageSites: [String] = []
    ) {
        self.knownSenders = knownSenders
        self.favorites = favorites
        self.approvedSites = approvedSites
        self.imageSenders = imageSenders
        self.imageSites = imageSites
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        knownSenders = try values.decodeIfPresent([KnownSender].self, forKey: .knownSenders) ?? []
        favorites = try values.decodeIfPresent([String].self, forKey: .favorites) ?? []
        approvedSites = try values.decodeIfPresent([String].self, forKey: .approvedSites) ?? []
        imageSenders = []
        imageSites = []
    }

    public static func == (left: TrustLists, right: TrustLists) -> Bool {
        left.knownSenders == right.knownSenders
            && left.favorites.elementsEqual(right.favorites, by: Hosts.same)
            && left.approvedSites.elementsEqual(right.approvedSites, by: Hosts.same)
            && left.imageSenders.elementsEqual(right.imageSenders, by: Hosts.same)
            && left.imageSites.elementsEqual(right.imageSites, by: Hosts.same)
    }

    public var knownEntries: [String] {
        Self.narrow(knownSenders.map(\.entry) + favorites)
    }

    public var knownAddresses: [String] {
        knownEntries.filter { entry in
            entry.firstIndex(of: "@").map { $0 > entry.startIndex } == true
        }.map(TrustText.addressKey)
    }

    var favoriteEntries: [String] {
        Self.narrow(favorites)
    }

    public var approvedEntries: [String] {
        approvedSites.filter { Broad.site($0) == nil }
    }

    public mutating func know(_ entry: String) throws(Broad) {
        guard let entry = Self.readable(entry) else { return }
        if let broad = Broad.sender(entry) {
            throw broad
        }
        if !knownSenders.contains(where: { Hosts.same($0.entry, entry) }) {
            knownSenders.append(KnownSender(entry: entry, name: nil))
            knownSenders.sort { TrustText.precedes($0.entry, $1.entry) }
        }
    }

    public mutating func forget(_ entry: String) {
        let stored = Self.storedForm(knownSenders.map(\.entry), entry)
        knownSenders.removeAll { Hosts.same($0.entry, stored) }
    }

    public func isKnownEntry(_ entry: String) -> Bool {
        let entry = Self.normalized(entry)
        return knownSenders.contains { Hosts.same($0.entry, entry) }
    }

    public mutating func acceptName(address: String, name: String) {
        let address = Self.normalized(address)
        guard address.unicodeScalars.contains("@") else { return }
        do {
            try know(address)
        } catch {
            return
        }
        if let index = knownSenders.firstIndex(where: { Hosts.same($0.entry, address) }) {
            let name = TrustText.trimmed(name)
            knownSenders[index].name = name.isEmpty ? nil : name
        }
    }

    public mutating func favor(_ entry: String) throws(Broad) {
        guard let entry = Self.readable(entry) else { return }
        if let broad = Broad.sender(entry) {
            throw broad
        }
        Self.add(&favorites, entry)
    }

    public mutating func unfavor(_ entry: String) {
        let stored = Self.storedForm(favorites, entry)
        favorites.removeAll { Hosts.same($0, stored) }
    }

    public func isFavoriteEntry(_ entry: String) -> Bool {
        let entry = Self.normalized(entry)
        return favorites.contains { Hosts.same($0, entry) }
    }

    public func isFavorite(_ sender: String) -> Bool {
        SenderEntries(favoriteEntries).match(sender)
    }

    public mutating func approve(_ site: String) throws(Broad) {
        guard let host = Self.siteHost(site) else { return }
        if case .failure(let broad) = Broad.approvableSite(host) {
            throw broad
        }
        if !approvedSites.contains(where: { Hosts.same($0, host) }) {
            approvedSites.append(host)
            approvedSites.sort(by: TrustText.precedes)
        }
    }

    public func isApprovedEntry(_ site: String) -> Bool {
        guard let host = Self.siteHost(site) else { return false }
        return approvedSites.contains { Hosts.same($0, host) }
    }

    public mutating func disapprove(_ site: String) {
        let site = TrustText.lowercased(TrustText.trimmed(site))
        approvedSites.removeAll { Hosts.same($0, site) }
    }

    public mutating func allowImages(from entry: String) throws(Broad) {
        guard let entry = Self.readable(entry) else { return }
        if let broad = Broad.sender(entry) {
            throw broad
        }
        Self.add(&imageSenders, entry)
    }

    public mutating func stopImages(from entry: String) {
        let stored = Self.storedForm(imageSenders, entry)
        imageSenders.removeAll { Hosts.same($0, stored) }
    }

    public func isImageSenderEntry(_ entry: String) -> Bool {
        let entry = Self.normalized(entry)
        return imageSenders.contains { Hosts.same($0, entry) }
    }

    public func isImageSender(_ sender: String) -> Bool {
        SenderEntries(Self.narrow(imageSenders)).match(sender)
    }

    public mutating func allowImages(fromSite text: String) throws(Broad) {
        guard let host = Self.siteHost(text) else { return }
        switch Broad.approvableSite(host) {
        case .failure(let broad):
            throw broad
        case .success(let site):
            if !imageSites.contains(where: { Hosts.same($0, site) }) {
                imageSites.append(site)
                imageSites.sort(by: TrustText.precedes)
            }
        }
    }

    public func isImageSiteEntry(_ text: String) -> Bool {
        guard let host = Self.siteHost(text), case .success(let site) = Broad.approvableSite(host) else { return false }
        return imageSites.contains { Hosts.same($0, site) }
    }

    public mutating func stopImages(fromSite site: String) {
        let site = TrustText.lowercased(TrustText.trimmed(site))
        imageSites.removeAll { Hosts.same($0, site) }
    }

    public static func siteListed(_ entries: [String], _ host: String) -> Bool {
        entries.contains { Broad.site($0) == nil && Broad.siteMatches(entry: $0, host: host) }
    }

    private static func narrow(_ entries: [String]) -> [String] {
        entries.filter { Broad.sender($0) == nil }
    }

    private static func normalized(_ entry: String) -> String {
        var scalars = TrustText.trimmed(entry).unicodeScalars
        while scalars.first == "@" {
            scalars.removeFirst()
        }
        return TrustText.lowercased(String(scalars))
    }

    private static func storedForm(_ stored: [String], _ entry: String) -> String {
        let typed = TrustText.trimmed(entry)
        return stored.contains { Hosts.same($0, typed) } ? typed : normalized(entry)
    }

    private static func readable(_ entry: String) -> String? {
        let entry = normalized(entry)
        return entry.isEmpty || entry.unicodeScalars.contains(where: TrustText.isWhitespace) ? nil : entry
    }

    private static func add(_ entries: inout [String], _ entry: String) {
        let entry = normalized(entry)
        if !entry.isEmpty, !entries.contains(where: { Hosts.same($0, entry) }) {
            entries.append(entry)
            entries.sort(by: TrustText.precedes)
        }
    }

    static func siteHost(_ text: String) -> String? {
        let text = TrustText.trimmed(text)
        if text.unicodeScalars.contains(" ") {
            return nil
        }
        let address = TrustText.holds(text, "://") ? text : "https://" + text
        guard let host = WebAddress(address)?.host else { return nil }
        var scalars = TrustText.lowercased(host).unicodeScalars
        if scalars.last == "." {
            scalars.removeLast()
        }
        return scalars.isEmpty ? nil : String(scalars)
    }
}

struct SenderEntries: Sendable {
    private var addresses: Set<[UInt8]> = []
    private var domains: Set<[UInt8]> = []

    init(_ entries: [String]) {
        for entry in entries {
            if entry.unicodeScalars.contains("@") {
                addresses.insert(Array(entry.utf8))
            } else {
                domains.insert(Array(entry.utf8))
            }
        }
    }

    func match(_ sender: String) -> Bool {
        let sender = TrustText.lowercased(TrustText.trimmed(sender))
        if addresses.contains(Array(sender.utf8)) {
            return true
        }
        let domain = Array((Hosts.split(sender)?.domain ?? "").utf8)
        return domains.contains(domain)
            || domain.indices.contains { domain[$0] == UInt8(ascii: ".") && domains.contains(Array(domain[($0 + 1)...])) }
    }
}
