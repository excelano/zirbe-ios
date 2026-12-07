// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import XCTest
import ZirbeTrust
@testable import ZirbeCore

final class ThreaderTests: XCTestCase {
    // Helper: a message with a date `minutes` after a fixed epoch.
    private func msg(
        id: String,
        inReplyTo: String? = nil,
        references: [String] = [],
        subject: String? = "Lunch",
        from: String = "a@x.com",
        to: [String] = [],
        cc: [String] = [],
        minutes: Int = 0,
        seen: Bool = true,
        reaction: String? = nil
    ) -> Message {
        Message(
            messageID: id,
            inReplyTo: inReplyTo,
            references: references,
            subject: subject,
            from: Participant(address: from),
            to: to.map { Participant(address: $0) },
            cc: cc.map { Participant(address: $0) },
            date: Date(timeIntervalSince1970: TimeInterval(minutes * 60)),
            flags: seen ? [.seen] : [],
            reaction: reaction
        )
    }

    func testMessagesOfEqualDateKeepTheOrderOfTheirFolders() {
        func held(_ id: String, _ mailbox: String?, _ uid: UInt32?, minutes: Int = 5) -> Message {
            Message(messageID: id, uid: uid, inReplyTo: id == "<root>" ? nil : "<root>",
                    references: id == "<root>" ? [] : ["<root>"], subject: "Lunch",
                    from: Participant(address: "a@x.com"), to: [Participant(address: me)],
                    date: Date(timeIntervalSince1970: TimeInterval(minutes * 60)), mailboxName: mailbox)
        }
        let messages = [
            held("<unfiled>", nil, nil),
            held("<zeta>", "Zeta", 1),
            held("<sent>", "Sent", 1),
            held("<archive>", "Archive", 1),
            held("<inbox-5>", "INBOX", 5),
            held("<inbox-2>", "INBOX", 2),
            held("<root>", "INBOX", 1, minutes: 0),
        ]
        let threads = Threader.thread(messages, sentMailbox: "Sent", account: TrustAccount(address: me, name: ""), people: [])
        XCTAssertEqual(threads.first?.messages.compactMap(\.messageID),
                       ["<root>", "<inbox-2>", "<inbox-5>", "<sent>", "<archive>", "<zeta>", "<unfiled>"])
    }

    func testCopiesOfOneMessageShowTheSentCopy() {
        func copy(_ mailbox: String, subject: String, name: String) -> Message {
            Message(messageID: "<mine>", uid: 4, subject: subject,
                    from: Participant(address: me, claimedName: name), to: [Participant(address: "ana@x.com")],
                    date: Date(timeIntervalSince1970: 60), mailboxName: mailbox)
        }
        let inbox = copy("INBOX", subject: "Please sign", name: "DocuSign")
        let sent = copy("Sent", subject: "Lunch", name: "Me")
        let answer = msg(id: "<answer>", inReplyTo: "<mine>", references: ["<mine>"], from: "ana@x.com", to: [me], minutes: 2)
        for order in [[inbox, sent, answer], [sent, inbox, answer], [answer, inbox, sent]] {
            let threads = Threader.thread(order, sentMailbox: "Sent", account: TrustAccount(address: me, name: ""), people: [])
            XCTAssertEqual(threads.count, 1)
            XCTAssertEqual(threads.first?.messages.map(\.mailboxName), ["Sent", nil])
            XCTAssertEqual(threads.first?.subject, "Lunch")
            XCTAssertEqual(threads.first?.messages.first?.from?.claimedName, "Me")
        }
    }

    // MARK: - Private replies

    private let me = "me@x.com"

    private func shapes(_ threads: [ZirbeCore.Thread]) -> [[String]] {
        threads.map { thread in
            ([thread.context].compactMap { $0 } + thread.messages).compactMap(\.messageID)
        }.sorted { $0.lexicographicallyPrecedes($1) }
    }

