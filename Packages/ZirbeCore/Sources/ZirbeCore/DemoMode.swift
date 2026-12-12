// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)
//
// Demo/screenshot mode. When active, the app skips the real account and shows a
// set of generic sample conversations instead, so App Store screenshots carry no
// real mail. It is DEBUG-only: the flag reads false in release, the seed data is
// compiled out, and even when on it runs against an isolated in-memory store, so
// the signed-in account and its cached mail are never touched.

import Foundation
import ZirbeTrust

/// Whether the app should run in demo/screenshot mode. Toggled two ways, either
/// of which wins: the `--demo` launch argument (for automated simulator capture)
/// or the "Demo mode" switch in Settings (for a look on-device). Both resolve to
/// false in a release build, so no demo path can ship to the App Store.
public enum DemoMode {
    /// The UserDefaults key the Settings toggle writes and this flag reads.
    public static let userDefaultsKey = "demoMode"

    public static var isActive: Bool {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--demo") { return true }
        return UserDefaults.standard.bool(forKey: userDefaultsKey)
        #else
        return false
        #endif
    }

    /// Whether to open the top conversation on launch, for capturing the thread
    /// screen without a tap. Set by the `--demo-open` launch argument alongside
    /// `--demo`. Release always returns false.
    public static var opensTopConversation: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("--demo-open")
        #else
        return false
        #endif
    }

    /// With `--demo-open`, a subject fragment naming which conversation to open
    /// instead of the top one, from `--demo-open-subject=<text>`. Nil opens the
    /// top conversation. Release always returns nil.
    public static var openSubject: String? {
        #if DEBUG
        let prefix = "--demo-open-subject="
        return ProcessInfo.processInfo.arguments.first { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
        #else
        return nil
        #endif
    }

    /// Whether demo mode adds a second account, from `--demo-two-accounts`, so
    /// the screens that gather every account can be checked. Release always
    /// returns false.
    public static var hasSecondAccount: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("--demo-two-accounts")
        #else
        return false
        #endif
    }

    /// Whether demo mode adds mail that claims a real brand, from
    /// `--demo-warnings`: the brand warning fires only for a brand in the table,
    /// so the shipping demo, which names none, cannot show it. Release always
    /// returns false.
    public static var hasWarningSamples: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("--demo-warnings")
        #else
        return false
        #endif
    }

    public static var senderPanel: SenderPanelDemo? {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("--demo-sender-panel=confirm") { return .confirming }
        return arguments.contains("--demo-sender-panel") ? .open : nil
        #else
        return nil
        #endif
    }

    public static var linkPanel: String? {
        #if DEBUG
        let prefix = "--demo-link-panel="
        return ProcessInfo.processInfo.arguments.first { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
        #else
        return nil
        #endif
    }

    /// Whether the panel `--demo-link-panel` opens shows its sender as not yet
    /// judged, from `--demo-unjudged`. Release always returns false.
    public static var linkPanelUnjudged: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("--demo-unjudged")
        #else
        return false
        #endif
    }

    /// Whether an opened conversation taps Join on its first invitation, from
    /// `--demo-join`, once its sender has been judged. Release always returns false.
    public static var tapsJoin: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("--demo-join")
        #else
        return false
        #endif
    }

    /// Whether an opened conversation shows its first message from someone else
    /// in Web View, from `--demo-web`. Release always returns false.
    public static var opensWebView: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("--demo-web")
        #else
        return false
        #endif
    }

    public static var opensMarkedLinks: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("--demo-link-marks")
        #else
        return false
        #endif
    }

    public static var hasQRSamples: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("--demo-qr")
        #else
        return false
        #endif
    }

    public static var hasAttachmentSamples: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("--demo-attachments")
        #else
        return false
        #endif
    }

    public static var opensAttachment: String? {
        #if DEBUG
        let prefix = "--demo-open-attachment="
        return ProcessInfo.processInfo.arguments.first { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
        #else
        return nil
        #endif
    }

    public static var asksToShareAttachment: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("--demo-share-alert")
        #else
        return false
        #endif
    }

    public static var qrPage: (opens: Bool, remoteImage: String?) {
        #if DEBUG
        let prefix = "--demo-qr-page"
        guard let argument = ProcessInfo.processInfo.arguments.first(where: { $0.hasPrefix(prefix) }) else { return (false, nil) }
        let remote = argument.hasPrefix(prefix + "=") ? String(argument.dropFirst(prefix.count + 1)) : nil
        return (true, remote)
        #else
        return (false, nil)
        #endif
    }

    public enum SenderPanelDemo: Sendable {
        case open
        case confirming
    }

    /// Whether to open Settings on launch, from `--demo-settings`, or People and
    /// Sites inside it, from `--demo-people`. Release always returns false.
    public static var opensSettings: Bool {
        #if DEBUG
        return opensPeopleAndSites || ProcessInfo.processInfo.arguments.contains("--demo-settings")
        #else
        return false
        #endif
    }

    public static var opensPeopleAndSites: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains { $0 == "--demo-people" || $0.hasPrefix("--demo-people=") }
        #else
        return false
        #endif
    }

    /// With `--demo-people=<section>`, the People and Sites section to scroll
    /// to: `known`, `favorites`, `sites`, `image-senders`, `image-sites` or
    /// `blocked`. Release always returns nil.
    public static var peopleSection: String? {
        #if DEBUG
        let prefix = "--demo-people="
        return ProcessInfo.processInfo.arguments.first { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
        #else
        return nil
        #endif
    }

    /// With `--demo-filter=<name>`, the inbox filter to open with: `unread`,
    /// `text`, `voice` or `video`. Release always returns nil.
    public static var filter: InboxFilter? {
        #if DEBUG
        let prefix = "--demo-filter="
        let name = ProcessInfo.processInfo.arguments.first { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
        return InboxFilter.allCases.first { "\($0)" == name }
        #else
        return nil
        #endif
    }

    public static var opensUnknown: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("--demo-unknown")
        #else
        return false
        #endif
    }

    public static var knowSubject: String? {
        #if DEBUG
        let prefix = "--demo-know="
        return ProcessInfo.processInfo.arguments.first { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
        #else
        return nil
        #endif
    }

    /// A search query to pre-fill on launch, for capturing the search-results
    /// screen without typing. Set by `--demo-search <query>` alongside `--demo`;
    /// defaults to a name that matches several sample conversations when no query
    /// follows the flag. Release always returns nil.
    public static var searchQuery: String? {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "--demo-search") else { return nil }
        let next = args.indices.contains(i + 1) ? args[i + 1] : ""
        return (next.isEmpty || next.hasPrefix("--")) ? "Priya" : next
        #else
        return nil
        #endif
    }
}

