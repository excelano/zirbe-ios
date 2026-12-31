// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

public struct TrustPerson: Sendable {
    public var address: String
    public var name: String?
    public var claimed: String?

    public init(address: String, name: String? = nil, claimed: String? = nil) {
        self.address = address
        self.name = name
        self.claimed = claimed
    }

    public var display: String {
        name ?? Hosts.shownAddress(address)
    }
}

public struct TrustInvite: Sendable {
    public var organizer: TrustPerson?
    public var attendees: [TrustPerson]

    public init(organizer: TrustPerson? = nil, attendees: [TrustPerson] = []) {
        self.organizer = organizer
        self.attendees = attendees
    }
}

public struct TrustMailingList: Sendable {
    public var id: String
    public var name: String
    public var post: String?

    public init(id: String, name: String, post: String? = nil) {
        self.id = id
        self.name = name
        self.post = post
    }
}

public struct TrustMessage: Sendable {
    public var id: String?
    public var rowID: String?
    public var from: TrustPerson?
    public var to: [TrustPerson]
    public var cc: [TrustPerson]
    public var replyTo: [TrustPerson]
    public var subject: String
    public var date: Double
    public var isReaction: Bool
    public var isListMail: Bool
    public var mailingList: TrustMailingList?
    public var inSent: Bool
    public var inDrafts: Bool
    public var account: String?
    public var invite: TrustInvite?
    public var warnings: [SenderWarning]
    public var firstFrom: Bool
    public var inInbox: Bool
    public var junkKey: String?
    public var junkTokens: [String]
    public var receipt: Receipt?
    public var seen: Bool

    public init(
        id: String? = nil,
        rowID: String? = nil,
        from: TrustPerson?,
        to: [TrustPerson] = [],
        cc: [TrustPerson] = [],
        replyTo: [TrustPerson] = [],
        subject: String = "",
        date: Double = 0,
        isReaction: Bool = false,
        isListMail: Bool = false,
        mailingList: TrustMailingList? = nil,
        inSent: Bool = false,
        inDrafts: Bool = false,
        account: String? = nil,
        invite: TrustInvite? = nil,
        warnings: [SenderWarning] = [],
        firstFrom: Bool = false,
        inInbox: Bool = false,
        junkKey: String? = nil,
        junkTokens: [String] = [],
        receipt: Receipt? = nil,
        seen: Bool = false
    ) {
        self.id = id
        self.rowID = rowID
        self.from = from
        self.to = to
        self.cc = cc
        self.replyTo = replyTo
        self.subject = subject
        self.date = date
        self.isReaction = isReaction
        self.isListMail = isListMail
        self.mailingList = mailingList
        self.inSent = inSent
        self.inDrafts = inDrafts
        self.account = account
        self.invite = invite
        self.warnings = warnings
        self.firstFrom = firstFrom
        self.inInbox = inInbox
        self.junkKey = junkKey
        self.junkTokens = junkTokens
        self.receipt = receipt
        self.seen = seen
    }
}

public struct TrustConversation: Sendable {
    public var id: String
    public var members: [TrustPerson]
    public var messages: [TrustMessage]
    public var startsWithContext: Bool
    public var known: Bool
    public var likelyJunk = false

    public init(
        id: String,
        members: [TrustPerson],
        messages: [TrustMessage],
        startsWithContext: Bool = false,
        known: Bool = false
    ) {
        self.id = id
        self.members = members
        self.messages = messages
        self.startsWithContext = startsWithContext
        self.known = known
    }
}
