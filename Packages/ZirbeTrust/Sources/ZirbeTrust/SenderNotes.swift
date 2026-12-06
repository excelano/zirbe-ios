// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

public struct SenderNotes: Sendable, Hashable {
    private let repliesGoTo: String?
    private let own: Bool

    public init(from: String?, replyTo: [String], own: Bool) {
        let sender = from.map(Hosts.addressDomain)
        let elsewhere = replyTo
            .filter { Hosts.addressDomain($0) != sender }
            .map(Hosts.shownAddress)
        repliesGoTo = elsewhere.isEmpty ? nil : "Replies go to \(elsewhere.joined(separator: ", "))"
        self.own = own
    }

    public func notes(first: Bool) -> [String] {
        guard !own else { return [] }
        return [repliesGoTo, first ? "First message from this address" : nil].compactMap { $0 }
    }
}
