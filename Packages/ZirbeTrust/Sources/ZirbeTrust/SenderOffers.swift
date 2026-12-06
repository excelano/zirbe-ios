// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

public struct KnownOffer: Equatable, Sendable {
    public let entry: String
    public let refusal: String?

    public init(entry: String, refusal: String?) {
        self.entry = entry
        self.refusal = refusal
    }
}

public enum SenderOffers {
    public static let warnedSender = "This sender has warnings. Tap its address in the conversation to see them."
    public static let warnedDomain = "Someone at this domain has warnings. Tap their address in a conversation to see them."
    public static let notJudged = "Zirbe hasn’t checked this sender’s mail yet."
    public static let favoredByDomain = "In Favorites by its domain"

    public static func known(_ sender: String, warnings: (String) -> [SenderWarning]?) -> [KnownOffer] {
        let address = TrustText.lowercased(TrustText.trimmed(sender))
        guard address.unicodeScalars.contains("@") else { return [] }
        let domain = Hosts.addressDomain(address)
        var entries = [address]
        if domain != address && Broad.sender(domain) == nil {
            entries.append(domain)
        }
        return entries.map { entry in
            KnownOffer(entry: entry, refusal: refusal(entry, warnings: warnings(entry)))
        }
    }

    public static func favoriteRefusal(_ address: String, lists: TrustLists, warnings: [SenderWarning]?) -> String? {
        guard let warnings else { return notJudged }
        if !warnings.isEmpty {
            return warnedSender
        }
        if lists.isFavorite(address) && !lists.isFavoriteEntry(address) {
            return favoredByDomain
        }
        return nil
    }

    private static func refusal(_ entry: String, warnings: [SenderWarning]?) -> String? {
        guard let warnings else { return notJudged }
        if warnings.isEmpty {
            return nil
        }
        return entry.unicodeScalars.contains("@") ? warnedSender : warnedDomain
    }
}