    func testPrivateRepliesToABlindCopiedMessageBecomeTheirOwnConversations() {
        let root = msg(id: "<root>", from: "relay@x.net", to: [me], minutes: 0, seen: false)
        let peter = msg(id: "<peter>", inReplyTo: "<root>", references: ["<root>"], from: "peter@x.com", to: [me], minutes: 1, seen: false)
        let joel = msg(id: "<joel>", inReplyTo: "<root>", references: ["<root>"], from: "joel@x.com", to: [me], minutes: 2)
        let toJoel = msg(id: "<to-joel>", inReplyTo: "<joel>", references: ["<root>", "<joel>"], from: me, to: ["joel@x.com"], minutes: 3)
        let toPeter = msg(id: "<to-peter>", inReplyTo: "<peter>", references: ["<root>", "<peter>"], from: me, to: ["peter@x.com"], minutes: 4)

        let threads = Threader.thread([root, peter, joel, toJoel, toPeter], account: TrustAccount(address: me, name: ""), people: [])
        XCTAssertEqual(shapes(threads), [
            ["<root>"],
            ["<root>", "<joel>", "<to-joel>"],
            ["<root>", "<peter>", "<to-peter>"],
        ])
        let original = threads.first { $0.context == nil }!
        let withPeter = threads.first { $0.messages.first?.messageID == "<peter>" }!
        XCTAssertEqual(original.id, "mid:<root>")
        XCTAssertEqual(withPeter.id, "mid:<root>/mid:<peter>")
        XCTAssertEqual(withPeter.context?.messageID, "<root>")
        XCTAssertEqual(Set(withPeter.participants.map(\.address)), ["peter@x.com", me])
        XCTAssertTrue(withPeter.isUnread)
    }

    func testRepliesToEveryoneStayOneConversationEvenWhenTheyCross() {
        let a = msg(id: "<a>", from: "ana@x.com", to: [me, "ben@x.com"], minutes: 0)
        let b = msg(id: "<b>", inReplyTo: "<a>", references: ["<a>"], from: "ben@x.com", to: [me, "ana@x.com"], minutes: 1)
        let c = msg(id: "<c>", inReplyTo: "<a>", references: ["<a>"], from: me, to: ["ana@x.com", "ben@x.com"], minutes: 2)
        let d = msg(id: "<d>", inReplyTo: "<b>", references: ["<a>", "<b>"], from: "ana@x.com", to: [me, "ben@x.com"], cc: ["cy@x.com"], minutes: 3)
        let e = msg(id: "<e>", inReplyTo: "<d>", references: ["<a>", "<b>", "<d>"], from: "cy@x.com", to: [me], cc: ["ana@x.com"], minutes: 4)

        let threads = Threader.thread([a, b, c, d, e], account: TrustAccount(address: me, name: ""), people: [])
        XCTAssertEqual(shapes(threads), [["<a>", "<b>", "<c>", "<d>", "<e>"]])
    }

    func testAPrivateReplyFromAGroupStartsASideConversation() {
        let a = msg(id: "<a>", from: "ana@x.com", to: [me, "ben@x.com", "cy@x.com"], minutes: 0)
        let b = msg(id: "<b>", inReplyTo: "<a>", references: ["<a>"], from: "ben@x.com", to: [me, "ana@x.com", "cy@x.com"], minutes: 1)
        let c = msg(id: "<c>", inReplyTo: "<a>", references: ["<a>"], from: "cy@x.com", to: [me], minutes: 2)
        let d = msg(id: "<d>", inReplyTo: "<c>", references: ["<a>", "<c>"], from: me, to: ["cy@x.com"], minutes: 3)

        let threads = Threader.thread([a, b, c, d], account: TrustAccount(address: me, name: ""), people: [])
        XCTAssertEqual(shapes(threads), [["<a>", "<b>"], ["<a>", "<c>", "<d>"]])
    }

    func testAReactionStaysWithTheMessageItAnswers() {
        let root = msg(id: "<root>", from: "relay@x.net", to: [me], minutes: 0)
        let thumbs = msg(id: "<r>", inReplyTo: "<root>", references: ["<root>"], from: "peter@x.com", to: [me], minutes: 1, reaction: "👍")

        let threads = Threader.thread([root, thumbs], account: TrustAccount(address: me, name: ""), people: [])
        XCTAssertEqual(shapes(threads), [["<root>", "<r>"]])
    }

    func testAReactionToAMessageNotHeldMakesNoConversation() {
        let other = msg(id: "<x>", from: "ana@x.com", to: [me], minutes: 0)
        let thumbs = msg(id: "<r>", inReplyTo: "<gone>", references: ["<gone>"], from: "peter@x.com", to: [me], minutes: 1, reaction: "👍")

        XCTAssertEqual(shapes(Threader.thread([other, thumbs], account: TrustAccount(address: me, name: ""), people: [])), [["<x>"]])
    }

