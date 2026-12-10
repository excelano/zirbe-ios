// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

public enum ImagesFrom: String, CaseIterable, Sendable {
    case never
    case knownSenders
    case always

    public var label: String {
        switch self {
        case .never: "Never"
        case .knownSenders: "From Known Senders"
        case .always: "Always"
        }
    }

    public static func stored(_ value: String?, loadedRemoteImages: Bool?) -> ImagesFrom {
        if let images = value.flatMap(ImagesFrom.init(rawValue:)) {
            return images
        }
        return loadedRemoteImages.map { $0 ? .always : .never } ?? .knownSenders
    }
}

public func knownForImages(_ images: ImagesFrom, lists: TrustLists, trust: Trust, sender: String?, warnings: [SenderWarning]?) -> Bool {
    if images == .always {
        return true
    }
    guard let sender, warnings?.isEmpty == true else { return false }
    return lists.isImageSender(sender) || (images == .knownSenders && trust.knows(sender))
}

public enum ImageVerdict: Sendable {
    case load
    case leave
    case tracker
}

public enum ImagesPressed: Sendable {
    case neither
    case show
    case hide

    public static func toggled(_ policy: ImagePolicy, images: [[String]]) -> ImagesPressed {
        policy.allows(images: images) ? .hide : .show
    }

    public func allowed(_ offer: ImageOffer) -> ImagesPressed {
        switch (offer, self) {
        case (.sender, _): .show
        case (.site, .hide): .neither
        case (.site, let pressed): pressed
        }
    }
}

public struct ImagePolicy: Equatable, Sendable {
    public var all: Bool
    public var sites: [String]
    public var recipient: Recipient

    public init(all: Bool, sites: [String], recipient: Recipient) {
        self.all = all
        self.sites = sites
        self.recipient = recipient
    }

    public init(
        _ images: ImagesFrom,
        lists: TrustLists,
        trust: Trust,
        sender: String?,
        warnings: [SenderWarning]?,
        recipient: Recipient,
        pressed: ImagesPressed
    ) {
        switch pressed {
        case .hide:
            self.init(all: false, sites: [], recipient: recipient)
        case .show:
            self.init(all: true, sites: lists.imageSites, recipient: recipient)
        case .neither:
            let known = knownForImages(images, lists: lists, trust: trust, sender: sender, warnings: warnings)
            self.init(all: known, sites: lists.imageSites, recipient: recipient)
        }
    }

    public func loads(_ host: String) -> Bool {
        all || TrustLists.siteListed(sites, host)
    }

    public func allows(images: [[String]]) -> Bool {
        all || images.contains { !$0.isEmpty && $0.allSatisfy(loads) }
    }

    public func verdict(tag: String, parts: [[String: String]], sources: [String]) -> ImageVerdict {
        let declared = parts.contains { attributes in
            declaredTracker(
                width: attributes["width"],
                height: attributes["height"],
                style: attributes["style"],
                hidden: attributes["hidden"] != nil
            ) != nil
        }
        if declared || sources.contains(where: { tracker(url: $0, recipient: recipient) != nil }) {
            return .tracker
        }
        if TrustText.asciiLowercased(tag) == "image" {
            return .leave
        }
        if all {
            return .load
        }
        guard let hosts = Self.webHosts(sources), !hosts.isEmpty else { return .leave }
        return hosts.allSatisfy(loads) ? .load : .leave
    }

    public static func webHosts(_ sources: [String]) -> [String]? {
        var hosts: [String] = []
        for source in sources where !embedded(source) {
            guard let host = webHost(source) else { return nil }
            if !hosts.contains(host) {
                hosts.append(host)
            }
        }
        return hosts
    }

    public static func webHost(_ source: String) -> String? {
        guard let address = WebAddress(TrustText.trimmed(source)), address.scheme == "https" || address.scheme == "http",
              let host = address.host, !host.isEmpty else { return nil }
        return TrustText.lowercased(host)
    }

    static func embedded(_ source: String) -> Bool {
        let source = TrustText.asciiLowercased(TrustText.trimmed(source))
        return source.hasPrefix("cid:") || source.hasPrefix("data:")
    }
}

public enum ImageOffer: Hashable, Sendable {
    case sender(String)
    case site(String)

    static let sitesOffered = 3

    public var label: String {
        switch self {
        case .sender(let entry) where entry.unicodeScalars.contains("@"): "From \(Hosts.shownAddress(entry))"
        case .sender(let domain): "From anyone at \(Hosts.shownAddress(domain))"
        case .site(let site): "From the site \(Hosts.shown(site))"
        }
    }

    public static func offers(
        lists: TrustLists,
        policy: ImagePolicy,
        sender: String?,
        warnings: [SenderWarning]?,
        hosts: [String]
    ) -> [ImageOffer] {
        var offers: [ImageOffer] = []
        if let sender = sender.map({ TrustText.lowercased(TrustText.trimmed($0)) }), warnings?.isEmpty == true,
           !lists.isImageSender(sender) {
            offers.append(.sender(sender))
            if let domain = Hosts.split(sender)?.domain, !domain.isEmpty, Broad.sender(domain) == nil {
                offers.append(.sender(domain))
            }
        }
        var sites: [String] = []
        for host in hosts where !policy.loads(host) && !TrustLists.siteListed(lists.imageSites, host) {
            guard case .success(let site) = Broad.approvableSite(host), sites.count < sitesOffered,
                  !sites.contains(where: { Hosts.same($0, site) }) else { continue }
            sites.append(site)
        }
        return offers + sites.map(ImageOffer.site)
    }
}

public func trackersText(_ count: Int) -> String? {
    switch count {
    case ...0: nil
    case 1: "1 tracker left out"
    default: "\(count) trackers left out"
    }
}

public let trackersExplained = "Images that only report that you opened the message, such as a 1-pixel image or one that contains your address."