#if DEBUG
/// The sample account and conversations shown in demo mode. Personal, casual mail
/// — the Messages-style warmth Zirbe is built around — with invented people and
/// no real content. Seeded into an in-memory store, then rethreaded so the
/// conversations materialize exactly as synced mail would.
public enum DemoData {
    /// The demo user. Sent bubbles are the messages from this address; everyone
    /// else lands on the left. A neutral personal address, not a real one.
    public static let account = Account(
        emailAddress: "sam.rivera@fastmail.com",
        displayName: "Sam Rivera",
        imapHost: "imap.fastmail.com",
        smtpHost: "smtp.fastmail.com"
    )

    /// The second demo account, added with `--demo-two-accounts`. It holds no
    /// mail, only blocked senders.
    public static let secondAccount = Account(
        emailAddress: "sam.rivera@icloud.com",
        displayName: "Sam Rivera",
        imapHost: "imap.mail.me.com",
        smtpHost: "smtp.mail.me.com",
        color: .green
    )

    /// The demo's People and Sites lists. Favorites and Approved sites each
    /// hold one entry the rules refuse, so its reason shows.
    public static let trustLists = TrustLists(
        knownSenders: [
            KnownSender(entry: "daniel.okafor@gmail.com", name: nil),
            KnownSender(entry: "leo.brandt@gmail.com", name: "Leo Brandt"),
            KnownSender(entry: "priya.menon@hey.com", name: "Priya Menon"),
            KnownSender(entry: "riverside-library.example", name: nil),
        ],
        favorites: ["gmail.com", "priya.menon@hey.com"],
        approvedSites: ["github.io", "riverside-library.example", "fernweh.example"]
    )

    /// A lists store over a scratch defaults domain, emptied at each launch,
    /// holding `trustLists`, so demo mode never reads or writes the real lists.
    @MainActor
    public static func trustListsStore() -> TrustListsStore {
        let domain = "com.excelano.zirbe.demo"
        guard let defaults = UserDefaults(suiteName: domain) else {
            preconditionFailure("demo mode has no defaults domain of its own for its lists")
        }
        defaults.removePersistentDomain(forName: domain)
        let store = TrustListsStore(defaults: defaults)
        store.lists = trustLists
        return store
    }

    public static let junkFilter = JunkFilterStore(filter: trainedFilter())

    private static let prizeTokens = ["from:winner@prize-desk.example", "subject:prize", "subject:won", "prize", "claim", "winner"]

    private static func trainedFilter() -> JunkFilter {
        var filter = JunkFilter()
        for index in 0..<20 {
            filter.train(key: "demo-junk-\(index)", tokens: ["prize", "claim", "winner", "junk\(index)"], class: .junk)
            filter.train(key: "demo-good-\(index)", tokens: ["lunch", "cabin", "coffee", "good\(index)"], class: .good)
        }
        return filter
    }