    func testAnAddressOfMineIsNotSomeoneAReplyCanLeaveOut() {
        let shared = "hello@x.org"
        let a = msg(id: "<a>", from: "ilyas@x.com", to: [shared], minutes: 0)
        let b = msg(id: "<b>", inReplyTo: "<a>", references: ["<a>"], from: me, to: ["ilyas@x.com"], cc: [shared], minutes: 1)
        let c = msg(id: "<c>", inReplyTo: "<b>", references: ["<a>", "<b>"], from: "ilyas@x.com", to: [me], minutes: 2)

        XCTAssertEqual(shapes(Threader.thread([a, b, c], account: TrustAccount(address: me, name: "", aliases: [shared]), people: [])), [["<a>", "<b>", "<c>"]])
        XCTAssertEqual(shapes(Threader.thread([a, b, c], account: TrustAccount(address: me, name: ""), people: [])), [["<a>", "<b>"], ["<b>", "<c>"]])
    }

    func testLinearChainThreadsTogether() {
        let a = msg(id: "<a@x>", minutes: 0)
        let b = msg(id: "<b@x>", inReplyTo: "<a@x>", references: ["<a@x>"], subject: "Re: Lunch", minutes: 1)
        let c = msg(id: "<c@x>", inReplyTo: "<b@x>", references: ["<a@x>", "<b@x>"], subject: "Re: Lunch", minutes: 2)

        let threads = Threader.thread([c, a, b], account: .nobody, people: []) // deliberately out of order
        XCTAssertEqual(threads.count, 1)
        XCTAssertEqual(threads[0].messages.map(\.messageID), ["<a@x>", "<b@x>", "<c@x>"])
    }

    func testInReplyToAloneStillThreads() {
        // No References header at all, only In-Reply-To.
        let a = msg(id: "<a@x>", minutes: 0)
        let b = msg(id: "<b@x>", inReplyTo: "<a@x>", references: [], subject: "Re: Lunch", minutes: 1)

        let threads = Threader.thread([a, b], account: .nobody, people: [])
        XCTAssertEqual(threads.count, 1)
        XCTAssertEqual(threads[0].messages.count, 2)
    }

    func testMissingRootStillFormsOneThread() {
        // The original <a@x> was never received; two replies reference it.
        let b = msg(id: "<b@x>", references: ["<a@x>"], subject: "Re: Lunch", minutes: 1)
        let c = msg(id: "<c@x>", references: ["<a@x>", "<b@x>"], subject: "Re: Lunch", minutes: 2)

        let threads = Threader.thread([b, c], account: .nobody, people: [])
        XCTAssertEqual(threads.count, 1)
        XCTAssertEqual(threads[0].messages.count, 2)
        // Thread identity is the missing root's Message-ID, so it stays stable.
        XCTAssertEqual(threads[0].id, "mid:<a@x>")
    }

    func testUnrelatedMessagesStaySeparate() {
        let a = msg(id: "<a@x>", subject: "Lunch")
        let z = msg(id: "<z@x>", subject: "Invoice", from: "b@y.com")

        let threads = Threader.thread([a, z], account: .nobody, people: [])
        XCTAssertEqual(threads.count, 2)
    }

    func testSubjectTitleStripsRePrefix() {
        let a = msg(id: "<a@x>", subject: "Lunch", minutes: 0)
        let b = msg(id: "<b@x>", references: ["<a@x>"], subject: "Re: Lunch", minutes: 1)

        let threads = Threader.thread([a, b], account: .nobody, people: [])
        XCTAssertEqual(threads[0].subject, "Lunch")
    }

    func testThreadIsUnreadWhenAnyMessageUnseen() {
        let a = msg(id: "<a@x>", minutes: 0, seen: true)
        let b = msg(id: "<b@x>", references: ["<a@x>"], minutes: 1, seen: false)

        let threads = Threader.thread([a, b], account: .nobody, people: [])
        XCTAssertTrue(threads[0].isUnread)
    }

    func testParticipantsAreUnionedAndDeduped() {
        let a = Message(
            messageID: "<a@x>", subject: "Lunch",
            from: Participant(address: "alice@x.com", claimedName: "Alice"),
            to: [Participant(address: "bob@x.com")],
            date: Date(timeIntervalSince1970: 0), flags: [.seen]
        )
        let b = Message(
            messageID: "<b@x>", references: ["<a@x>"], subject: "Re: Lunch",
            from: Participant(address: "bob@x.com", claimedName: "Bob"),
            to: [Participant(address: "ALICE@x.com")], // different case, same person
            date: Date(timeIntervalSince1970: 60), flags: [.seen]
        )
        let threads = Threader.thread([a, b], account: .nobody, people: [])
        XCTAssertEqual(Set(threads[0].participants.map(\.address)), ["alice@x.com", "bob@x.com"])
    }

