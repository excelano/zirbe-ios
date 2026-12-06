// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

public enum SenderNotes {
    public static func notes(from: String?, replyTo: [String], first: Bool, own: Bool) -> [String] {
        guard !own else { return [] }
        let sender = from.map(Hosts.addressDomain)
        let elsewhere = replyTo
            .filter { Hosts.addressDomain($0) != sender }
            .map(Hosts.shownAddress)
        var notes: [String] = []
        if !elsewhere.isEmpty {
            notes.append("Replies go to \(elsewhere.joined(separator: ", "))")
        }
        if first {
            notes.append("First message from this address")
        }
        return notes
    }
}