    private static func prizeSample() -> Message {
        var prize = msg("prize-1", from: Participant(address: "winner@prize-desk.example", claimedName: "Prize Desk"), to: [me],
            subject: "You have won a prize", body: "Claim your prize today. You are our winner.",
            minutesAgo: 8, seen: false, uid: 220)
        prize.junkTokens = prizeTokens
        return prize
    }

    private static let me = account.me
    private static let priya = Participant(address: "priya.menon@hey.com", claimedName: "Priya Menon")
    private static let daniel = Participant(address: "daniel.okafor@gmail.com", claimedName: "Daniel Okafor")
    private static let leo = Participant(address: "leo.brandt@gmail.com", claimedName: "Leo Brandt")
    private static let maya = Participant(address: "maya.singh@gmail.com", claimedName: "Maya Singh")

    /// Seed a fresh in-memory store with the sample account, an INBOX, and the
    /// conversations, then rethread so the inbox list and previews are ready to
    /// read with no network.
    /// A model for the demo account over `store`, in demo mode, whose sync runs
    /// on the demo transports so nothing it does reaches a server.
    @MainActor
    public static func model(for account: Account = account, store: MailStore) -> InboxModel {
        let offline = DemoTransport()
        let sync = SyncService(account: account, store: store, engine: offline, sender: offline, junkFilter: junkFilter)
        let model = InboxModel(account: account, store: store, sync: sync)
        model.enterDemoMode()
        return model
    }

    public static func seed(into store: MailStore) async throws {
        try await store.upsert(account)
        try await store.upsert(Mailbox(accountID: account.id, name: "INBOX", role: .inbox))
        try await store.upsert(Mailbox(accountID: account.id, name: "Sent", role: .sent))
        let all = messages()
        try await store.save(all.filter { $0.from != me }, accountID: account.id, mailboxName: "INBOX")
        try await store.save(all.filter { $0.from == me }, accountID: account.id, mailboxName: "Sent")
        if DemoMode.hasQRSamples {
            let samples = qrSamples()
            try await store.save(samples.filter { $0.from != me }, accountID: account.id, mailboxName: "INBOX")
            try await store.save(samples.filter { $0.from == me }, accountID: account.id, mailboxName: "Sent")
        }
        if DemoMode.hasWarningSamples {
            try await store.save(warningSamples(), accountID: account.id, mailboxName: "INBOX")
        }
        if DemoMode.hasAttachmentSamples {
            try await store.save([attachmentSample()], accountID: account.id, mailboxName: "INBOX")
        }
        try await store.rethread(accountID: account.id)
        for address in ["offers@megasale.example", "winner@prize-alerts.example"] {
            try await store.setBlocked(true, address: address, accountID: account.id)
        }
    }

    public static func seedSecondAccount(into store: MailStore) async throws {
        try await store.upsert(secondAccount)
        try await store.upsert(Mailbox(accountID: secondAccount.id, name: "INBOX", role: .inbox))
        for address in ["offers@megasale.example", "support@account-verify.example"] {
            try await store.setBlocked(true, address: address, accountID: secondAccount.id)
        }
    }

    /// A date `minutes` before now, for staging the conversations in time.
    private static func ago(_ minutes: Double) -> Date {
        Date().addingTimeInterval(-minutes * 60)
    }

    /// Build one sample message. Bodies are set here so the store serves whole
    /// conversations offline (no lazy body fetch), and `rethread` can derive each
    /// inbox row's preview from them.
    private static func msg(
        _ id: String,
        from: Participant,
        to: [Participant],
        subject: String,
        body: String,
        minutesAgo: Double,
        seen: Bool = true,
        inReplyTo: String? = nil,
        references: [String] = [],
        attachments: [MessageAttachment] = [],
        uid: UInt32
    ) -> Message {
        let audio = attachments.contains { $0.mimeType.hasPrefix("audio/") }
        return Message(
            messageID: id,
            uid: uid,
            inReplyTo: inReplyTo,
            references: references,
            subject: subject,
            from: from,
            to: to,
            date: ago(minutesAgo),
            flags: seen ? [.seen] : [],
            bodyText: body,
            attachments: attachments,
            kinds: audio ? [.plainText, .audio] : [.plainText]
        )
    }