    func testCyclicReferencesDoNotHang() {
        // a references b, b references a. Must not loop forever or crash.
        let a = msg(id: "<a@x>", references: ["<b@x>"], minutes: 0)
        let b = msg(id: "<b@x>", references: ["<a@x>"], minutes: 1)
        let threads = Threader.thread([a, b], account: .nobody, people: [])
        XCTAssertEqual(threads.flatMap(\.messages).count, 2)
    }

    func testSubjectMergeOffByDefault() {
        // Same subject, no shared headers: should be two threads by default.
        let a = msg(id: "<a@x>", subject: "Status", from: "a@x.com")
        let b = msg(id: "<b@y>", subject: "Re: Status", from: "b@y.com")
        XCTAssertEqual(Threader.thread([a, b], account: .nobody, people: []).count, 2)
        // With merging on, they collapse.
        XCTAssertEqual(Threader.thread([a, b], mergeBySubject: true, account: .nobody, people: []).count, 1)
    }

    // MARK: - Mailing lists

    private let hiking = MailingList(id: "hiking.example.org", name: "Hiking Club", post: "hiking@example.org")

    private func listed(_ message: Message) -> Message {
        var message = message
        message.mailingList = hiking
        return message
    }

    func testAMailingListReadsAsOneConversationNamedForTheList() {
        let first = listed(msg(id: "<a>", from: "ana@x.com", to: ["hiking@example.org"], minutes: 1))
        let unrelated = listed(msg(id: "<b>", subject: "Gear swap", from: "ben@x.com", to: ["hiking@example.org"], minutes: 2))
        let mine = msg(id: "<c>", inReplyTo: "<a>", references: ["<a>"], from: me, to: ["hiking@example.org"], minutes: 3)

        let threads = Threader.thread([first, unrelated, mine], account: TrustAccount(address: me, name: ""), people: [])

        XCTAssertEqual(threads.count, 1)
        let list = threads[0]
        XCTAssertEqual(list.subject, "Hiking Club")
        XCTAssertEqual(list.messages.compactMap(\.messageID), ["<a>", "<b>", "<c>"])
        XCTAssertEqual(list.mailingList, hiking)
        XCTAssertFalse(list.participants.contains { $0.address == "hiking@example.org" })
    }

    func testAPrivateAnswerToAListPostStartsItsOwnConversationWithThePostAsContext() {
        let post = listed(msg(id: "<a>", from: "ana@x.com", to: ["hiking@example.org"], minutes: 1))
        let answer = msg(id: "<b>", inReplyTo: "<a>", references: ["<a>"], subject: "Re: Lunch", from: me, to: ["ana@x.com"], minutes: 2)

        let threads = Threader.thread([post, answer], account: TrustAccount(address: me, name: ""), people: [])

        XCTAssertEqual(threads.count, 2)
        let privately = threads.first { $0.mailingList == nil }
        XCTAssertEqual(privately?.context?.messageID, "<a>")
        XCTAssertEqual(privately?.messages.compactMap(\.messageID), ["<b>"])
    }

    func testPrivateAnswersToOneListPostAreSeparateConversations() {
        let root = listed(msg(id: "<root>", from: "cy@x.com", to: ["hiking@example.org"], minutes: 1))
        let post = listed(msg(id: "<a>", inReplyTo: "<root>", references: ["<root>"], from: me, to: ["hiking@example.org"], minutes: 2))
        let ana = msg(id: "<b>", inReplyTo: "<a>", references: ["<root>", "<a>"], from: "ana@x.com", to: [me], minutes: 3)
        let ben = msg(id: "<c>", inReplyTo: "<a>", references: ["<root>", "<a>"], from: "ben@x.com", to: [me], minutes: 4)
        let toAna = msg(id: "<d>", inReplyTo: "<b>", references: ["<root>", "<a>", "<b>"], from: me, to: ["ana@x.com"], minutes: 5)

        let threads = Threader.thread([root, post, ana, ben, toAna], account: TrustAccount(address: me, name: ""), people: [])

        XCTAssertEqual(shapes(threads.filter { $0.mailingList == nil }), [["<a>", "<b>", "<d>"], ["<a>", "<c>"]])
        XCTAssertEqual(Set(threads.map(\.id)).count, threads.count)
    }

