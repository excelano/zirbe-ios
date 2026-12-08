// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import XCTest
import ZirbeTrust
import ZirbeMail
@testable import ZirbeCore

final class InviteThreadingTests: XCTestCase {
    private let names = Trust(
        lists: TrustLists(knownSenders: [KnownSender(entry: "sam@x.com", name: "Sam"), KnownSender(entry: "ana@y.net", name: "Ana")]),
        book: [],
        accounts: []
    )
    private let pat = Participant(address: "pat@x.com", claimedName: "Pat")
    private let sam = Participant(address: "sam@x.com", claimedName: "Sam")
    private let me = Participant(address: "me@x.com")

    private static let noonMonday = Date(timeIntervalSince1970: 1_794_852_000)

    private func invite(_ uid: String, sequence: Int = 0, method: Invite.Method = .request, summary: String = "Lunch", cancelled: Bool = false, replyFrom: Invite.Attendee? = nil) -> Invite {
        Invite(uid: uid, sequence: sequence, method: method, summary: summary,
               start: .at(Self.noonMonday), end: .at(Self.noonMonday.addingTimeInterval(3600)),
               organizer: .init(address: "pat@x.com"),
               attendees: replyFrom.map { [$0] } ?? [.init(address: "me@x.com"), .init(address: "sam@x.com")],
               isCancelled: cancelled)
    }

    private func message(_ id: String, from: Participant, minutes: Int, subject: String = "Lunch", inReplyTo: String? = nil, invite: Invite? = nil, body: String? = nil) -> Message {
        Message(messageID: id, inReplyTo: inReplyTo, references: inReplyTo.map { [$0] } ?? [], subject: subject,
                from: from, to: [me], date: Date(timeIntervalSince1970: TimeInterval(minutes * 60)),
                flags: [.seen], bodyText: body, invite: invite)
    }

    // MARK: Threader

    func testMessagesAboutOneMeetingThreadTogetherWithoutHeaders() {
        let first = message("<a@x>", from: pat, minutes: 0, invite: invite("M1"))
        let update = message("<b@x>", from: pat, minutes: 10, subject: "Updated: Lunch", invite: invite("M1", sequence: 1))
        let reply = message("<c@x>", from: sam, minutes: 20, subject: "Accepted: Lunch",
                            invite: invite("M1", method: .reply, replyFrom: .init(claimedName: "Sam", address: "sam@x.com", status: .accepted)))
        let other = message("<d@x>", from: pat, minutes: 30, subject: "Dinner", invite: invite("M2", summary: "Dinner"))

        let threads = Threader.thread([first, update, reply, other], account: TrustAccount(address: me.address, name: ""), people: [])

        XCTAssertEqual(threads.count, 2)
        let lunch = try? XCTUnwrap(threads.first { $0.messages.contains { $0.messageID == "<a@x>" } })
        XCTAssertEqual(Set(lunch?.messages.compactMap(\.messageID) ?? []), ["<a@x>", "<b@x>", "<c@x>"])
        XCTAssertEqual(lunch?.id, "mid:<a@x>", "the earliest message names the thread, not the synthetic meeting root")
        XCTAssertEqual(lunch?.subject, "Lunch")
    }

    func testInvitesWithoutAUIDStayApart() {
        let lunch = message("<a@x>", from: pat, minutes: 0, invite: invite(""))
        let dinner = message("<b@x>", from: sam, minutes: 10, subject: "Dinner", invite: invite("", summary: "Dinner"))
        let threads = Threader.thread([lunch, dinner], account: TrustAccount(address: me.address, name: ""), people: [])
        XCTAssertEqual(threads.count, 2)
        XCTAssertEqual(threads.map(\.conversationMessages.count), [1, 1], "each shows its own card")
    }

    func testAMeetingThreadKeepsItsIDAsUpdatesArrive() {
        let first = message("<a@x>", from: pat, minutes: 0, invite: invite("M1"))
        let before = Threader.thread([first], account: TrustAccount(address: me.address, name: ""), people: []).first?.id
        let update = message("<b@x>", from: pat, minutes: 10, invite: invite("M1", sequence: 1))
        let after = Threader.thread([first, update], account: TrustAccount(address: me.address, name: ""), people: []).first?.id
        XCTAssertEqual(before, "mid:<a@x>")
        XCTAssertEqual(after, before, "no re-root when an update lands")
    }