    private static func messages() -> [Message] {
        var all: [Message] = []

        // The hero: a live group thread, unread, with a back-and-forth that shows
        // both incoming bubbles and the user's own sent bubbles.
        let cabin = "Cabin weekend"
        all += [
            msg("cabin-1", from: priya, to: [me, daniel], subject: cabin,
                body: "Okay, I booked the cabin for the 18th–20th! Two bedrooms, sleeps six, and there's a hot tub on the deck.",
                minutesAgo: 46, seen: false, uid: 101),
            msg("cabin-2", from: daniel, to: [me, priya], subject: "Re: \(cabin)",
                body: "Okay, this is incredible. I'll bring the kayaks and the good coffee, and I can drive if anyone wants a ride up.",
                minutesAgo: 33, seen: false, inReplyTo: "cabin-1", references: ["cabin-1"],
                attachments: [MessageAttachment(filename: "Voice Message.m4a", mimeType: "audio/mp4", partID: "2")], uid: 102),
            msg("cabin-3", from: me, to: [priya, daniel], subject: "Re: \(cabin)",
                body: "I've got Friday dinner covered. Anyone allergic to anything I should plan around?",
                minutesAgo: 21, inReplyTo: "cabin-2", references: ["cabin-1", "cabin-2"], uid: 103),
            msg("cabin-4", from: priya, to: [me, daniel], subject: "Re: \(cabin)",
                body: "Only Daniel's fear of vegetables. Can't wait!",
                minutesAgo: 7, seen: false, inReplyTo: "cabin-3", references: ["cabin-1", "cabin-2", "cabin-3"], uid: 104),
        ]

        all.append(msg("hike-1", from: priya, to: [me], subject: "Photos from the ridge",
            body: "Sending the good ones before I forget. That shot from the top came out unreal — you can see all the way to the coast.",
            minutesAgo: 5 * 60, seen: false, uid: 105))

        all += [
            msg("lunch-1", from: daniel, to: [me], subject: "Lunch Thursday?",
                body: "Free for lunch Thursday? The ramen place on 5th finally reopened.",
                minutesAgo: 26 * 60, inReplyTo: nil, uid: 106),
            msg("lunch-2", from: me, to: [daniel], subject: "Re: Lunch Thursday?",
                body: "Yes please. 12:30 work?",
                minutesAgo: 25 * 60, inReplyTo: "lunch-1", references: ["lunch-1"], uid: 107),
        ]

        all.append(msg("book-1", from: leo, to: [me, priya, daniel], subject: "Book club: the next pick",
            body: "Votes are in — we're reading Piranesi next. Meeting at my place on the 25th, I'll sort out snacks.",
            minutesAgo: 2 * 24 * 60, uid: 108))

        all += [
            msg("bike-1", from: me, to: [leo], subject: "The bike pump",
                body: "Thanks again for lending me the pump — total lifesaver on the ride home.",
                minutesAgo: 3 * 24 * 60 + 30, inReplyTo: nil, uid: 109),
            msg("bike-2", from: leo, to: [me], subject: "Re: The bike pump",
                body: "Anytime! Keep it as long as you need, I've got a spare.",
                minutesAgo: 3 * 24 * 60, inReplyTo: "bike-1", references: ["bike-1"], uid: 110),
        ]

        all.append(msg("hood-1", from: maya, to: [me], subject: "Welcome to the street!",
            body: "So glad you moved in — we're the blue house two doors down. Coffee this weekend once you're unpacked?",
            minutesAgo: 4 * 24 * 60, uid: 111))

        all += phishingSamples()
        all.append(prizeSample())
        all.append(linksSample())

        // A meeting as a conversation: the invitation, an update that moved it
        // (which replaces the card), and one attendee's answer (a line, not a
        // bubble). No headers link them; the meeting's UID does.
        let start = Calendar.current.date(bySettingHour: 12, minute: 30, second: 0, of: Date().addingTimeInterval(2 * 24 * 3600))!
        let planning = "Cabin weekend planning call"
        let utc = DateFormatter()
        utc.locale = Locale(identifier: "en_US_POSIX")
        utc.timeZone = TimeZone(identifier: "UTC")
        utc.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        func invite(sequence: Int, method: String = "REQUEST", offset: TimeInterval = 0, attendees: [String]) -> Invite? {
            InviteParser.parse(iCalendar: ([
                "BEGIN:VCALENDAR",
                "VERSION:2.0",
                "PRODID:-//Zirbe//Demo//EN",
                "METHOD:\(method)",
                "BEGIN:VEVENT",
                "UID:cabin-call-2026@hey.com",
                "SEQUENCE:\(sequence)",
                "DTSTAMP:\(utc.string(from: start.addingTimeInterval(-2 * 24 * 3600)))",
                "DTSTART:\(utc.string(from: start.addingTimeInterval(offset)))",
                "DTEND:\(utc.string(from: start.addingTimeInterval(offset + 30 * 60)))",
                "SUMMARY:\(planning)",
                "LOCATION:Video call",
                "URL:https://meet.google.com/abc-defg-hij",
                "ORGANIZER;CN=Priya Menon:mailto:\(priya.address)",
            ] + attendees + [
                "END:VEVENT",
                "END:VCALENDAR",
            ]).joined(separator: "\r\n") + "\r\n")
        }
        let invited = [
            "ATTENDEE;CN=Daniel Okafor;PARTSTAT=NEEDS-ACTION;RSVP=TRUE:mailto:\(daniel.address)",
            "ATTENDEE;PARTSTAT=NEEDS-ACTION;RSVP=TRUE:mailto:\(me.address)",
        ]
        var request = msg("call-1", from: priya, to: [me, daniel], subject: "Invitation: \(planning)",
            body: "", minutesAgo: 5 * 60, uid: 112)
        request.invite = invite(sequence: 0, attendees: invited)
        var update = msg("call-2", from: priya, to: [me, daniel], subject: "Updated invitation: \(planning)",
            body: "Pushed it half an hour so Daniel can make it.", minutesAgo: 95, seen: false, uid: 113)
        update.invite = invite(sequence: 1, offset: 30 * 60, attendees: invited)
        var accepted = msg("call-3", from: daniel, to: [priya], subject: "Accepted: \(planning)",
            body: "", minutesAgo: 60, uid: 114)
        accepted.invite = invite(sequence: 1, method: "REPLY", offset: 30 * 60,
            attendees: ["ATTENDEE;CN=Daniel Okafor;PARTSTAT=ACCEPTED:mailto:\(daniel.address)"])
        all += [request, update, accepted]

        return all
    }