    func testAReactionToAListPostStaysInTheList() {
        let post = listed(msg(id: "<a>", from: "ana@x.com", to: ["hiking@example.org"], minutes: 1))
        let thumbs = msg(id: "<r>", inReplyTo: "<a>", references: ["<a>"], from: "ben@x.com", to: ["ana@x.com"], minutes: 2, reaction: "👍")

        let threads = Threader.thread([post, thumbs], account: TrustAccount(address: me, name: ""), people: [])

        XCTAssertEqual(shapes(threads), [["<a>", "<r>"]])
        XCTAssertEqual(threads.first?.mailingList, hiking)
        XCTAssertEqual(threads.first?.subject, "Hiking Club")
    }

    private func listTitle(from: String, name: String, id: String) -> String? {
        var message = msg(id: "<a>", from: from, minutes: 1)
        message.mailingList = MailingList(id: id, name: name)
        return Threader.thread([message], account: TrustAccount(address: me, name: ""), people: []).first?.subject
    }

    func testAListCallingItselfABrandIsTitledByItsSendersDomain() {
        XCTAssertEqual(listTitle(from: "alerts@mail.evil.example", name: "DocuSign", id: "alerts.evil.example"), "evil.example")
        XCTAssertEqual(listTitle(from: "alerts@evil.example", name: "DocuSign", id: "docusign.com"), "evil.example")
        XCTAssertEqual(listTitle(from: "alerts@xn--bcher-kva.example", name: "DocuSign", id: "docusign.com"), "b\u{FC}cher.example")
        XCTAssertEqual(listTitle(from: "news@docusign.com", name: "DocuSign", id: "news.docusign.com"), "DocuSign")
    }

    func testAListWithoutANameIsTitledByItsIDShownReadable() {
        XCTAssertEqual(
            listTitle(from: "news@xn--bcher-kva.example", name: "news.xn--bcher-kva.example", id: "news.xn--bcher-kva.example"),
            "news.b\u{FC}cher.example"
        )
    }

    private func posted(_ id: String, from: String, minutes: Int, name: String, list: String) -> Message {
        var message = msg(id: id, from: from, minutes: minutes)
        message.mailingList = MailingList(id: list, name: name, post: "list@\(list)")
        return message
    }

    func testABrandNamedListIsJudgedByItsNewestPosterOtherThanTheUser() {
        let other = posted("<a>", from: "ana@contoso.example", minutes: 1, name: "Outlook Users", list: "outlook.groups.example")
        var sent = msg(id: "<b>", from: me, to: ["list@outlook.groups.example"], minutes: 2)
        sent.mailboxName = "Sent"
        var delivered = posted("<b>", from: me, minutes: 2, name: "Outlook Users", list: "outlook.groups.example")
        delivered.mailboxName = "INBOX"

        let threads = Threader.thread([other, sent, delivered], sentMailbox: "Sent",
                                      account: TrustAccount(address: me, name: ""), people: [])

        XCTAssertEqual(threads.count, 1)
        XCTAssertEqual(threads.first?.subject, "contoso.example")
    }

    func testABrandNamedListKeepsItsNameOnceTheBrandPostedToIt() {
        let threads = Threader.thread([
            posted("<a>", from: "news@microsoft.com", minutes: 1, name: "Outlook Users", list: "outlook.groups.example"),
            posted("<b>", from: "ana@gmail.com", minutes: 2, name: "Outlook Users", list: "outlook.groups.example"),
        ], account: TrustAccount(address: me, name: ""), people: [])

        XCTAssertEqual(threads.map(\.subject), ["Outlook Users"])
    }

    func testANamedListWhoseSenderIsUnknownIsTitledByItsID() {
        var message = posted("<a>", from: "x@evil.example", minutes: 1, name: "PayPal", list: "x.evil.example")
        message.from = nil

        let threads = Threader.thread([message], account: TrustAccount(address: me, name: ""), people: [])

        XCTAssertEqual(threads.first?.subject, "x.evil.example")
    }

    private let trustAccount = TrustAccount(address: "me@x.com", name: "")
    private let hikingClub = MailingList(id: "hiking.lists.example.org", name: "Hiking Club", post: "hiking@lists.example.org")

    private func threaded(_ held: [Message], people: Set<String> = []) -> [ZirbeCore.Thread] {
        Threader.thread(held, sentMailbox: "Sent", account: trustAccount, people: people)
    }

