// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

public enum LinkOrigin: Sendable {
    case outside
    case message(warnings: [SenderWarning]?)
    /// A link Zirbe offers outside a message's page, such as a meeting's join link
    /// or a list's unsubscribe page, judged with the message that offers it.
    case offered(warnings: [SenderWarning]?)

    public var offeredOutsidePage: LinkOrigin {
        switch self {
        case .message(let warnings), .offered(let warnings): .offered(warnings: warnings)
        case .outside: .outside
        }
    }
}

public enum LinkPanelButton: Sendable {
    case approve
    case openOnce
    case openAnyway
    case withoutTracking
    case copy
    case cancel

    public var label: String {
        switch self {
        case .approve: "Approve Site and Open"
        case .openOnce: "Open Once"
        case .openAnyway: "Open Anyway"
        case .withoutTracking: "Open Without Tracking"
        case .copy: "Copy Address"
        case .cancel: "Cancel"
        }
    }

    public func opens(_ link: JudgedLink) -> String? {
        switch self {
        case .approve, .openOnce, .openAnyway: link.address
        case .withoutTracking: link.cleaned ?? link.address
        case .copy, .cancel: nil
        }
    }
}

public struct LinkPanelButtons: Equatable, Sendable {
    public let warned: Bool
    public let buttons: [LinkPanelButton]

    public static func opensAtOnce(_ link: JudgedLink, from origin: LinkOrigin) -> Bool {
        guard case .message = origin else { return false }
        return link.opensAtOnce
    }

    public init(link: JudgedLink, from origin: LinkOrigin) {
        let senderWarned = switch origin {
        case .outside: false
        case .message(let warnings), .offered(let warnings): warnings.map { !$0.isEmpty } ?? true
        }
        self.init(link: link, warned: senderWarned || !link.warnings.isEmpty)
    }

    public init(link: JudgedLink, warned: Bool) {
        self.warned = warned
        var buttons: [LinkPanelButton] = []
        if link.approve != nil && !warned {
            buttons.append(.approve)
        }
        if !warned {
            buttons.append(.openOnce)
            if link.cleaned != nil {
                buttons.append(.withoutTracking)
            }
        }
        buttons += [.copy, .cancel]
        if warned {
            if link.cleaned != nil {
                buttons.append(.withoutTracking)
            }
            buttons.append(.openAnyway)
        }
        self.buttons = buttons
    }

    public var together: [LinkPanelButton] {
        Array(buttons.prefix { $0 != .cancel }) + [.cancel]
    }

    public var apart: [LinkPanelButton] {
        Array(buttons.drop { $0 != .cancel }.dropFirst())
    }
}