    /// Mail from made-up senders at `.example` domains that draws every sender
    /// warning but the brand one, both notes, and a list titled by its sender's
    /// domain. The first three are zirbe-desktop's demo samples. All are older
    /// than the conversations above, so the first screen stays friendly.
    private static func phishingSamples() -> [Message] {
        let days = 24.0 * 60
        let mason = Participant(address: "office@harrowgate-masonry.example", claimedName: "Harrowgate Masonry")
        let parcel = Participant(address: "desk@tidewell-parcel.example", claimedName: "Tidewell\u{200B} Parcel Desk")
        let statement = Participant(address: "mail@quillmoor.example", claimedName: "notices@glenmoor-pay.example")
        let library = Participant(address: "events@riverside-libary.example", claimedName: "Riverside Library")
        let bank = Participant(address: "supp\u{043E}rt@cedar-bank.example", claimedName: "Cedar Bank")
        let books = Participant(address: "orders@harbor-books.example", claimedName: "Harbor Books")
        let alerts = Participant(address: "alerts@tidewell-parcel.example", claimedName: "Tidewell Parcel Alerts")
        var refund = msg("books-1", from: books, to: [me], subject: "Your order has shipped",
            body: "Your order is on its way. Questions about a refund? Just reply to this message.",
            minutesAgo: 5 * days, seen: false, uid: 201)
        refund.replyTo = [Participant(address: "refunds@quick-refunds.example")]
        var tracking = msg("alerts-1", from: alerts, to: [me], subject: "Tracking update",
            body: "Your parcel is held at the depot. Confirm your address to release it.",
            minutesAgo: 6 * days + 120, seen: false, uid: 208)
        tracking.mailingList = MailingList(id: "alerts.tidewell-parcel.example", name: "Tidewell\u{200B} Parcel Alerts")
        tracking.isListMail = true
        tracking.kinds = [.newsletters]
        return [
            msg("wall-quote-1", from: mason, to: [me], subject: "Re: Quote for the garden wall",
                body: "Thanks for confirming the quote. To hold the stone for you, please transfer the deposit by Friday. The account details are below.",
                minutesAgo: 4 * days + 300, seen: false, uid: 202),
            refund,
            msg("missed-delivery-1", from: parcel, to: [me], subject: "Delivery attempt missed",
                body: "We could not deliver your parcel today. Choose a new delivery day within three days or it goes back to the sender.",
                minutesAgo: 5 * days + 200, seen: false, uid: 203),
            msg("statement-1", from: statement, to: [me], subject: "Your statement is ready",
                body: "Your November statement is ready to view. Sign in to see your balance and recent activity.",
                minutesAgo: 5 * days + 600, seen: false, uid: 204),
            msg("library-1", from: library, to: [me], subject: "Your card expires soon",
                body: "Renew your library card online before Friday to keep borrowing.",
                minutesAgo: 6 * days, uid: 205),
            msg("bank-1", from: bank, to: [me], subject: "Verify your login",
                body: "A new device signed in. Verify it was you.",
                minutesAgo: 6 * days + 60, uid: 206),
            tracking,
        ]
    }