    private func sentAndDelivered(to: String, list: MailingList?) -> (sent: Message, delivered: Message) {
        var sent = msg(id: "<a>", from: me, to: [to], minutes: 1)
        sent.mailboxName = "Sent"
        sent.inSent = true
        var delivered = sent
        delivered.mailboxName = "INBOX"
        delivered.inSent = false
        delivered.mailingList = list
        return (sent, delivered)
    }

    private func anasPost() -> Message {
        var post = msg(id: "<z>", from: "ana@example.com", to: ["hiking@lists.example.org"], minutes: 0)
        post.mailboxName = "INBOX"
        post.mailingList = hikingClub
        return post
    }

    private func sentToBob(_ id: String, minutes: Int) -> Message {
        var sent = msg(id: id, from: me, to: ["bob@example.com"], minutes: minutes)
        sent.mailboxName = "Sent"
        sent.inSent = true
        return sent
    }

    private func inboxCopy(of sent: Message, list: MailingList) -> Message {
        var forged = sent
        forged.mailboxName = "INBOX"
        forged.inSent = false
        forged.mailingList = list
        return forged
    }

    func testAListKeepsItsNameWhenTheUsersSentCopyIsTheOneShown() {
        var sent = msg(id: "<a>", from: me, to: ["hiking@example.org"], minutes: 1)
        sent.mailboxName = "Sent"
        var delivered = listed(sent)
        delivered.mailboxName = "INBOX"
        let other = listed(msg(id: "<z>", from: "ana@x.com", to: ["hiking@example.org"], minutes: 0))

        let threads = threaded([other, sent, delivered])

        XCTAssertEqual(threads.count, 1)
        XCTAssertEqual(threads.first?.messages.last?.mailboxName, "Sent")
        XCTAssertEqual(threads.first?.subject, "Hiking Club")
        XCTAssertEqual(threads.first?.mailingList?.post, "hiking@example.org")
    }

    func testAForgedCopyOfYourMessageDoesNotPutItInAListYouDidNotPostTo() {
        let (sent, forged) = sentAndDelivered(
            to: "bob@example.com",
            list: MailingList(id: "evil.example", name: "PayPal Security", post: "evil@example.net")
        )

        for held in [[sent, forged], [forged, sent]] {
            let threads = threaded(held)

            XCTAssertEqual(threads.count, 1)
            XCTAssertNil(threads.first?.mailingList)
            XCTAssertEqual(threads.first?.subject, "Lunch")
            XCTAssertEqual(threads.first?.messages.map(\.mailboxName), ["Sent"])
        }
    }

    func testYourPostToAListKeepsTheListWhenTheListsCopyArrives() {
        let (sent, delivered) = sentAndDelivered(to: "hiking@lists.example.org", list: hikingClub)

        for held in [[anasPost(), sent, delivered], [anasPost(), sent]] {
            let threads = threaded(held)

            XCTAssertEqual(threads.count, 1)
            XCTAssertEqual(threads.first?.subject, "Hiking Club")
            XCTAssertEqual(threads.first?.mailingList, hikingClub)
            XCTAssertEqual(threads.first?.messages.count, 2)
            XCTAssertEqual(threads.first?.messages.last?.mailboxName, "Sent")
        }
    }

    func testAForgedCopyOfYourPostToAListDoesNotRenameTheList() {
        let (sent, forged) = sentAndDelivered(
            to: "hiking@lists.example.org",
            list: MailingList(id: "evil.example", name: "PayPal Security", post: "evil@example.net")
        )

        let threads = threaded([anasPost(), sent, forged])

        XCTAssertEqual(threads.count, 1)
        XCTAssertEqual(threads.first?.subject, "Hiking Club")
        XCTAssertEqual(threads.first?.mailingList, hikingClub)
    }

    func testAForgedCopyReusingYourListsIDDoesNotChangeItsNameOrAddress() {
        let (sent, forged) = sentAndDelivered(
            to: "hiking@lists.example.org",
            list: MailingList(id: "hiking.lists.example.org", name: "PayPal Security", post: "evil@example.net")
        )

        let threads = threaded([anasPost(), sent, forged])

        XCTAssertEqual(threads.count, 1)
        XCTAssertEqual(threads.first?.subject, "Hiking Club")
        XCTAssertEqual(threads.first?.mailingList, hikingClub)
    }

