// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import XCTest
import ZirbeTrust
@testable import ZirbeCore

@MainActor
final class ShownNamesTests: XCTestCase {
    private let account = Account(emailAddress: "me@example.com", displayName: "Sam Rivera", imapHost: "imap.example.com", smtpHost: "smtp.example.com")

    private func trust(accepting accepted: [String: String] = [:], book: [(address: String, name: String?)] = []) -> Trust {
        Trust(
            lists: TrustLists(knownSenders: accepted.map { KnownSender(entry: $0.key, name: $0.value) }),
            book: book,
            accounts: [TrustAccount(address: account.emailAddress, name: account.displayName ?? "", aliases: account.aliases)]
        )
    }

    private func message(from: Participant, to: [Participant] = [], cc: [Participant] = []) -> Message {
        Message(
            messageID: "<a@x>",
            subject: "Sign this",
            from: from,
            to: to,
            cc: cc,
            date: Date(timeIntervalSince1970: 60),
            flags: [.seen]
        )
    }

    private func thread(_ messages: [Message]) -> ZirbeCore.Thread {
        ZirbeCore.Thread(id: "mid:<a@x>", subject: "Sign this", messages: messages, participants: [], lastActivity: messages.last?.date)
    }

    func testAPersonIsNamedByTheAcceptedNameThenTheBookThenNothing() async {
        let suite = "ShownNamesTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let book = FakeAddressBook()
        let center = TrustCenter(lists: TrustListsStore(defaults: defaults), book: book)
        center.lists.lists.acceptName(address: "ana@example.com", name: "Ana Lopez")
        center.lists.lists.acceptName(address: "me@example.com", name: "Someone Else")
        book.people = [
            TrustPerson(address: "ana@example.com", name: "Ana from the Book"),
            TrustPerson(address: "ben@example.net", name: "Ben Okafor"),
        ]
        center.judge([account], in: FakeTrustFacts())
        for _ in 0..<5000 where !center.isSettled {
            try? await Task.sleep(for: .milliseconds(1))
        }

        XCTAssertEqual(Participant(address: "ana@example.com", claimedName: "Ana from Accounts").shownName(in: center), "Ana Lopez")
        XCTAssertEqual(Participant(address: "ben@example.net", claimedName: "PayPal").shownName(in: center), "Ben Okafor")
        XCTAssertEqual(Participant(address: "me@example.com", claimedName: "DocuSign").shownName(in: center), "Sam Rivera")
        XCTAssertNil(Participant(address: "docs.signing@gmail.com", claimedName: "DocuSign").shownName(in: center))
        XCTAssertEqual(Participant(address: "docs.signing@gmail.com", claimedName: "DocuSign").shown(in: center), "docs.signing@gmail.com")
        XCTAssertEqual(
            Set(center.shownNames.map { "\($0.address)=\($0.name)" }),
            ["ana@example.com=Ana Lopez", "ben@example.net=Ben Okafor", "me@example.com=Sam Rivera"]
        )
    }

    func testAnUnnamedAddressIsShownWithItsHiddenCharactersWrittenOut() {
        let person = Participant(address: "j\u{043E}\u{200B}e@\u{0430}pple.com", claimedName: "Apple")
        XCTAssertEqual(person.shown(by: trust()), "j<U+043E><U+200B>e@xn--pple-43d.com")
    }

    func testAnInvitationsOrganizerIsNamedByTheSameRule() {
        let names = trust(accepting: ["ana@example.com": "Ana Lopez"])
        XCTAssertEqual(Invite.Attendee(claimedName: "Ana from Accounts", address: "ana@example.com").shown(by: names), "Ana Lopez")
        XCTAssertEqual(Invite.Attendee(claimedName: "PayPal", address: "pay@gmail.com").shown(by: names), "pay@gmail.com")
    }

    func testReplyRecipientsAreWrittenWithTheNamesShownNeverTheNamesClaimed() {
        let latest = message(
            from: Participant(address: "docs.signing@gmail.com", claimedName: "DocuSign"),
            to: [Participant(address: "me@example.com", claimedName: "Me"), Participant(address: "ben@example.net", claimedName: "Ben from Sales")],
            cc: [Participant(address: "ana@example.com", claimedName: "Ana from Accounts")]
        )
        let names = trust(accepting: ["ana@example.com": "Ana Lopez"], book: [(address: "ben@example.net", name: "Ben Okafor")])

        let (to, cc) = ReplyBuilder.replyAllRecipients(to: thread([latest]), as: account, names: names)

        XCTAssertEqual(to, [Participant(address: "docs.signing@gmail.com"), Participant(address: "ben@example.net", claimedName: "Ben Okafor")])
        XCTAssertEqual(cc, [Participant(address: "ana@example.com", claimedName: "Ana Lopez")])
        let draft = OutgoingDraft.reply(to: thread([latest]), as: account, to: to, cc: cc, body: "Done", sentAt: Date(timeIntervalSince1970: 120))
        XCTAssertEqual(draft.outgoingMessage.to.map(\.name), [nil, "Ben Okafor"])
        XCTAssertEqual(draft.outgoingMessage.cc.map(\.name), ["Ana Lopez"])
        XCTAssertEqual(draft.outgoingMessage.from.name, "Sam Rivera")
    }