    func testAnOrdinaryReplyToAnInviteStaysInTheMeetingThread() {
        let first = message("<a@x>", from: pat, minutes: 0, invite: invite("M1"))
        let chat = message("<b@x>", from: me, minutes: 5, inReplyTo: "<a@x>", body: "Can we do 1pm?")
        let update = message("<c@x>", from: pat, minutes: 10, invite: invite("M1", sequence: 1))
        let threads = Threader.thread([first, chat, update], account: TrustAccount(address: me.address, name: ""), people: [])
        XCTAssertEqual(threads.count, 1)
        XCTAssertEqual(threads.first?.messages.count, 3)
    }

    private let eve = Participant(address: "eve@y.net")

    private func meeting(
        _ id: String?,
        from: Participant,
        minutes: Int,
        method: Invite.Method = .request,
        uid: String = "evt-1",
        organizer: String? = "Pat@X.com",
        attendees: [String] = ["me@x.com", "sam@x.com"],
        inReplyTo: String? = nil,
        mailbox: String? = "INBOX",
        imapUID: UInt32? = nil,
        list: String? = nil
    ) -> Message {
        Message(messageID: id, uid: imapUID, inReplyTo: inReplyTo, references: inReplyTo.map { [$0] } ?? [],
                subject: "Lunch", from: from, to: [me, sam], date: Date(timeIntervalSince1970: TimeInterval(minutes * 60)),
                flags: [.seen],
                invite: Invite(uid: uid, method: method, summary: "Lunch",
                               organizer: organizer.map { .init(address: $0) },
                               attendees: attendees.map { .init(address: $0) }),
                mailingList: list.map { MailingList(id: $0, name: $0) },
                mailboxName: mailbox)
    }

    private func conversations(_ messages: [Message]) -> Set<Set<String>> {
        Set(Threader.thread(messages, account: TrustAccount(address: me.address, name: ""), people: []).map { Set($0.messages.map(\.id)) })
    }

    func testAnUpdateListedBeforeItsInvitationStillJoinsIt() {
        let found = conversations([meeting("<update>", from: pat, minutes: 5), meeting("<invite>", from: pat, minutes: 1)])
        XCTAssertEqual(found, [["mid:<invite>", "mid:<update>"]])
    }

    func testMyAnswerInSentJoinsItsInvitation() {
        let answer = meeting("<yes>", from: me, minutes: 3, method: .reply, attendees: ["me@x.com"], mailbox: "Sent")
        XCTAssertEqual(conversations([meeting("<invite>", from: pat, minutes: 1), answer]), [["mid:<invite>", "mid:<yes>"]])
    }

    func testAStrangerWithTheSameUIDStaysApart() {
        let stranger = meeting("<other>", from: eve, minutes: 5, organizer: "eve@y.net")
        XCTAssertEqual(conversations([meeting("<invite>", from: pat, minutes: 1), stranger]), [["mid:<invite>"], ["mid:<other>"]])
    }

    func testAChangedOrganizerStaysApart() {
        let moved = meeting("<moved>", from: pat, minutes: 5, organizer: "pat@newjob.example")
        XCTAssertEqual(conversations([meeting("<invite>", from: pat, minutes: 1), moved]), [["mid:<invite>"], ["mid:<moved>"]])
    }

    func testAnAnswerFromSomeoneNotInvitedStaysApart() {
        let answer = meeting("<yes>", from: eve, minutes: 3, method: .reply, attendees: ["eve@y.net"])
        XCTAssertEqual(conversations([meeting("<invite>", from: pat, minutes: 1), answer]), [["mid:<invite>"], ["mid:<yes>"]])
    }