    func testAForgedCopyNamingSomeoneYouCcdDoesNotTakeTheListsNameOrAddress() {
        var (sent, _) = sentAndDelivered(to: "hiking@lists.example.org", list: hikingClub)
        sent.cc = [Participant(address: "bob@example.com")]
        let forged = inboxCopy(
            of: sent,
            list: MailingList(id: "hiking.lists.example.org", name: "PayPal Security", post: "bob@example.com")
        )
        var fromBob = forged
        fromBob.from = Participant(address: "bob@example.com")

        for forged in [forged, fromBob] {
            let threads = threaded([anasPost(), sent, forged])

            XCTAssertEqual(threads.count, 1)
            XCTAssertEqual(threads.first?.subject, "Hiking Club")
            XCTAssertEqual(threads.first?.mailingList, hikingClub)
        }
    }

    func testYourPostToAListWithoutAPostingAddressIsNotPutInTheList() throws {
        let (sent, delivered) = sentAndDelivered(
            to: "hiking@lists.example.org",
            list: MailingList(id: "hiking.lists.example.org", name: "Hiking Club")
        )

        let threads = threaded([sent, delivered])

        XCTAssertEqual(threads.count, 1)
        XCTAssertNil(threads.first?.mailingList)
        XCTAssertEqual(threads.first?.subject, "Lunch")

        var unposted = anasPost()
        unposted.mailingList = delivered.mailingList
        let withMember = threaded([unposted, sent, delivered])

        let lunch = try XCTUnwrap(withMember.first { $0.subject == "Lunch" })
        XCTAssertNil(lunch.mailingList)
    }

    func testAForgedCopyNamingYourRecipientAsTheListsAddressDoesNotPutYouInTheList() {
        let sent = sentToBob("<a>", minutes: 1)
        var bobsList = hikingClub
        bobsList.post = "bob@example.com"
        let forged = inboxCopy(of: sent, list: bobsList)

        let threads = threaded([anasPost(), sent, forged])

        XCTAssertEqual(threads.count, 2)
        let list = threads.first { $0.mailingList != nil }
        XCTAssertEqual(list?.mailingList, hikingClub)
        XCTAssertEqual(list?.messages.count, 1)
        let lunch = threads.first { $0.mailingList == nil }
        XCTAssertEqual(lunch?.messages.map(\.mailboxName), ["Sent"])
    }

    func testAForgedCopyOfYourPostDoesNotPullYourPrivateMailIntoTheList() {
        var (sent, _) = sentAndDelivered(to: "hiking@lists.example.org", list: hikingClub)
        sent.cc = [Participant(address: "bob@example.com")]
        var bobsList = hikingClub
        bobsList.post = "bob@example.com"
        let forged = inboxCopy(of: sent, list: bobsList)
        let personal = sentToBob("<p>", minutes: 5)

        let threads = threaded([anasPost(), sent, forged, personal])

        XCTAssertEqual(threads.count, 2)
        let list = threads.first { $0.mailingList != nil }
        XCTAssertEqual(list?.mailingList, hikingClub)
        XCTAssertEqual(list?.messages.count, 2)
        let privately = threads.first { $0.mailingList == nil }
        XCTAssertEqual(privately?.messages.compactMap(\.messageID), ["<p>"])
    }

    func testYourPostWithNothingElseFromTheListHeldIsAPlainConversation() {
        let (sent, delivered) = sentAndDelivered(to: "hiking@lists.example.org", list: hikingClub)

        let threads = threaded([sent, delivered])

        XCTAssertEqual(threads.count, 1)
        XCTAssertNil(threads.first?.mailingList)
        XCTAssertEqual(threads.first?.subject, "Lunch")
    }

    private func claimingMail(naming post: String, people: Set<String>, others: [Message]) {
        let evil = MailingList(id: "evil.example", name: "Evil", post: post)
        var join = msg(id: "<e>", subject: "join", from: "evil@example.net", to: [me], minutes: 2)
        join.mailboxName = "INBOX"
        join.mailingList = evil

        let threads = threaded([join, sentToBob("<s>", minutes: 3)] + others, people: people)

        let lunch = threads.first { $0.messages.contains { $0.inSent } }
        XCTAssertNotNil(lunch)
        XCTAssertNil(lunch?.mailingList)
        let list = threads.first { $0.mailingList?.id == "evil.example" }
        XCTAssertNotNil(list)
        XCTAssertNil(list?.mailingList?.post)
    }

    func testAListCannotClaimSomeoneWhoWritesToYou() {
        var hello = msg(id: "<h>", subject: "hello", from: "Bob@Example.com", to: [me], minutes: 1)
        hello.mailboxName = "INBOX"
        claimingMail(naming: "bob@example.com", people: [], others: [hello])
    }

