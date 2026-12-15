// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

public struct SenderPanelOffers: Equatable, Sendable {
    public let name: String?
    public let acceptsName: Bool
    public let addsToKnown: Bool
    public let clears: [SenderWarning]

    public init(claimed: String?, address: String, warnings: [SenderWarning]?, own: Bool, warned: [SenderWarning], trust: Trust) {
        let name = claimed.map(TrustText.trimmed).flatMap { $0.isEmpty ? nil : $0 }
        self.name = name
        self.clears = warned.filter(\.clearedByKnowing)
        guard warnings != nil, !own else {
            acceptsName = false
            addsToKnown = false
            return
        }
        let shown = trust.name(for: address).map(TrustText.trimmed)
        let alreadyShown = { (name: String) in
            shown.map { $0.unicodeScalars.elementsEqual(name.unicodeScalars) } == true
        }
        acceptsName = warned.isEmpty && name.map { name in
            !alreadyShown(name) && nameWarnings(name: name, address: address).isEmpty
        } == true
        addsToKnown = !trust.knows(address)
    }

    public var asksFirst: Bool {
        addsToKnown && !clears.isEmpty
    }
}