    func testAnAnswerUnderAnotherOrganizerStaysApart() {
        let answer = meeting("<yes>", from: sam, minutes: 3, method: .reply, organizer: "eve@y.net", attendees: ["sam@x.com"])
        XCTAssertEqual(conversations([meeting("<invite>", from: pat, minutes: 1), answer]), [["mid:<invite>"], ["mid:<yes>"]])
    }

    func testACounterFromAnAttendeeJoins() {
        let counter = meeting("<later>", from: sam, minutes: 3, method: .counter, attendees: ["sam@x.com"])
        XCTAssertEqual(conversations([meeting("<invite>", from: pat, minutes: 1), counter]), [["mid:<invite>", "mid:<later>"]])
    }

    func testACancellationFromTheOrganizerJoins() {
        let cancel = meeting("<cancel>", from: pat, minutes: 4, method: .cancel)
        XCTAssertEqual(conversations([meeting("<invite>", from: pat, minutes: 1), cancel]), [["mid:<invite>", "mid:<cancel>"]])
    }

    func testAnAnswerMatchesAttendeesIgnoringCase() {
        let answer = meeting("<yes>", from: Participant(address: "SAM@X.COM"), minutes: 3, method: .reply,
                             organizer: "PAT@x.com", attendees: ["sam@x.com"])
        XCTAssertEqual(conversations([meeting("<invite>", from: pat, minutes: 1), answer]), [["mid:<invite>", "mid:<yes>"]])
    }

    func testAnEarliestInvitationWithoutAnOrganizerAdmitsOnlyItsAttendeesAnswers() {
        let first = meeting("<first>", from: pat, minutes: 1, organizer: nil)
        let second = meeting("<second>", from: pat, minutes: 2)
        let answer = meeting("<yes>", from: sam, minutes: 3, method: .reply, attendees: ["sam@x.com"])
        XCTAssertEqual(conversations([first, second, answer]), [["mid:<first>"], ["mid:<second>"], ["mid:<yes>"]])
    }

    func testAMessageWithAnEmptyUIDNeverJoins() {
        let first = meeting("<a>", from: pat, minutes: 1, uid: "")
        let second = meeting("<b>", from: pat, minutes: 2, uid: "")
        XCTAssertEqual(conversations([first, second]), [["mid:<a>"], ["mid:<b>"]])
    }

    func testMessagesSentAtTheSameMomentDecideTheMeetingByMessageID() {
        let ana = meeting("<a>", from: pat, minutes: 5)
        let eves = meeting("<b>", from: eve, minutes: 5, organizer: "eve@y.net")
        let update = meeting("<update>", from: pat, minutes: 7)
        let expected: Set<Set<String>> = [["mid:<a>", "mid:<update>"], ["mid:<b>"]]
        XCTAssertEqual(conversations([ana, eves, update]), expected)
        XCTAssertEqual(conversations([update, eves, ana]), expected)
    }

    func testAMessageWithoutAMessageIDIsTheEarliestAtTheSameMoment() {
        let eves = meeting(nil, from: eve, minutes: 5, organizer: "eve@y.net", imapUID: 9)
        let pats = meeting("<a>", from: pat, minutes: 5)
        let update = meeting("<update>", from: pat, minutes: 7)
        XCTAssertEqual(conversations([pats, update, eves]), [["uid:INBOX:9"], ["mid:<a>"], ["mid:<update>"]])
    }

    func testAtTheSameMomentTheFolderNameDecidesTheMeeting() {
        let eves = meeting(nil, from: eve, minutes: 5, organizer: "eve@y.net", mailbox: "Archive", imapUID: 9)
        let pats = meeting(nil, from: pat, minutes: 5, mailbox: "INBOX", imapUID: 3)
        let update = meeting("<update>", from: pat, minutes: 7)
        XCTAssertEqual(conversations([pats, update, eves]), [["uid:Archive:9"], ["uid:INBOX:3"], ["mid:<update>"]])
    }

