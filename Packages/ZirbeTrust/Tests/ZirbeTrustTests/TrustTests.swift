// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import XCTest
@testable import ZirbeTrust

private let now = 1_800_000_000.0
private let day = 86_400.0

private func person(_ name: String?, _ address: String) -> TrustPerson {
    TrustPerson(address: address, name: name)
}

private func message(_ from: TrustPerson, _ to: [TrustPerson]) -> TrustMessage {
    TrustMessage(from: from, to: to, subject: "Sign this", date: now)
}

private func conversation(_ message: TrustMessage) -> TrustConversation {
    TrustConversation(id: "<a@x>", members: message.to + [message.from].compactMap { $0 }, messages: [message])
}

private func keyed(_ conversation: TrustConversation, _ id: String) -> TrustConversation {
    var conversation = conversation
    conversation.id = id
    return conversation
}

private let accounts = [TrustAccount(address: "me@example.com", name: "Sam Rivera", aliases: ["sam@example.net"])]

private func accepting(_ address: String, _ name: String) -> TrustLists {
    var lists = TrustLists()
    lists.acceptName(address: address, name: name)
    return lists
}

private func replyFrom(_ address: String, _ subject: String, _ daysAgo: Double) -> TrustMessage {
    var post = message(person("Billing", address), [person(nil, "me@example.com")])
    post.subject = subject
    post.date = now - daysAgo * day
    return post
}

private func sent(_ to: String, _ subject: String, _ daysAgo: Double) -> TrustMessage {
    var post = message(person(nil, "me@example.com"), [person(nil, to)])
    post.inSent = true
    post.subject = subject
    post.date = now - daysAgo * day
    return post
}

private func forgedThenReplied(inSent: Bool) -> [TrustConversation] {
    var forged = message(person("DocuSign", "me@example.com"), [person(nil, "cy@stranger.example")])
    forged.subject = "Please sign"
    forged.inSent = inSent
    return [conversation(forged), keyed(conversation(replyFrom("cy@stranger.example", "Re: Invoice", 1)), "<b@x>")]
}

private func signingAndGreeting() -> [TrustConversation] {
    var signing = replyFrom("ana@vendor.example", "Sign this", 2)
    signing.from = person("DocuSign", "ana@vendor.example")
    var greeting = replyFrom("ANA@vendor.example", "Hello", 1)
    greeting.from = person("Ana", "ANA@vendor.example")
    return [conversation(signing), keyed(conversation(greeting), "<b@x>")]
}

private func draft(to: String, subject: String = "Sign this") -> TrustMessage {
    var draft = message(person("Sam", "me@example.com"), [person(nil, to)])
    draft.inDrafts = true
    draft.subject = subject
    return draft
}

final class TrustTests: XCTestCase {
    func testAnAcceptedNameComesBeforeTheAddressBook() {
        let trust = Trust(lists: accepting("ana@example.com", "Ana Lopez"), book: [(address: "ana@example.com", name: "Ana L.")])
        XCTAssertEqual(trust.name(for: "Ana@Example.com"), "Ana Lopez")
    }

    func testAnAddressOnlyInTheBookHasTheBookName() {
        let trust = Trust(lists: TrustLists(), book: [(address: "ben@example.com", name: "Ben Okafor")])
        XCTAssertEqual(trust.name(for: "ben@example.com"), "Ben Okafor")
    }

    func testAnAddressInNeitherHasNoName() throws {
        var lists = TrustLists()
        try lists.know("cy@example.com")
        let trust = Trust(lists: lists, book: [(address: "dee@example.com", name: nil)])
        XCTAssertNil(trust.name(for: "cy@example.com"))
        XCTAssertNil(trust.name(for: "dee@example.com"))
        XCTAssertNil(trust.name(for: "docs.signing@gmail.com"))
    }

    func testJudgingDropsTheNameASenderClaims() throws {
        let docusign = person("DocuSign", "docs.signing@gmail.com")
        let conversations = [conversation(message(docusign, [person("Sam", "me@example.com")]))]
        var trust = Trust(lists: TrustLists(), book: [])
        let judged = judge(conversations, trust: &trust, accounts: accounts)
        let from = try XCTUnwrap(judged[0].messages[0].from)
        XCTAssertNil(from.name)
        XCTAssertEqual(from.claimed, "DocuSign")
        XCTAssertEqual(from.display, "docs.signing@gmail.com")
        let member = try XCTUnwrap(judged[0].members.first { $0.address == "docs.signing@gmail.com" })
        XCTAssertEqual(member.display, "docs.signing@gmail.com")
    }