    public static let markedLinksPage = """
        <!DOCTYPE html><html><head><style>
        body { font: 17px -apple-system, Helvetica, sans-serif; color: #222; margin: 0; padding: 16px; }
        h1 { font-size: 22px; } p { margin: 0 0 16px; } a { color: #0b57d0; }
        #hidden { color: #fff !important; -webkit-text-fill-color: #fff !important; font-size: 1px !important; }
        </style></head><body>
        <h1>Every kind of link</h1>
        <p id="approved-line">Approved site: <a id="approved" href="https://riverside-library.example/renew">Renew your card</a></p>
        <p id="unapproved-line">Unapproved site: <a id="unapproved" href="https://quillmoor.example/statement">View your statement</a></p>
        <p id="named-line">Text naming another site: <a id="named" href="https://quillmoor.example/login">www.cedar-bank.example</a></p>
        <p id="image-line">Image only:<br><a id="image" href="https://quillmoor.example/pay"><img id="picture" width="160" height="60" alt="" src="data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAKAAAAA8CAMAAADWtUEnAAAAA1BMVEUufTLH7wALAAAAIElEQVRo3u3BMQEAAADCoPVPbQsvoAAAAAAAAAAAAHgbJbwAARAT6JsAAAAASUVORK5CYII="></a></p>
        <p id="shared-line">Shared host: <a id="shared" href="https://docs.google.com/forms/d/refund">Request a refund</a></p>
        <p id="hidden-line">Text styled to hide: <a id="hidden" href="https://quillmoor.example/hidden">Hidden</a></p>
        <p id="end"></p>
        </body></html>
        """

    static let qrAttachmentPart = "qr"
    static let qrCode = Data(base64Encoded: qrCodeBase64) ?? Data()
    static let longQRAttachmentPart = "qr-long"
    static let longQRCode = Data(base64Encoded: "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") ?? Data()
    private static let qrCodeBase64 = "iVBORw0KGgoAAAANSUhEUgAAAN4AAADeCAAAAAB3DOFrAAACDklEQVR42u3bQZLCMAwEwPz/07sPoKBGsh0b0j7tgU3UXDwlievvp8+Fh4eHh4eHh4eHh4eHh4eHh4eH92DeFZ/oNS+fTJ42XgMeHh7e/bxq0a9lvSv08yfHa8DDw8Pby/tcXPW/3sFm1YCHh4f3vbxedMbDw8N7Gi+J1L24jIeHh/ddvPz1SXFJ4/i4XgseHh7eggHYur+PmO/h4eHhBbzeqQ608uWDZj14eHh4N/KqETkP0EkLoxqs8fDw8M7h5WE6wfTWBfIvHQ8PD28vr9caSEqsFjryMwM8PDy8O3mFRxSXqPIr5HN8x8PDwzuZly9X9VoP+XvLAR0PDw/vRl7+uDxe5xfA8jYuHh4e3uIJUa+46qArj+mTd8rw8PDwFuxzlh9aHJv1vrIJXWo8PDy8qbxq8O1dG0mLtrq8hYeHh7eLN9IsmLVWNeFdeHh4eDfyVixOVZ+QXEJ4eHh45/DGx2B50SORGg8PD+8c3oqwm3y++kOCCb0WPDw8vEm86klGWVVGL2rj4eHh7eJd8Uli7sjYrNfAxcPDw9vFqzYpxuN1vuSKh4eHdzKv2hToXRvJhbTkYsDDw8PbxMvDdF7ueEsXDw8P72RedYSWh/WhGvDw8PA28UaKqK60jq/A4uHh4e3l9Rah8gsgL3rzfA8PDw8v4P3GwcPDw8PDw8PDw8PDw8PDw8PDw3sA7x8NlvZJ36kpkQAAAABJRU5ErkJggg=="

    public static func qrPage(remoteImage: String?) -> String {
        let remote = remoteImage.map {
            "<p>Our seed list is on the library's site:</p><p><img id=\"remote\" width=\"222\" height=\"222\" alt=\"Seed list\" src=\"\($0)\"></p>"
        } ?? ""
        return """
            <!DOCTYPE html><html><body style="margin:0;background:#ece8df;font:17px/1.5 -apple-system, sans-serif;color:#2c2c2c">
            <div style="margin:16px;background:#fff;padding:20px">
            <h2 style="margin-top:0;color:#2b674d">Spring offers at Lindenmoor</h2>
            <p>Scan to pay for a pre-order:</p>
            <img width="222" height="222" alt="Pay" src="data:image/png;base64,\(qrCodeBase64)">
            \(remote)
            <p>Thanks for growing with us.</p>
            </div></body></html>
            """
    }

    static let qrReplyUID: UInt32 = 212
    static let linksMessageUID: UInt32 = 213