    func testInOneFolderAtTheSameMomentTheIMAPUIDDecidesTheMeeting() {
        let pats = meeting(nil, from: pat, minutes: 5, imapUID: 3)
        let eves = meeting(nil, from: eve, minutes: 5, organizer: "eve@y.net", imapUID: 9)
        let update = meeting("<update>", from: pat, minutes: 7)
        XCTAssertEqual(conversations([eves, update, pats]), [["uid:INBOX:3", "mid:<update>"], ["uid:INBOX:9"]])
    }

    func testTheWholeThreadJoins() {
        let talk = message("<talk>", from: pat, minutes: 1, body: "Lunch next week?")
        let invitation = meeting("<invite>", from: pat, minutes: 2, inReplyTo: "<talk>")
        let chat = message("<chat>", from: sam, minutes: 3, body: "Which day?")
        let update = meeting("<update>", from: pat, minutes: 5, inReplyTo: "<chat>")
        let threads = Threader.thread([talk, invitation, chat, update], account: TrustAccount(address: me.address, name: ""), people: [])
        XCTAssertEqual(Set(threads.map { Set($0.messages.map(\.id)) }),
                       [["mid:<talk>", "mid:<invite>", "mid:<chat>", "mid:<update>"]])
        XCTAssertEqual(threads.first?.id, "mid:<talk>", "the earliest message names the conversation")
    }

    func testAJoinedConversationKeepsTheIDOfItsEarliestMessagesThread() {
        let invitation = meeting("<invite>", from: pat, minutes: 2, inReplyTo: "<unheld>")
        let before = Threader.thread([invitation], account: TrustAccount(address: me.address, name: ""), people: []).map(\.id)
        let update = meeting("<update>", from: pat, minutes: 5)
        let after = Threader.thread([invitation, update], account: TrustAccount(address: me.address, name: ""), people: []).map(\.id)
        XCTAssertEqual(before, ["mid:<unheld>"])
        XCTAssertEqual(after, before)
    }

    func testAMeetingAnswerIsNeverAPrivateReply() {
        let invitation = meeting("<invite>", from: pat, minutes: 1)
        var answer = meeting("<own>", from: eve, minutes: 3, method: .reply, uid: "evt-2", organizer: "eve@y.net", inReplyTo: "<invite>")
        answer.to = [me]
        XCTAssertEqual(conversations([invitation, answer]), [["mid:<invite>", "mid:<own>"]])
        var request = answer
        request.invite?.method = .request
        XCTAssertEqual(conversations([invitation, request]), [["mid:<invite>"], ["mid:<own>"]])
    }

    func testTheListRuleStillComesFirst() {
        let post = meeting("<invite>", from: pat, minutes: 1, list: "team.x.com")
        let update = meeting("<update>", from: pat, minutes: 5)
        let threads = Threader.thread([post, update], account: TrustAccount(address: me.address, name: ""), people: [])
        XCTAssertEqual(threads.map(\.id), ["list:team.x.com"])
        XCTAssertEqual(threads.first?.messages.count, 2)
    }

    func testAnUpdateAdoptsTheListOfTheEarliestQualifyingListMessage() {
        let first = meeting("<one>", from: pat, minutes: 1, list: "a.x.com")
        let second = meeting("<two>", from: pat, minutes: 2, list: "b.x.com")
        let stranger = meeting("<three>", from: eve, minutes: 3, organizer: "eve@y.net", list: "c.x.com")
        let update = meeting("<update>", from: pat, minutes: 5)
        let threads = Threader.thread([second, update, stranger, first], account: TrustAccount(address: me.address, name: ""), people: [])
        let joined = threads.first { $0.id == "list:a.x.com" }
        XCTAssertEqual(Set(joined?.messages.map(\.id) ?? []), ["mid:<one>", "mid:<update>"])
        XCTAssertEqual(joined?.subject, "a.x.com")
    }

    func testAnUpdatesOwnThreadDoesNotFollowItIntoTheList() {
        let post = meeting("<invite>", from: pat, minutes: 1, list: "team.x.com")
        let talk = message("<talk>", from: pat, minutes: 2, body: "Room changed")
        let update = meeting("<update>", from: pat, minutes: 5, inReplyTo: "<talk>")
        let threads = Threader.thread([post, talk, update], account: TrustAccount(address: me.address, name: ""), people: [])
        XCTAssertEqual(Set(threads.first { $0.id == "list:team.x.com" }?.messages.map(\.id) ?? []), ["mid:<invite>", "mid:<update>"])
        XCTAssertEqual(threads.first { $0.id != "list:team.x.com" }?.messages.map(\.id), ["mid:<talk>"])
    }

