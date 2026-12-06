// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

extension JudgedLink {
    public static let shownAddressLength = 300

    public var shownAddress: String {
        String(String.UnicodeScalarView(address.unicodeScalars.prefix(Self.shownAddressLength)))
    }

    public var shownHost: (rest: String, site: String) {
        let shown = Hosts.shown(host)
        guard let site = Hosts.registrable(host).map(Hosts.shown),
              shown.unicodeScalars.reversed().starts(with: site.unicodeScalars.reversed()) else { return ("", shown) }
        let rest = shown.unicodeScalars.dropLast(site.unicodeScalars.count)
        return (String(String.UnicodeScalarView(rest)), site)
    }

    public var facts: [String] {
        let shown = Hosts.shown(host)
        var facts: [String] = []
        if let written {
            facts.append("The message linked this to \(Hosts.shown(written)); Zirbe opens the address it shows.")
        }
        if tracking {
            facts.append("\(shown) is a click-tracking service: it records the click and sends you on to another site.")
        }
        if shared {
            facts.append("Anyone can publish on \(shown), so who wrote this page is unknown.")
        }
        return facts
    }
}