    private static func linksSample() -> Message {
        let garden = Participant(address: "hello@lindenmoor.example", claimedName: "Lindenmoor Garden Centre")
        var message = msg("links-1", from: garden, to: [me], subject: "Spring offers at Lindenmoor",
            body: "Spring offers, a seed list, and a short survey on what you grow.",
            minutesAgo: 3 * 24 * 60 + 600, seen: false,
            attachments: [MessageAttachment(filename: "pre-order-qr.png", mimeType: "image/png", partID: qrAttachmentPart)],
            uid: linksMessageUID)
        message.hasHTML = true
        message.kinds = [.formattedText, .pictures]
        message.designed = designed(html: linksPage)
        return message
    }

    /// The email behind `linksSample`: one link of each kind the marks and the
    /// link panel tell apart, and the QR code inline as well as attached.
    static let linksPage = """
        <html><body style="margin:0;background:#ece8df;font:16px/1.6 sans-serif;color:#2c2c2c">
        <div style="max-width:560px;margin:24px auto;background:#ffffff;padding:32px">
        <h2 style="margin-top:0;color:#2b674d">Spring offers at Lindenmoor</h2>
        <p>Our winter trail friends at <a href="https://fernweh.example/winter">Fernweh Outfitters</a> have a route guide, and our own seed list is at <a href="https://lindenmoor-offers.example/spring">the spring offers page</a>.</p>
        <p>Questions about an order? See <a href="https://claims-desk.example/refund">lindenmoor.example/orders</a>.</p>
        <p>Last year's planting calendar is still <a href="https://allotment-notes.example/wp-content/uploads/calendar.html">on the old club site</a>.</p>
        <p>Swap seeds with other growers at <a href="https://eur01.safelinks.protection.outlook.com/?url=https%3A%2F%2Fseedswap.example%2Fspring&data=05%7C02%7C">the seed swap</a>.</p>
        <p>Tell us what you grow in <a href="https://docs.google.com/forms/d/e/demo/viewform">our short survey</a>.</p>
        <p>Last call for <a href="https://tiny-offer.example/claim" style="font-size:1px;color:transparent">claim your free seed packet</a> orders.</p>
        <a href="https://pay-portal.example/q"><img src="data:image/png;base64,\(buttonImageBase64)" width="96" height="28"></a>
        <p>Scan to pay for a pre-order:</p>
        <img src="data:image/png;base64,\(qrCodeBase64)" width="222" height="222">
        <img src="https://img.lindenmoor.example/spring-beds.jpg" width="496" height="160" alt="Spring beds">
        <img src="https://pixel.lindenmoor-offers.example/open.gif" width="1" height="1">
        <img src="https://img.lindenmoor.example/seen.png" style="display:none">
        <img src="https://img.lindenmoor.example/banner.png?to=\(account.emailAddress)" width="496" height="60">
        </div></body></html>
        """

    private static let buttonImageBase64 = "iVBORw0KGgoAAAANSUhEUgAAAGAAAAAcCAIAAAARGi3VAAAAQElEQVR42u3QMQ0AAAgDsPlBCzrw7wAHPLxNqqCpaQ5RIEiQIEGCBAkShCBBggQJEiRIEIIECRIkSJAgQQgS9LPgVyYIBm+ZEAAAAABJRU5ErkJggg=="

    private static func qrSamples() -> [Message] {
        let garden = Participant(address: "hello@lindenmoor.example", claimedName: "Lindenmoor Garden Centre")
        return [
            msg("qr-2", from: me, to: [garden], subject: "Re: Spring offers at Lindenmoor",
                body: "Is this your code? It came on a flyer.",
                minutesAgo: 3, inReplyTo: "links-1", references: ["links-1"],
                attachments: [MessageAttachment(filename: "flyer-qr.png", mimeType: "image/png", partID: longQRAttachmentPart)],
                uid: qrReplyUID),
        ]
    }