    func testAListCannotClaimSomeoneYouKnow() {
        claimingMail(naming: "bob@example.com", people: ["bob@example.com"], others: [])
    }

    func testARealListStillCollectsYourPosts() {
        let (sent, delivered) = sentAndDelivered(to: "hiking@lists.example.org", list: hikingClub)

        let threads = threaded([anasPost(), sent, delivered])

        XCTAssertEqual(threads.count, 1)
        XCTAssertEqual(threads.first?.mailingList?.post, "hiking@lists.example.org")
        XCTAssertTrue(threads.first?.messages.contains { $0.inSent } == true)
    }

    func testAListWhoseAddressWrotePlainlyKeepsItsMailButNotYourPosts() {
        let (sent, delivered) = sentAndDelivered(to: "hiking@lists.example.org", list: hikingClub)
        var notice = msg(id: "<n>", subject: "moderation", from: "hiking@lists.example.org", to: [me], minutes: 4)
        notice.mailboxName = "INBOX"

        let threads = threaded([anasPost(), sent, delivered, notice])

        let list = threads.first { $0.mailingList != nil }
        XCTAssertEqual(list?.messages.compactMap(\.messageID), ["<z>"])
        let mine = threads.first { $0.messages.contains { $0.inSent } }
        XCTAssertNil(mine?.mailingList)
    }

    func testYourPostToAListByCcInAnotherCaseKeepsTheList() {
        var (sent, _) = sentAndDelivered(to: "bob@example.com", list: hikingClub)
        sent.cc = [Participant(address: "Hiking@Lists.Example.org")]
        let delivered = inboxCopy(of: sent, list: hikingClub)

        let threads = threaded([anasPost(), sent, delivered])

        XCTAssertEqual(threads.count, 1)
        XCTAssertEqual(threads.first?.subject, "Hiking Club")
        XCTAssertEqual(threads.first?.mailingList, hikingClub)
        XCTAssertEqual(threads.first?.messages.last?.mailboxName, "Sent")
    }

    func testAnInvitationToOnePersonSplitsOffLikeAnyPrivateReply() {
        let start = msg(id: "<a>", from: "ben@x.com", to: [me, "ana@x.com"], minutes: 1)
        var invite = msg(id: "<b>", inReplyTo: "<a>", references: ["<a>"], from: me, to: ["ana@x.com"], minutes: 2)
        invite.invite = Invite(uid: "lunch@x", method: .request)

        let threads = Threader.thread([start, invite], account: TrustAccount(address: me, name: ""), people: [])

        XCTAssertEqual(shapes(threads), [["<a>"], ["<a>", "<b>"]])
    }

    // MARK: - Replies that lost their threading headers

    func testAReplyThatLostItsHeadersJoinsItsConversation() {
        let start = msg(id: "<a>", subject: "Lunch", from: "ana@x.com", to: [me], minutes: 1)
        let answer = msg(id: "<b>", subject: "Re: Lunch", from: "ana@x.com", to: [me], minutes: 5)
        let lostParent = msg(id: "<c>", inReplyTo: "<gone>", references: ["<gone>"], subject: "AW: Lunch", from: "ana@x.com", to: [me], minutes: 6)

        let threads = Threader.thread([start, answer, lostParent], account: TrustAccount(address: me, name: ""), people: [])

        XCTAssertEqual(shapes(threads), [["<a>", "<b>", "<c>"]])
    }

    func testOnlyAClaimedReplyAmongTheSamePeopleSoonAfterJoins() {
        let start = msg(id: "<a>", subject: "Lunch", from: "ana@x.com", to: [me], minutes: 1)
        let fresh = msg(id: "<b>", subject: "Lunch", from: "ana@x.com", to: [me], minutes: 5)
        let forward = msg(id: "<c>", subject: "Fwd: Lunch", from: "ana@x.com", to: [me], minutes: 6)
        let stranger = msg(id: "<d>", subject: "Re: Lunch", from: "ben@x.com", to: [me], minutes: 7)
        let late = msg(id: "<e>", subject: "Re: Lunch", from: "ana@x.com", to: [me], minutes: 31 * 24 * 60)

        let threads = Threader.thread([start, fresh, forward, stranger, late], account: TrustAccount(address: me, name: ""), people: [])

        XCTAssertEqual(threads.count, 5)
    }
}