    func testJudgingNamesPeopleFromTheAcceptedNameAndTheBook() throws {
        var post = message(person("Ana from Accounts", "ana@example.com"), [person("Benny", "ben@example.com")])
        post.cc = [person("Cy", "cy@example.com")]
        post.replyTo = [person("Ana Desk", "ana@example.com")]
        var trust = Trust(lists: accepting("ana@example.com", "Ana Lopez"), book: [(address: "ben@example.com", name: "Ben Okafor")])
        let message = judge([conversation(post)], trust: &trust, accounts: accounts)[0].messages[0]
        XCTAssertEqual(try XCTUnwrap(message.from).display, "Ana Lopez")
        XCTAssertEqual(message.to[0].display, "Ben Okafor")
        XCTAssertEqual(message.to[0].claimed, "Benny")
        XCTAssertEqual(message.cc[0].display, "cy@example.com")
        XCTAssertEqual(message.replyTo[0].display, "Ana Lopez")
    }

    func testTheAccountKeepsItsOwnName() throws {
        let post = message(person("Sammy", "me@example.com"), [person("Old Name", "SAM@example.net")])
        var trust = Trust(lists: TrustLists(), book: [])
        let message = judge([conversation(post)], trust: &trust, accounts: accounts)[0].messages[0]
        XCTAssertEqual(try XCTUnwrap(message.from).display, "Sam Rivera")
        XCTAssertEqual(message.to[0].display, "Sam Rivera")
    }

    func testJudgingRenamesAnInvitationOrganizerAndAttendees() throws {
        var post = message(person(nil, "ana@example.com"), [])
        post.invite = TrustInvite(
            organizer: person("IT Department", "it@example.org"),
            attendees: [person("Ben", "ben@example.com"), person("Dee", "dee@example.com")]
        )
        var trust = Trust(lists: TrustLists(), book: [(address: "ben@example.com", name: "Ben Okafor")])
        let invite = try XCTUnwrap(judge([conversation(post)], trust: &trust, accounts: accounts)[0].messages[0].invite)
        let organizer = try XCTUnwrap(invite.organizer)
        XCTAssertEqual(organizer.display, "it@example.org")
        XCTAssertEqual(organizer.claimed, "IT Department")
        XCTAssertEqual(invite.attendees[0].name, "Ben Okafor")
        XCTAssertEqual(invite.attendees[0].claimed, "Ben")
        XCTAssertNil(invite.attendees[1].name)
        XCTAssertEqual(invite.attendees[1].claimed, "Dee")
    }

    func testANotificationNamesAnUnknownSenderByItsAddress() {
        let trust = Trust(lists: TrustLists(), book: [])
        XCTAssertEqual(senderOf(address: "docs.signing@gmail.com", sender: "DocuSign", trust: trust), "docs.signing@gmail.com")
    }

    func testANotificationNamesAKnownSenderByTheAcceptedName() {
        let trust = Trust(lists: accepting("ana@example.com", "Ana Lopez"), book: [])
        XCTAssertEqual(senderOf(address: "ana@example.com", sender: "Ana from Accounts", trust: trust), "Ana Lopez")
    }

    func testANotificationShowsAnUnknownAddressEncodedAndVisible() {
        let trust = Trust(lists: TrustLists(), book: [])
        XCTAssertEqual(
            senderOf(address: "j\u{043E}\u{200B}e@\u{0430}pple.com", sender: "Apple", trust: trust),
            "j<U+043E><U+200B>e@xn--pple-43d.com"
        )
    }

    func testANotificationWithoutAnAddressKeepsTheArrivalSender() {
        let trust = Trust(lists: TrustLists(), book: [])
        XCTAssertEqual(senderOf(address: nil, sender: "Someone", trust: trust), "Someone")
    }

    func testKnownSendersFavoritesAndTheBookAreKnown() throws {
        var lists = TrustLists()
        try lists.know("ana@example.com")
        try lists.favor("example.org")
        lists.favorites.append("gmail.com")
        let trust = Trust(lists: lists, book: [(address: "ben@example.net", name: nil)])
        XCTAssertTrue(trust.knows("Ana@example.com"))
        XCTAssertTrue(trust.knows("cy@example.org"))
        XCTAssertTrue(trust.knows("BEN@example.net"))
        XCTAssertFalse(trust.knows("anyone@gmail.com"))
        XCTAssertFalse(trust.knows("dee@example.com"))
    }