    private func fixture(_ name: String, in mailbox: String = "INBOX") throws -> Message {
        var message = Message(try FixtureMessage.load(name).envelope, in: "INBOX")
        message.mailboxName = mailbox
        return message
    }

    private func fixtureConversations(_ messages: [Message]) -> Set<Set<String>> {
        Set(Threader.thread(messages, account: TrustAccount(address: "me@example.org", name: ""), people: []).map { Set($0.messages.compactMap(\.messageID)) })
    }

    func testGoogleKeepsAnEventMovedToAnotherCalendarApartFromItsInvitation() throws {
        let found = fixtureConversations([
            try fixture("google-invitation"), try fixture("google-moved-update"), try fixture("google-moved-cancellation"),
        ])
        XCTAssertEqual(found, [["<xd580987913b21652@example.com>"], ["<x01b86228942a33d0@example.com>"], ["<xf95dfe0cf04376cc@example.com>"]])
    }

    func testAnICloudCancellationJoinsItsInvitationThroughTheOrganizersEmail() throws {
        let found = fixtureConversations([try fixture("icloud-invitation"), try fixture("icloud-cancellation")])
        XCTAssertEqual(found, [["<67714195.197024209.1796150593275@example.com>", "<1043545010.196156976.1796150896103@example.com>"]])
    }

    func testAnOutlookAnswerSentFromAnotherAppJoinsItsInvitation() throws {
        let found = fixtureConversations([try fixture("outlook-invitation"), try fixture("outlook-sent-answer", in: "Sent")])
        XCTAssertEqual(found, [["<x0ed7e7f708593139@example.com>", "<answer-outlook-invitation@example.org>"]])
    }

    func testAnExchangeCancelledOccurrenceJoinsItsSeries() throws {
        let found = fixtureConversations([try fixture("exchange-weekly"), try fixture("exchange-cancelled-occurrence")])
        XCTAssertEqual(found, [["<x141ae22c9bfd8430@example.com>", "<xb601ad919599669d@example.com>"]])
    }

    func testAnExchangeReplyToAnotherMeetingStaysApartFromAnInvitation() throws {
        let found = fixtureConversations([try fixture("exchange-invitation"), try fixture("exchange-reply")])
        XCTAssertEqual(found, [["<x02483b783cd3abb0@example.com>"], ["<x49c322684a463aa2@example.com>"]])
    }

    func testCPanelInvitationsForTwoMeetingsStayApart() throws {
        let found = fixtureConversations([try fixture("cpanel-invitation"), try fixture("cpanel-weekly")])
        XCTAssertEqual(found, [["<E1xYR75-00000004KE3-09Jo@example.com>"], ["<E1xYRId-00000004cNK-3I9c@example.com>"]])
    }

    // MARK: Thread rules

    private func lunchThread() -> ZirbeCore.Thread {
        let first = message("<a@x>", from: pat, minutes: 0, invite: invite("M1"))
        let chat = message("<b@x>", from: me, minutes: 5, inReplyTo: "<a@x>", body: "Can we do 1pm?")
        let update = message("<c@x>", from: pat, minutes: 10, invite: invite("M1", sequence: 1, summary: "Lunch at 1"))
        let reply = message("<d@x>", from: sam, minutes: 20,
                            invite: invite("M1", method: .reply, replyFrom: .init(claimedName: "Sam", address: "sam@x.com", status: .accepted)))
        let later = message("<e@x>", from: pat, minutes: 30, inReplyTo: "<a@x>", body: "See you there")
        return Threader.thread([first, chat, update, reply, later], account: TrustAccount(address: me.address, name: ""), people: []).first!
    }

    private let account = Account(emailAddress: "me@x.com", imapHost: "imap.x.com", smtpHost: "smtp.x.com")