    func testAReplyToAListIsWrittenToItsPostingAddressWithoutTheListsName() {
        var post = message(from: Participant(address: "ana@example.com", claimedName: "Ana"))
        post.mailingList = MailingList(id: "hiking.lists.example.org", name: "PayPal Security", post: "hiking@lists.example.org")
        let (to, cc) = ReplyBuilder.replyAllRecipients(to: thread([post]), as: account, names: trust())
        XCTAssertEqual(to, [Participant(address: "hiking@lists.example.org")])
        XCTAssertEqual(cc, [])
    }

    func testAReactionGoesToTheNamesShown() {
        let latest = message(
            from: Participant(address: "ana@example.com", claimedName: "Ana from Accounts"),
            to: [Participant(address: "me@example.com")]
        )
        let draft = OutgoingDraft.reaction(
            to: latest, in: thread([latest]), as: account, emoji: "\u{1F44D}",
            names: trust(accepting: ["ana@example.com": "Ana Lopez"])
        )
        XCTAssertEqual(draft.outgoingMessage.to.map(\.name), ["Ana Lopez"])
    }

    func testAForwardAndAQuoteNameThePeopleByTheNamesShown() {
        var original = message(
            from: Participant(address: "docs.signing@gmail.com", claimedName: "DocuSign"),
            to: [Participant(address: "ana@example.com", claimedName: "Ana from Accounts")]
        )
        original.bodyText = "Please sign."
        let named = original.named(by: trust(accepting: ["ana@example.com": "Ana Lopez"]))

        let forwarded = QuotedText.forwardBody("", forwarding: named)
        XCTAssertTrue(forwarded.contains("From: docs.signing@gmail.com\n"), forwarded)
        XCTAssertTrue(forwarded.contains("To: Ana Lopez <ana@example.com>"), forwarded)
        XCTAssertFalse(forwarded.contains("DocuSign"), forwarded)
        XCTAssertFalse(QuotedText.quoteTrailer(for: named).contains("DocuSign"))
    }

    private func arrival(_ name: String?, _ address: String?) -> NewMailItem {
        NewMailItem(accountID: "me@example.com", threadID: "t1", senderName: name, senderAddress: address, subject: "Sign this")
    }

    private func titles(_ arrivals: [NewMailItem], names: Trust) -> [String] {
        guard case let .items(banners) = NewMailNotification.plan(for: arrivals, names: names) else { return [] }
        return banners.map(\.title)
    }

    func testANotificationNamesAnUnknownSenderByItsAddress() {
        XCTAssertEqual(titles([arrival("DocuSign", "docs.signing@gmail.com")], names: trust()), ["docs.signing@gmail.com"])
    }

    func testANotificationNamesAKnownSenderByTheAcceptedName() {
        let names = trust(accepting: ["ana@example.com": "Ana Lopez"])
        XCTAssertEqual(titles([arrival("Ana from Accounts", "ana@example.com")], names: names), ["Ana Lopez"])
    }

    func testANotificationShowsAnUnknownAddressEncodedAndVisible() {
        XCTAssertEqual(
            titles([arrival("Apple", "j\u{043E}\u{200B}e@\u{0430}pple.com")], names: trust()),
            ["j<U+043E><U+200B>e@xn--pple-43d.com"]
        )
    }

    func testANotificationWithoutAnAddressKeepsTheSendersName() {
        XCTAssertEqual(titles([arrival("Someone", nil)], names: trust()), ["Someone"])
    }

    func testInitialsComeFromTheShownNameElseOneLetterOfTheAddress() {
        XCTAssertEqual(Monogram.initials(shownName: "Ana Lopez", address: "docs.signing@gmail.com"), "AL")
        XCTAssertEqual(Monogram.initials(shownName: nil, address: "docs.signing@gmail.com"), "D")
        XCTAssertEqual(Monogram.initials(shownName: nil, address: "...@example.com"), "E")
    }
}

final class ShownNameSearchTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("zirbe-names-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testASenderIsFoundByTheNameItClaimsTheNameShownAndItsAddress() async throws {
        let store = try MailStore(path: directory.appendingPathComponent("mail.sqlite").path)
        let account = Account(emailAddress: "me@x.com", imapHost: "imap.x.com", smtpHost: "smtp.x.com")
        try await store.upsert(account)
        let signing = Message(
            messageID: "<a@x>", uid: 1, subject: "Sign this",
            from: Participant(address: "docs.signing@gmail.com", claimedName: "DocuSign"),
            date: Date(timeIntervalSince1970: 60), flags: [.seen]
        )
        let lunch = Message(
            messageID: "<b@x>", uid: 2, subject: "Lunch",
            from: Participant(address: "ana@example.com", claimedName: "Ana from Accounts"),
            date: Date(timeIntervalSince1970: 120), flags: [.seen]
        )
        try await store.save([signing, lunch], accountID: account.id, mailboxName: "INBOX")
        try await store.rethread(accountID: account.id)
        let names = [(address: "ana@example.com", name: "Ana Lopez")]

        func subjects(_ query: String) async throws -> [String] {
            try await store.searchThreads(accountID: account.id, query: query, names: names).map(\.subject)
        }
        let claimed = try await subjects("docusign")
        let shown = try await subjects("lopez")
        let shownAndSubject = try await subjects("lop lunch")
        let address = try await subjects("docs.signing")
        let neither = try await subjects("lopez sign")
        XCTAssertEqual(claimed, ["Sign this"])
        XCTAssertEqual(shown, ["Lunch"])
        XCTAssertEqual(shownAndSubject, ["Lunch"])
        XCTAssertEqual(address, ["Sign this"])
        XCTAssertEqual(neither, [])
    }
}

extension Trust {
    static let unnamed = Trust(lists: TrustLists(), book: [], accounts: [])
}