    func testAFakeReplyIsWarnedUntilItsSenderIsKnown() throws {
        let conversations = [conversation(replyFrom("billing@vendor.example", "Re: Invoice", 1))]
        var trust = Trust(lists: TrustLists(), book: [])
        var judged = judge(conversations, trust: &trust, accounts: accounts)
        XCTAssertEqual(judged[0].messages[0].warnings, [.fakeReply])
        XCTAssertFalse(judged[0].known)

        var lists = TrustLists()
        try lists.know("billing@vendor.example")
        trust = Trust(lists: lists, book: [])
        judged = judge(conversations, trust: &trust, accounts: accounts)
        XCTAssertTrue(judged[0].messages[0].warnings.isEmpty)
        XCTAssertTrue(judged[0].known)
    }

    func testAConversationTheUserWroteInIsKnownAndTheSenderIsNot() {
        var answered = conversation(replyFrom("ana@vendor.example", "Re: Quote", 3))
        answered.messages.append(sent("ana@vendor.example", "Re: Quote", 2))
        var next = message(person(nil, "ana@vendor.example"), [person(nil, "me@example.com")])
        next.subject = "New quote"
        var trust = Trust(lists: TrustLists(), book: [])
        let judged = judge([answered, keyed(conversation(next), "<b@x>")], trust: &trust, accounts: accounts)
        XCTAssertTrue(judged[0].known)
        XCTAssertTrue(judged[1].messages[0].warnings.isEmpty)
        XCTAssertFalse(judged[1].known)
    }

    func testSomeoneTheUserWroteToKeepsTheFakeReplyWarningAwayAndIsNotKnown() {
        let conversations = [
            keyed(conversation(sent("Ana@Vendor.example", "Hello", 3)), "<b@x>"),
            conversation(replyFrom("ana@vendor.example", "Re: Invoice", 1)),
        ]
        var trust = Trust(lists: TrustLists(), book: [])
        let judged = judge(conversations, trust: &trust, accounts: accounts)
        XCTAssertTrue(judged[1].messages[0].warnings.isEmpty)
        XCTAssertFalse(judged[1].known)
    }

    func testADomainLikeOneInTheAddressBookIsWarned() {
        var post = replyFrom("ana@comtoso.example", "Invoice", 1)
        post.from = person("Ana Lopez", "ana@comtoso.example")
        var trust = Trust(lists: TrustLists(), book: [(address: "ana@contoso.example", name: "Ana Lopez")])
        let judged = judge([conversation(post)], trust: &trust, accounts: accounts)
        XCTAssertEqual(judged[0].messages[0].warnings, [.lookAlike(domain: "comtoso.example", like: "contoso.example")])
    }

    func testADomainLikeAnApprovedSiteIsWarned() throws {
        var lists = TrustLists()
        try lists.approve("northwind.example")
        var trust = Trust(lists: lists, book: [])
        let judged = judge([conversation(replyFrom("billing@northwlnd.example", "Invoice", 1))], trust: &trust, accounts: accounts)
        XCTAssertEqual(judged[0].messages[0].warnings, [.lookAlike(domain: "northwlnd.example", like: "northwind.example")])
        XCTAssertEqual(trust.targets.lookAlike("northwlnd.example"), "northwind.example")
    }

    func testAWarningJudgesTheNameTheSenderClaims() {
        var post = replyFrom("docs.signing@gmail.com", "Sign this", 1)
        post.from = person("DocuSign", "docs.signing@gmail.com")
        var trust = Trust(lists: TrustLists(), book: [])
        let judged = judge([conversation(post)], trust: &trust, accounts: accounts)
        XCTAssertEqual(judged[0].messages[0].warnings, [.brand(brand: "DocuSign", domain: "gmail.com")])
    }

    func testOnlyTheEarliestMessageFromAnAddressIsItsFirst() {
        let conversations = [
            conversation(replyFrom("ana@vendor.example", "Later", 1)),
            keyed(conversation(replyFrom("ANA@vendor.example", "Earlier", 5)), "<b@x>"),
        ]
        var trust = Trust(lists: TrustLists(), book: [])
        let judged = judge(conversations, trust: &trust, accounts: accounts)
        XCTAssertFalse(judged[0].messages[0].firstFrom)
        XCTAssertTrue(judged[1].messages[0].firstFrom)
    }

    func testMessagesSharingTheEarliestDateAreAllFirst() {
        let earlier = replyFrom("ana@vendor.example", "One", 5)
        var same = replyFrom("ana@vendor.example", "Two", 1)
        same.date = earlier.date
        var trust = Trust(lists: TrustLists(), book: [])
        let judged = judge([conversation(earlier), keyed(conversation(same), "<b@x>")], trust: &trust, accounts: accounts)
        XCTAssertTrue(judged[0].messages[0].firstFrom)
        XCTAssertTrue(judged[1].messages[0].firstFrom)
    }