    func testAnUpdateReplacesTheCardAndAnAnswerIsALine() {
        let thread = lunchThread()

        let visible = thread.conversationMessages.compactMap(\.messageID)
        XCTAssertEqual(visible, ["<a@x>", "<b@x>", "<c@x>", "<e@x>"], "the replaced invite stays a card; the answer is not a bubble")
        XCTAssertEqual(thread.messageCount, 4)
        let cards = thread.cards(account: account, draftsFolder: nil)
        XCTAssertEqual(cards["mid:<a@x>"]?.state, .replaced)
        XCTAssertEqual(cards["mid:<c@x>"]?.state, .live)
        XCTAssertEqual(cards["mid:<c@x>"]?.updated, true)
        XCTAssertEqual(cards["mid:<d@x>"]?.title, "Lunch at 1")

        let responses = thread.inviteResponses(cards: cards, account: account, names: names)
        XCTAssertEqual(responses.map(\.text), ["Sam accepted Lunch at 1"])
        let grouped = InviteResponse.byPrecedingMessage(responses, visible: thread.conversationMessages)
        XCTAssertEqual(grouped.underMessage["mid:<c@x>"]?.map(\.text), ["Sam accepted Lunch at 1"], "the line hangs under the latest bubble before it")
    }

    func testALoneAnswerThatStaysApartIsDrawnOnItsOwn() {
        let invitation = message("<a@x>", from: pat, minutes: 0, invite: invite("M1"))
        let ana = Participant(address: "ana@y.net", claimedName: "Ana")
        let answer = message("<b@x>", from: ana, minutes: 10, subject: "Accepted: Lunch",
                             invite: invite("M1", method: .reply, replyFrom: .init(claimedName: "Ana", address: "ana@y.net", status: .accepted)))
        let thread = Threader.thread([invitation, answer], account: TrustAccount(address: me.address, name: ""), people: []).first { $0.id == "mid:<b@x>" }!
        XCTAssertTrue(thread.conversationMessages.isEmpty)

        let responses = thread.inviteResponses(cards: thread.cards(account: account, draftsFolder: nil), account: account, names: names)
        let placed = InviteResponse.byPrecedingMessage(responses, visible: thread.conversationMessages)
        XCTAssertEqual(placed.alone.map(\.text), ["Ana accepted Lunch"])
        XCTAssertTrue(placed.underMessage.isEmpty)
    }

    func testATiedSequenceKeepsTheNewerMessage() {
        let first = message("<a@x>", from: pat, minutes: 0, invite: invite("M1", sequence: 1))
        let resend = message("<b@x>", from: pat, minutes: 10, invite: invite("M1", sequence: 1, summary: "Lunch (resent)"))
        let thread = Threader.thread([first, resend], account: TrustAccount(address: me.address, name: ""), people: []).first!
        XCTAssertEqual(thread.conversationMessages.map(\.messageID), ["<a@x>", "<b@x>"])
        let cards = thread.cards(account: account, draftsFolder: nil)
        XCTAssertEqual(cards["mid:<a@x>"]?.state, .replaced)
        XCTAssertEqual(cards["mid:<b@x>"]?.state, .live)
    }

    func testResponseLineTexts() {
        let first = message("<a@x>", from: pat, minutes: 0, invite: invite("M1"))
        let mine = message("<b@x>", from: me, minutes: 10,
                           invite: invite("M1", method: .reply, summary: "Accepted: Lunch", replyFrom: .init(address: "me@x.com", status: .accepted)))
        let maybe = message("<c@x>", from: sam, minutes: 20,
                            invite: invite("M1", method: .reply, replyFrom: .init(claimedName: "Sam", address: "sam@x.com", status: .tentative)))
        let counter = message("<d@x>", from: sam, minutes: 30,
                              invite: invite("M1", method: .counter, replyFrom: .init(claimedName: "Sam", address: "sam@x.com", status: .tentative)))
        let thread = Threader.thread([first, mine, maybe, counter], account: TrustAccount(address: me.address, name: ""), people: []).first!
        let responses = thread.inviteResponses(cards: thread.cards(account: account, draftsFolder: nil), account: account, names: names)
        XCTAssertEqual(responses.map(\.text), ["You accepted Lunch", "Sam said maybe to Lunch", "Sam proposed a new time for Lunch"])
    }