    static let attachmentFiles: [(attachment: MessageAttachment, data: Data)] = [
        (MessageAttachment(filename: "invoice.pdf.exe", mimeType: "application/octet-stream", partID: "files-exe"), Data([0x4D, 0x5A, 0x90, 0x00])),
        (MessageAttachment(filename: "scan.pdf", mimeType: "application/pdf", partID: "files-scan"), Data([0x4D, 0x5A, 0x90, 0x00])),
        (MessageAttachment(filename: "Lisbon.zip", mimeType: "application/zip", partID: "files-zip"), Data(base64Encoded: "UEsDBBQAAAAAANFCiV02KOb0GwAAABsAAAAUAAAATGlzYm9uL2l0aW5lcmFyeS50eHREYXkgMTogQWxmYW1hCkRheSAyOiBCZWxlbQpQSwMEFAAAAAAA0UKJXR1gzvMRAAAAEQAAABIAAABMaXNib24vcGFja2luZy50eHRQYXNzcG9ydApDaGFyZ2VyClBLAQIUAxQAAAAAANFCiV02KOb0GwAAABsAAAAUAAAAAAAAAAAAAACAAQAAAABMaXNib24vaXRpbmVyYXJ5LnR4dFBLAQIUAxQAAAAAANFCiV0dYM7zEQAAABEAAAASAAAAAAAAAAAAAACAAU0AAABMaXNib24vcGFja2luZy50eHRQSwUGAAAAAAIAAgCCAAAAjgAAAAAA") ?? Data()),
        (MessageAttachment(filename: "itinerary.html", mimeType: "text/html", partID: "files-html"), Data(attachmentPage.utf8)),
        (MessageAttachment(filename: "budget.xlsm", mimeType: "application/vnd.ms-excel.sheet.macroEnabled.12", partID: "files-xlsm"), Data([0x50, 0x4B, 0x03, 0x04])),
        (MessageAttachment(filename: "forwarded.eml", mimeType: "message/rfc822", partID: "files-eml"), Data("From: agency@example.com\r\nSubject: Booking\r\n\r\nYour booking is confirmed.\r\n".utf8)),
        (MessageAttachment(filename: "menu.pdf", mimeType: "application/pdf", partID: "files-menu"), Data(menuPDF.utf8)),
        (MessageAttachment(filename: "booking.mht", mimeType: "multipart/related", partID: "files-mht"), Data()),
    ]

    private static let menuPDF = """
    %PDF-1.1
    1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj
    2 0 obj<</Type/Pages/Kids[3 0 R]/Count 1>>endobj
    3 0 obj<</Type/Page/Parent 2 0 R/MediaBox[0 0 200 100]>>endobj
    trailer<</Root 1 0 R>>
    %%EOF
    """

    private static let attachmentPage = """
    <html><body style="font-family: -apple-system; padding: 16px">
    <h2>Lisbon, 12 to 15 May</h2>
    <p>Flight TP 1351 leaves at 09:40. Check in at the <a href="https://airline.example/check-in">airline's site</a>.</p>
    <p>Hotel: <a href="https://riverside-library.example/rooms">Casa do Rio</a>, two nights.</p>
    <img src="https://images.example/lisbon.jpg" alt="Lisbon" width="240" height="120">
    </body></html>
    """

    private static func attachmentSample() -> Message {
        msg("files-1", from: maya, to: [me], subject: "Files for the trip",
            body: "Here's everything for Lisbon. The invoice came from the agency.",
            minutesAgo: 1, seen: false, attachments: attachmentFiles.map(\.attachment), uid: 214)
    }

    private static func warningSamples() -> [Message] {
        let brand = Participant(address: "security@paypal-account-check.example", claimedName: "PayPal Security")
        let start = Date().addingTimeInterval(24 * 3600)
        let utc = DateFormatter()
        utc.locale = Locale(identifier: "en_US_POSIX")
        utc.timeZone = TimeZone(identifier: "UTC")
        utc.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        var review = msg("brand-call-1", from: brand, to: [me], subject: "Invitation: Account review call",
            body: "", minutesAgo: 20, seen: false, uid: 211)
        review.invite = InviteParser.parse(iCalendar: [
            "BEGIN:VCALENDAR",
            "VERSION:2.0",
            "METHOD:REQUEST",
            "BEGIN:VEVENT",
            "UID:account-review@paypal-account-check.example",
            "DTSTAMP:\(utc.string(from: Date()))",
            "DTSTART:\(utc.string(from: start))",
            "DTEND:\(utc.string(from: start.addingTimeInterval(30 * 60)))",
            "SUMMARY:Account review call",
            "URL:https://zoom.us/j/4471",
            "ORGANIZER;CN=PayPal Security:mailto:\(brand.address)",
            "ATTENDEE;PARTSTAT=NEEDS-ACTION;RSVP=TRUE:mailto:\(me.address)",
            "END:VEVENT",
            "END:VCALENDAR",
        ].joined(separator: "\r\n") + "\r\n")
        return [
            msg("forged-1", from: Participant(address: me.address, claimedName: "DocuSign"), to: [me],
                subject: "Please sign: lease renewal",
                body: "Your lease renewal is waiting for your signature. It expires tonight.",
                minutesAgo: 3, seen: false, uid: 209),
            msg("brand-1", from: brand, to: [me], subject: "Your account is limited",
                body: "We noticed unusual activity. Confirm your details within 24 hours to keep your account.",
                minutesAgo: 12, seen: false, uid: 210),
            review,
        ]
    }
}
#endif