    func testAPrivateReplyToTheUsersPostIsNeitherKnownNorAFakeReply() {
        var post = sent("hiking@lists.example", "Trail day", 3)
        post.isListMail = true
        var reply = conversation(replyFrom("cy@stranger.example", "Re: Trail day", 1))
        reply.messages.insert(post, at: 0)
        reply.startsWithContext = true
        var trust = Trust(lists: TrustLists(), book: [])
        let judged = judge([reply], trust: &trust, accounts: accounts)
        XCTAssertTrue(judged[0].messages[1].warnings.isEmpty)
        XCTAssertFalse(judged[0].known)
    }

    func testAContextMessageFromAKnownSenderDoesNotVouch() throws {
        var lists = TrustLists()
        try lists.know("ana@friends.example")
        var post = replyFrom("ana@friends.example", "Trail day", 3)
        post.isListMail = true
        var reply = conversation(replyFrom("cy@stranger.example", "Trail day", 1))
        reply.messages.insert(post, at: 0)
        reply.startsWithContext = true
        var trust = Trust(lists: lists, book: [])
        XCTAssertFalse(judge([reply], trust: &trust, accounts: accounts)[0].known)
    }

    func testAConversationTheUserWroteInIsUnknownWhileAMessageHasAWarning() {
        var answered = conversation(replyFrom("ana@comtoso.example", "Invoice", 3))
        answered.messages.append(sent("ana@comtoso.example", "Re: Invoice", 2))
        var trust = Trust(lists: TrustLists(), book: [(address: "ana@contoso.example", name: "Ana Lopez")])
        let judged = judge([answered], trust: &trust, accounts: accounts)
        XCTAssertFalse(judged[0].messages[0].warnings.isEmpty)
        XCTAssertFalse(judged[0].known)
    }

    func testMailFromTheUsersAddressHeldOnlyInTheInboxIsNotTheUsers() {
        var trust = Trust(lists: TrustLists(), book: [])
        let judged = judge(forgedThenReplied(inSent: false), trust: &trust, accounts: accounts)
        XCTAssertFalse(judged[0].known)
        XCTAssertEqual(judged[0].messages[0].warnings, [.brand(brand: "DocuSign", domain: "example.com")])
        XCTAssertEqual(judged[1].messages[0].warnings, [.fakeReply])
    }

    func testMailFromTheUsersAddressWithACopyInSentIsTheUsers() {
        var trust = Trust(lists: TrustLists(), book: [])
        let judged = judge(forgedThenReplied(inSent: true), trust: &trust, accounts: accounts)
        XCTAssertTrue(judged[0].known)
        XCTAssertTrue(judged[0].messages[0].warnings.isEmpty)
        XCTAssertTrue(judged[1].messages[0].warnings.isEmpty)
    }

    func testANameKnownAtOtherAddressesListsThem() {
        var lists = accepting("prasad@work.example", "Prasad Kondhare")
        lists.acceptName(address: "ana@example.com", name: "Ana Lopez")
        let trust = Trust(lists: lists, book: [
            (address: "prasad@home.example", name: "prasad kondhare "),
            (address: "PRASAD@work.example", name: "Prasad Kondhare"),
        ])
        XCTAssertEqual(trust.namedElsewhere(name: " Prasad Kondhare", address: "prasad@new.example"), ["prasad@home.example", "prasad@work.example"])
        XCTAssertEqual(trust.namedElsewhere(name: "Prasad Kondhare", address: "Prasad@Work.example"), ["prasad@home.example"])
        XCTAssertTrue(trust.namedElsewhere(name: "Nobody", address: "x@example.com").isEmpty)
    }

    func testASendersWarningsAnywhereAreKeptForItsAddressAndItsDomain() {
        let brand = SenderWarning.brand(brand: "DocuSign", domain: "vendor.example")
        var trust = Trust(lists: TrustLists(), book: [])
        let judged = judge(signingAndGreeting(), trust: &trust, accounts: accounts)
        XCTAssertTrue(judged[1].messages[0].warnings.isEmpty)
        XCTAssertEqual(trust.warnings(forEntry: "Ana@Vendor.example"), [brand])
        XCTAssertEqual(trust.warnings(forEntry: "vendor.example"), [brand])
        XCTAssertTrue(trust.warnings(forEntry: "ben@vendor.example").isEmpty)
        XCTAssertTrue(trust.warnings(forEntry: "other.example").isEmpty)
    }