    func testAnAnswerWithoutAStatusHasNoLineAndNoPreview() async throws {
        let first = message("<a@x>", from: pat, minutes: 0, invite: invite("M1"))
        let bare = message("<b@x>", from: sam, minutes: 10,
                           invite: invite("M1", method: .reply, replyFrom: .init(claimedName: "Sam", address: "sam@x.com")), body: "")
        let thread = Threader.thread([first, bare], account: TrustAccount(address: me.address, name: ""), people: []).first!
        XCTAssertTrue(thread.inviteResponses(cards: thread.cards(account: account, draftsFolder: nil), account: account, names: names).isEmpty)

        let store = try MailStore()
        try await store.upsert(account)
        try await store.save([first, bare], accountID: account.id, mailboxName: "INBOX")
        try await store.rethread(accountID: account.id)
        let summaries = try await store.threadSummaries(accountID: account.id)
        XCTAssertEqual(summaries.count, 1)
        XCTAssertNil(summaries.first?.preview, "never Invitation: or Updated:")
    }

    // MARK: Store

    func testTheInviteRoundTripsThroughTheStoreAndFeedsTheSnippet() async throws {
        let store = try MailStore()
        let account = Account(emailAddress: "me@x.com", imapHost: "imap.x.com", smtpHost: "smtp.x.com")
        try await store.upsert(account)
        let header = Message(messageID: "<a@x>", uid: 1, subject: "Lunch", from: pat, to: [me], date: Date(timeIntervalSince1970: 0))
        try await store.save([header], accountID: account.id, mailboxName: "INBOX")
        try await store.rethread(accountID: account.id)

        let parsed = invite("M1", summary: "Lunch with Pat")
        try await store.storeBodies([header.id: FetchedBody(text: "", hasHTML: false, invite: parsed)], accountID: account.id)
        try await store.rethread(accountID: account.id)

        let summaries = try await store.threadSummaries(accountID: account.id)
        XCTAssertEqual(summaries.first?.preview, "Lunch with Pat", "an invite with no text previews as the meeting")
        let thread = try await store.thread(id: XCTUnwrap(summaries.first?.id), accountID: account.id)
        XCTAssertEqual(thread?.messages.first?.invite, parsed)
        XCTAssertEqual(thread?.messages.first?.bodyText, "")
        let hits = try await store.searchThreads(accountID: account.id, query: "lunch")
        XCTAssertEqual(hits.count, 1, "the meeting's words are searchable")

        // A header re-save and rethread (the next sync) must not wipe the invite.
        try await store.save([header], accountID: account.id, mailboxName: "INBOX")
        try await store.rethread(accountID: account.id)
        let again = try await store.thread(id: XCTUnwrap(summaries.first?.id), accountID: account.id)
        XCTAssertEqual(again?.messages.first?.invite, parsed)
    }

    // MARK: Sync

    private static let outlookInvite = """
    BEGIN:VCALENDAR\r
    METHOD:REQUEST\r
    BEGIN:VEVENT\r
    UID:MEETING-1\r
    SEQUENCE:%d\r
    SUMMARY:%@\r
    DTSTART;TZID=Central Standard Time:20260915T113000\r
    DTEND;TZID=Central Standard Time:20260915T124500\r
    ORGANIZER;CN=Pat:mailto:pat@x.com\r
    ATTENDEE;PARTSTAT=NEEDS-ACTION;CN=Me:mailto:me@x.com\r
    END:VEVENT\r
    END:VCALENDAR\r
    """

    private func calendar(sequence: Int, summary: String) -> String {
        String(format: Self.outlookInvite, sequence, summary)
    }