    func testAKnownSenderHasNoWarningsAnywhere() throws {
        var lists = TrustLists()
        try lists.know("ana@vendor.example")
        var trust = Trust(lists: lists, book: [])
        _ = judge(signingAndGreeting(), trust: &trust, accounts: accounts)
        XCTAssertTrue(trust.warnings(forEntry: "ana@vendor.example").isEmpty)
        XCTAssertTrue(trust.warnings(forEntry: "vendor.example").isEmpty)
    }

    func testAConversationTheUserOnlyDraftedIsKnownAndItsDraftIsNotTheUsers() {
        let conversations = [
            conversation(draft(to: "ana@vendor.example", subject: "Lunch")),
            keyed(conversation(replyFrom("ana@vendor.example", "Re: Invoice", 1)), "<b@x>"),
        ]
        var trust = Trust(lists: TrustLists(), book: [])
        let judged = judge(conversations, trust: &trust, accounts: accounts)
        XCTAssertTrue(judged[0].known)
        XCTAssertEqual(judged[1].messages[0].warnings, [.fakeReply])
    }

    func testAnUnsentReplyInAStrangersConversationDoesNotMakeItKnown() {
        var stranger = conversation(replyFrom("cy@stranger.example", "Offer", 2))
        var reply = draft(to: "cy@stranger.example", subject: "Re: Offer")
        reply.date = now - day
        stranger.messages.append(reply)
        var trust = Trust(lists: TrustLists(), book: [])
        XCTAssertFalse(judge([stranger], trust: &trust, accounts: accounts)[0].known)
    }

    func testADraftIsNeverNotedAsAFirstMessage() {
        var trust = Trust(lists: TrustLists(), book: [])
        let judged = judge([conversation(draft(to: "ana@vendor.example"))], trust: &trust, accounts: accounts)
        XCTAssertFalse(judged[0].messages[0].firstFrom)
    }

    func testAKnownSendersOwnSiteIsVouchedForWhileItsMailIsClean() throws {
        var lists = TrustLists()
        try lists.know("orders@shop.example")
        try lists.know("friend@gmail.com")
        let trust = Trust(lists: lists, book: [])
        let known = message(person(nil, "orders@shop.example"), [])
        XCTAssertEqual(vouched(message: known, trust: trust), "shop.example")
        var warned = known
        warned.warnings = [.invisible]
        XCTAssertNil(vouched(message: warned, trust: trust))
        XCTAssertNil(vouched(message: message(person(nil, "orders@other.example"), []), trust: trust))
        let free = message(person(nil, "friend@gmail.com"), [])
        XCTAssertFalse(sites(lists: lists, message: free, trust: trust).approves("gmail.com"))
        XCTAssertTrue(sites(lists: lists, message: known, trust: trust).approves("www.shop.example"))
        XCTAssertFalse(sites(lists: lists, message: nil, trust: trust).approves("www.shop.example"))
    }

    func testSomeoneWrittenToIsReadFromTheNewestSentMessagesOnly() {
        let window = Trust.sentWindow
        var conversations = (0..<window).map { index in
            keyed(conversation(sent("friend\(index)@vendor.example", "Hello", Double(index))), "<s\(index)@x>")
        }
        conversations.append(keyed(conversation(sent("Old@Vendor.example", "Hello", Double(window))), "<old@x>"))
        conversations.append(conversation(replyFrom("old@vendor.example", "Re: Invoice", 0.5)))
        conversations.append(keyed(conversation(replyFrom("friend0@vendor.example", "Re: Invoice", 0.5)), "<r@x>"))
        var trust = Trust(lists: TrustLists(), book: [])
        let judged = judge(conversations, trust: &trust, accounts: accounts)
        XCTAssertEqual(window, 300)
        XCTAssertEqual(judged[window + 1].messages[0].warnings, [.fakeReply])
        XCTAssertTrue(judged[window + 2].messages[0].warnings.isEmpty)
    }

    func testAnAccountOwnsItsAddressesIgnoringOnlyASCIICase() {
        let account = TrustAccount(address: " Me@Example.com ", name: "  ", aliases: ["\u{00C9}mile@example.net"])
        XCTAssertTrue(account.owns("me@EXAMPLE.com"))
        XCTAssertTrue(account.owns("\u{00C9}mile@EXAMPLE.net"))
        XCTAssertFalse(account.owns("\u{00E9}mile@example.net"))
        XCTAssertNil(account.me.name)
        XCTAssertEqual(account.me.address, "Me@Example.com")
    }
}