    func testAnInviteOnlyMessageGetsABodyAndUpdatesFoldIntoOneConversation() async throws {
        let store = try MailStore()
        let server = FakeMailServer()
        let account = Account(emailAddress: "me@x.com", imapHost: "imap.x.com", smtpHost: "smtp.x.com")
        let sync = SyncService(account: account, store: store, engine: server, sender: FakeMailSender())

        // The first invite: no plain or HTML part, only the calendar.
        await server.add(
            MailEnvelope(subject: "Lunch", from: "Pat <pat@x.com>", to: ["me@x.com"], date: Date(timeIntervalSince1970: 0), messageID: "<a@x>"),
            body: MessageBody(text: "", hasHTML: false, calendar: calendar(sequence: 0, summary: "Lunch"))
        )
        let firstSync = try await sync.syncInbox(login: .password("pw"))
        XCTAssertEqual(firstSync.map(\.preview), ["Lunch"])

        // The update arrives with no References header, as Outlook sends it.
        await server.add(
            MailEnvelope(subject: "Updated invitation: Lunch", from: "Pat <pat@x.com>", to: ["me@x.com"], date: Date(timeIntervalSince1970: 600), messageID: "<b@x>"),
            body: MessageBody(text: "Moved to 1pm", hasHTML: false, calendar: calendar(sequence: 1, summary: "Lunch at 1"))
        )
        let secondSync = try await sync.syncInbox(login: .password("pw"))

        XCTAssertEqual(secondSync.count, 1, "the update joined the meeting's conversation")
        XCTAssertEqual(secondSync.first?.id, firstSync.first?.id, "under the same id")
        XCTAssertEqual(secondSync.first?.preview, "Moved to 1pm")
        let thread = try await sync.loadConversation(id: XCTUnwrap(secondSync.first?.id), login: .password("pw"))
        XCTAssertEqual(thread?.messages.count, 2)
        XCTAssertEqual(thread?.conversationMessages.map(\.messageID), ["<a@x>", "<b@x>"], "the first card stays, replaced")
        let cards = try XCTUnwrap(thread).cards(account: account, draftsFolder: nil)
        XCTAssertEqual(cards["mid:<a@x>"]?.state, .replaced)
        XCTAssertEqual(cards["mid:<b@x>"]?.state, .live)
        let needing = try await store.latestMessagesNeedingBodies(accountID: account.id)
        XCTAssertTrue(needing.isEmpty, "an invite-only body is cached, not refetched every sync")
    }

    func testOpeningAConversationFollowsItIntoTheMeetingItJoined() async throws {
        let store = try MailStore()
        let server = FakeMailServer()
        let account = Account(emailAddress: "me@x.com", imapHost: "imap.x.com", smtpHost: "smtp.x.com")
        let sync = SyncService(account: account, store: store, engine: server, sender: FakeMailSender())

        // Two invites for one meeting arrive in the same sync. The backfill reads
        // only each thread's newest body, but here they are the newest of two
        // separate threads, so both are read and the rethread merges them.
        await server.add(
            MailEnvelope(subject: "Lunch", from: "Pat <pat@x.com>", to: ["me@x.com"], date: Date(timeIntervalSince1970: 0), messageID: "<a@x>"),
            body: MessageBody(text: "", hasHTML: false, calendar: calendar(sequence: 0, summary: "Lunch"))
        )
        await server.add(
            MailEnvelope(subject: "Updated: Lunch", from: "Pat <pat@x.com>", to: ["me@x.com"], date: Date(timeIntervalSince1970: 600), messageID: "<b@x>"),
            body: MessageBody(text: "", hasHTML: false, calendar: calendar(sequence: 1, summary: "Lunch"))
        )
        let summaries = try await sync.syncInbox(login: .password("pw"))
        XCTAssertEqual(summaries.count, 1)

        // A stale id from before the merge still opens the conversation.
        let opened = try await sync.loadConversation(id: "mid:<b@x>", login: .password("pw"))
        XCTAssertNil(opened, "the merged thread is not under the update's id")
        let current = try await sync.loadConversation(id: XCTUnwrap(summaries.first?.id), login: .password("pw"))
        XCTAssertEqual(current?.messages.count, 2)
    }
}
