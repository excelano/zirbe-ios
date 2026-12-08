// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import XCTest
import ZirbeTrust
@testable import ZirbeCore

final class MeetingCardsTests: XCTestCase {
    private let me = "me@example.org"
    private let alias = "alias@example.org"

    private var account: Account {
        Account(emailAddress: me, imapHost: "imap.example.org", smtpHost: "smtp.example.org", aliases: [alias])
    }

    private func message(_ id: String, from: String, minute: Int) -> Message {
        Message(
            messageID: "<\(id)>",
            uid: UInt32(minute),
            subject: "Lunch",
            from: Participant(address: from),
            to: [Participant(address: me)],
            date: Date(timeIntervalSince1970: TimeInterval(minute * 60)),
            mailboxName: "INBOX"
        )
    }

    private func mail(_ id: String, from: String, minute: Int, method: Invite.Method, sequence: Int) -> Message {
        var mail = message(id, from: from, minute: minute)
        mail.subject = "Invitation: Lunch"
        mail.invite = Invite(
            uid: "lunch@x", sequence: sequence, method: method, summary: "Lunch",
            organizer: .init(address: "ana@example.com"), isCancelled: method == .cancel
        )
        return mail
    }

    private func invitation(_ id: String, minute: Int, sequence: Int) -> Message {
        mail(id, from: "ana@example.com", minute: minute, method: .request, sequence: sequence)
    }

    private func answer(_ id: String, from: String, minute: Int, sequence: Int, status: Invite.ParticipationStatus) -> Message {
        var mail = mail(id, from: from, minute: minute, method: .reply, sequence: sequence)
        mail.invite?.attendees = [.init(address: from, status: status)]
        return mail
    }

    private func marked(_ messages: [Message], draftsFolder: String? = "Drafts") -> [MeetingCard?] {
        let cards = MeetingCards.mark(messages, account: account, draftsFolder: draftsFolder)
        return messages.map { cards[$0.id] }
    }

    private func state(_ card: MeetingCard?, file: StaticString = #filePath, line: UInt = #line) -> MeetingCard.State? {
        XCTAssertNotNil(card, "a card", file: file, line: line)
        return card?.state
    }

    private func occurrence() -> Moment {
        .at(Date(timeIntervalSince1970: 1_794_830_400))
    }

    func testTheNewestUpdateIsLive() {
        let found = marked([invitation("a", minute: 1, sequence: 0), invitation("b", minute: 2, sequence: 1)])
        XCTAssertEqual(state(found[0]), .replaced)
        XCTAssertEqual(state(found[1]), .live)
    }

    func testEqualSequenceGoesByStamp() {
        var first = invitation("a", minute: 1, sequence: 1)
        var second = invitation("b", minute: 2, sequence: 1)
        first.invite?.stamp = Date(timeIntervalSince1970: 1_793_577_600)
        second.invite?.stamp = Date(timeIntervalSince1970: 1_793_491_200)
        let found = marked([first, second])
        XCTAssertEqual(state(found[0]), .live)
        XCTAssertEqual(state(found[1]), .replaced)
    }

    func testACancellationMakesEarlierCardsCancelled() {
        let found = marked([
            invitation("a", minute: 1, sequence: 0),
            mail("b", from: "ana@example.com", minute: 2, method: .cancel, sequence: 1),
        ])
        XCTAssertEqual(state(found[0]), .cancelled)
        XCTAssertEqual(state(found[1]), .live)
    }

    func testACancelledOccurrenceLeavesTheSeriesLive() {
        var cancel = mail("b", from: "ana@example.com", minute: 2, method: .cancel, sequence: 1)
        cancel.invite?.recurrenceID = occurrence()
        let found = marked([invitation("a", minute: 1, sequence: 0), cancel])
        XCTAssertEqual(state(found[0]), .live)
        XCTAssertEqual(state(found[1]), .live)
    }

    func testCancellingTheSeriesCancelsItsOccurrences() {
        var single = invitation("b", minute: 2, sequence: 0)
        single.invite?.recurrenceID = occurrence()
        let found = marked([
            invitation("a", minute: 1, sequence: 0),
            single,
            mail("c", from: "ana@example.com", minute: 3, method: .cancel, sequence: 1),
        ])
        XCTAssertEqual(state(found[0]), .cancelled)
        XCTAssertEqual(state(found[1]), .cancelled)
        XCTAssertEqual(state(found[2]), .live)
    }

    func testACopyInTwoFoldersIsNotItsOwnUpdate() {
        let inbox = invitation("a", minute: 1, sequence: 0)
        var trash = inbox
        trash.mailboxName = "Trash"
        trash.uid = 9
        let cards = MeetingCards.mark([inbox, trash], account: account, draftsFolder: nil)
        XCTAssertEqual(cards[inbox.id]?.state, .live)
        XCTAssertEqual(cards[inbox.id]?.updated, false)
    }

    func testMyAnswerInSentIsShown() {
        var reply = answer("b", from: me, minute: 2, sequence: 0, status: .accepted)
        reply.mailboxName = "Sent"
        let found = marked([invitation("a", minute: 1, sequence: 0), reply])
        XCTAssertEqual(found[0]?.mine, MyAnswer(status: .accepted, address: me))
        XCTAssertEqual(state(found[1]), .live)
        XCTAssertNil(found[1]?.mine)
    }

    func testAnAnswerFromAnAliasNamesTheAlias() {
        let found = marked([invitation("a", minute: 1, sequence: 0), answer("b", from: alias, minute: 2, sequence: 0, status: .declined)])
        XCTAssertEqual(found[0]?.mine, MyAnswer(status: .declined, address: alias))
    }

    func testAnAnswerFromSomeoneElseIsNotMine() {
        let found = marked([
            invitation("a", minute: 1, sequence: 0),
            answer("b", from: "ben@example.com", minute: 2, sequence: 0, status: .accepted),
        ])
        XCTAssertNil(found[0]?.mine)
    }

    func testAnAnswerToAnOlderSequenceIsNotShown() {
        let found = marked([
            invitation("a", minute: 1, sequence: 0),
            answer("b", from: me, minute: 2, sequence: 0, status: .accepted),
            invitation("c", minute: 3, sequence: 1),
        ])
        XCTAssertNil(found[2]?.mine)
        XCTAssertEqual(state(found[0]), .replaced)
        XCTAssertNil(found[0]?.mine)
    }

    func testACounterFromSomeoneElseListingMeIsNotMyAnswer() {
        var counter = mail("b", from: "ben@example.com", minute: 2, method: .counter, sequence: 0)
        counter.invite?.attendees = [.init(address: "ben@example.com"), .init(address: me, status: .accepted)]
        let found = marked([invitation("a", minute: 1, sequence: 0), counter])
        XCTAssertNil(found[0]?.mine)
    }

    func testAnAnswerHeldOnlyInDraftsIsNotMine() {
        var reply = answer("b", from: me, minute: 2, sequence: 0, status: .accepted)
        reply.mailboxName = "Drafts"
        let found = marked([invitation("a", minute: 1, sequence: 0), reply])
        XCTAssertNil(found[0]?.mine)
    }

    func testTheSameAnswerInSentIsMine() {
        var reply = answer("b", from: me, minute: 2, sequence: 0, status: .accepted)
        reply.mailboxName = "Sent"
        let found = marked([invitation("a", minute: 1, sequence: 0), reply])
        XCTAssertEqual(found[0]?.mine, MyAnswer(status: .accepted, address: me))
    }

    func testASeriesCancellationIsComparedByStampNotSequence() {
        var single = invitation("a", minute: 1, sequence: 2)
        single.invite?.recurrenceID = occurrence()
        let found = marked([single, mail("b", from: "ana@example.com", minute: 2, method: .cancel, sequence: 1)])
        XCTAssertEqual(state(found[0]), .cancelled)
    }

    func testAMissingStampReadsAsTheMessageDate() {
        var stamped = invitation("a", minute: 1, sequence: 1)
        stamped.invite?.stamp = Date(timeIntervalSince1970: 0)
        let found = marked([stamped, invitation("b", minute: 2, sequence: 1)])
        XCTAssertEqual(state(found[0]), .replaced)
        XCTAssertEqual(state(found[1]), .live)
    }

    func testTheNewestOfMyAnswersWins() {
        let found = marked([
            invitation("a", minute: 1, sequence: 0),
            answer("b", from: me, minute: 2, sequence: 0, status: .accepted),
            answer("c", from: me, minute: 3, sequence: 0, status: .tentative),
        ])
        XCTAssertEqual(found[0]?.mine?.status, .tentative)
    }

    func testInvitedAsNamesTheAlias() {
        var aliased = invitation("a", minute: 1, sequence: 0)
        aliased.invite?.attendees = [.init(address: alias)]
        var direct = invitation("b", minute: 2, sequence: 1)
        direct.invite?.attendees = [.init(address: me)]
        let found = marked([aliased, direct])
        XCTAssertEqual(found[0]?.invitedAs, alias)
        XCTAssertNil(found[1]?.invitedAs)
    }

    func testExchangePrefixesAreDropped() {
        var cancel = mail("b", from: "ana@example.com", minute: 2, method: .cancel, sequence: 1)
        cancel.invite?.summary = "Canceled: Lunch"
        XCTAssertEqual(marked([invitation("a", minute: 1, sequence: 0), cancel])[1]?.title, "Lunch")

        let prefixes: [(String, Invite.Method)] = [
            ("Canceled: ", .cancel),
            ("Cancelled: ", .cancel),
            ("Accepted: ", .reply),
            ("Declined: ", .reply),
            ("Tentative: ", .reply),
            ("Tentatively accepted: ", .reply),
        ]
        for (prefix, method) in prefixes {
            var alone = mail("x", from: "ana@example.com", minute: 1, method: method, sequence: 0)
            alone.invite?.summary = "\(prefix)Dinner"
            XCTAssertEqual(marked([alone])[0]?.title, "Dinner", prefix)
        }

        var request = invitation("y", minute: 1, sequence: 0)
        request.invite?.summary = "Canceled: a policy"
        XCTAssertEqual(marked([request])[0]?.title, "Canceled: a policy")
    }

    func testACancelledSeriesRequestCancelsItsOccurrences() {
        var series = invitation("a", minute: 2, sequence: 1)
        series.invite?.isCancelled = true
        var single = invitation("b", minute: 1, sequence: 0)
        single.invite?.recurrenceID = occurrence()
        let found = marked([single, series])
        XCTAssertEqual(state(found[0]), .cancelled)
        XCTAssertEqual(state(found[1]), .live)
    }

    func testMyAnswerIsFoundAmongSeveralAttendees() {
        var reply = answer("b", from: me, minute: 2, sequence: 0, status: .accepted)
        reply.invite?.attendees.insert(.init(address: "ben@example.com", status: .declined), at: 0)
        reply.invite?.attendees[1].address = "Me@Example.org"
        let found = marked([invitation("a", minute: 1, sequence: 0), reply])
        XCTAssertEqual(found[0]?.mine, MyAnswer(status: .accepted, address: me))
    }

    func testSomeoneElsesAnswerInAReplyFromMeIsNotMine() {
        var reply = answer("b", from: me, minute: 2, sequence: 0, status: .accepted)
        reply.invite?.attendees[0].address = "ben@example.com"
        reply.invite?.attendees.append(.init(address: "cy@example.com", status: .declined))
        let found = marked([invitation("a", minute: 1, sequence: 0), reply])
        XCTAssertNil(found[0]?.mine)
    }

    func testALaterAnswerWithoutASequenceCounts() {
        let early = answer("early", from: me, minute: 1, sequence: 0, status: .declined)
        let found = marked([early, invitation("a", minute: 2, sequence: 2), answer("late", from: me, minute: 3, sequence: 0, status: .accepted)])
        XCTAssertEqual(found[1]?.mine?.status, .accepted)
        XCTAssertNil(marked([early, invitation("a", minute: 2, sequence: 2)])[1]?.mine)
    }

    func testAMessageWithoutAnInviteHasNoCard() {
        XCTAssertNil(marked([message("a", from: "ana@example.com", minute: 1)])[0])
    }

    func testAnUpdateIsMarkedUpdatedAndAnAnswerNever() {
        let found = marked([
            invitation("a", minute: 1, sequence: 0),
            invitation("b", minute: 2, sequence: 0),
            answer("c", from: "ben@example.com", minute: 3, sequence: 0, status: .accepted),
        ])
        XCTAssertEqual(found.map { $0?.updated }, [false, true, false])
    }

    func testARelayedInvitationNamesItsOrganizer() {
        var relayed = invitation("a", minute: 1, sequence: 0)
        relayed.from = Participant(address: "noreply@example.net")
        relayed.invite?.organizer = .init(claimedName: "Ana", address: "ana@example.com")
        XCTAssertEqual(MeetingCards.relayedOrganizer(of: relayed)?.address, "ana@example.com")
        XCTAssertNil(MeetingCards.relayedOrganizer(of: invitation("b", minute: 1, sequence: 0)))
        var fromAttendee = relayed
        fromAttendee.invite?.attendees = [.init(address: "noreply@example.net")]
        XCTAssertNil(MeetingCards.relayedOrganizer(of: fromAttendee))
        var reply = answer("c", from: "ben@example.com", minute: 2, sequence: 0, status: .accepted)
        reply.invite?.attendees = []
        XCTAssertNil(MeetingCards.relayedOrganizer(of: reply))
    }

    func testMeetingLines() {
        func line(_ method: Invite.Method, _ status: Invite.ParticipationStatus?, mine: Bool = false) -> String? {
            var message = mail("a", from: "ana@example.com", minute: 1, method: method, sequence: 0)
            message.invite?.attendees = [.init(claimedName: "Ana from Accounts", address: "ana@example.com", status: status)]
            return MeetingCards.line(for: message, title: "Lunch", mine: mine, names: names)
        }
        let names = Trust(lists: TrustLists(knownSenders: [KnownSender(entry: "ana@example.com", name: "Ana")]), book: [], accounts: [])
        XCTAssertEqual(line(.reply, .accepted), "Ana accepted Lunch")
        XCTAssertEqual(line(.reply, .declined), "Ana declined Lunch")
        XCTAssertEqual(line(.reply, .tentative), "Ana said maybe to Lunch")
        XCTAssertEqual(line(.reply, .delegated), "Ana answered Lunch")
        XCTAssertEqual(line(.reply, .accepted, mine: true), "You accepted Lunch")
        XCTAssertEqual(line(.counter, .tentative), "Ana proposed a new time for Lunch")
        XCTAssertNil(line(.reply, nil), "an answer with no status has no line")
        XCTAssertEqual(line(.request, nil), "Lunch")
        XCTAssertEqual(line(.publish, nil), "Lunch")
        XCTAssertEqual(line(.cancel, nil), "Cancelled: Lunch")
        var cancelled = invitation("b", minute: 1, sequence: 0)
        cancelled.invite?.isCancelled = true
        XCTAssertEqual(MeetingCards.line(for: cancelled, title: "Lunch", mine: false, names: names), "Cancelled: Lunch")
        var unknown = mail("c", from: "pay@gmail.com", minute: 1, method: .reply, sequence: 0)
        unknown.invite?.attendees = [.init(claimedName: "PayPal", address: "pay@gmail.com", status: .accepted)]
        XCTAssertEqual(MeetingCards.line(for: unknown, title: "Lunch", mine: false, names: names), "pay@gmail.com accepted Lunch")
    }
}

extension MeetingCardsTests {
    private struct Shown {
        var conversation: String
        var card: MeetingCard
        var start: Moment?
        var organizer: String?
    }

    private func delivered(_ mail: [(folder: String, name: String)]) throws -> [ZirbeCore.Thread] {
        let messages = try mail.map { folder, name in
            var message = Message(try FixtureMessage.load(name).envelope, in: "INBOX")
            message.mailboxName = folder
            return message
        }
        return Threader.thread(messages, account: account.trustAccount, people: [])
    }

    private func shown(_ threads: [ZirbeCore.Thread], _ messageID: String, file: StaticString = #filePath, line: UInt = #line) throws -> Shown {
        for thread in threads {
            guard let message = thread.messages.first(where: { $0.messageID == messageID }) else { continue }
            let card = try XCTUnwrap(thread.cards(account: account, draftsFolder: "Drafts")[message.id], "a card", file: file, line: line)
            return Shown(conversation: thread.id, card: card, start: message.invite?.start, organizer: message.invite?.organizer?.address)
        }
        return try XCTUnwrap(nil as Shown?, "\(messageID) held", file: file, line: line)
    }

    private func at(_ instant: String) -> Moment? {
        ISO8601DateFormatter().date(from: instant).map(Moment.at)
    }

    func testGoogleKeepsAnEventMovedToAnotherCalendarApartFromItsInvitation() throws {
        let threads = try delivered([
            ("INBOX", "google-invitation"), ("INBOX", "google-moved-update"), ("INBOX", "google-moved-cancellation"),
        ])
        let invitation = try shown(threads, "<xd580987913b21652@example.com>")
        let update = try shown(threads, "<x01b86228942a33d0@example.com>")
        let cancellation = try shown(threads, "<xf95dfe0cf04376cc@example.com>")
        for shown in [invitation, update, cancellation] {
            XCTAssertEqual(shown.card.title, "Unitempo move test google (delete me)")
            XCTAssertEqual(shown.start, at("2026-12-20T15:00:00Z"))
            XCTAssertNil(shown.card.mine)
            XCTAssertEqual(shown.card.state, .live)
        }
        XCTAssertNotEqual(invitation.conversation, update.conversation)
        XCTAssertNotEqual(invitation.conversation, cancellation.conversation)
        XCTAssertNotEqual(update.conversation, cancellation.conversation)
    }

    func testAGoogleWebInvitationStartsAtNoonInChicago() throws {
        let invitation = try shown(try delivered([("INBOX", "google-web-invitation")]), "<x6f407ef3f1dd4310@example.com>")
        XCTAssertEqual(invitation.card.title, "Test from gmail")
        XCTAssertEqual(invitation.start, at("2026-12-01T18:00:00Z"))
        XCTAssertEqual(invitation.organizer, "organizer-google-web@example.com")
        XCTAssertEqual(invitation.card.state, .live)
        XCTAssertNil(invitation.card.mine)
        XCTAssertNil(invitation.card.invitedAs)
    }

    func testAnExchangeInvitationInUTC() throws {
        let invitation = try shown(try delivered([("INBOX", "exchange-invitation")]), "<x02483b783cd3abb0@example.com>")
        XCTAssertEqual(invitation.card.title, "Unitempo M11 from Microsoft")
        XCTAssertEqual(invitation.start, at("2026-12-11T16:00:00Z"))
        XCTAssertEqual(invitation.card.state, .live)
        XCTAssertNil(invitation.card.mine)
    }

    func testAnExchangeSeriesStaysLiveBesideItsCancelledOccurrence() throws {
        let threads = try delivered([("INBOX", "exchange-weekly"), ("INBOX", "exchange-cancelled-occurrence")])
        let series = try shown(threads, "<x141ae22c9bfd8430@example.com>")
        let single = try shown(threads, "<xb601ad919599669d@example.com>")
        XCTAssertEqual(series.conversation, single.conversation)
        XCTAssertEqual(series.card.title, "Unitempo Zirbe weekly")
        XCTAssertEqual(series.start, at("2026-12-11T16:00:00Z"))
        XCTAssertEqual(series.card.state, .live)
        XCTAssertEqual(single.card.title, "Unitempo Zirbe weekly")
        XCTAssertEqual(single.start, at("2026-12-18T16:00:00Z"))
        XCTAssertEqual(single.card.state, .live)
    }

    func testAnExchangeReplyWithoutItsInvitationIsTitledByItsMeeting() throws {
        let reply = try shown(try delivered([("INBOX", "exchange-reply")]), "<x49c322684a463aa2@example.com>")
        XCTAssertEqual(reply.card.title, "Unitempo M15 Windows invite")
        XCTAssertEqual(reply.start, at("2026-12-03T15:00:00Z"))
        XCTAssertEqual(reply.card.state, .live)
        XCTAssertNil(reply.card.mine)
    }

    func testAnOutlookInvitationShowsTheAnswerSentFromAnotherApp() throws {
        let threads = try delivered([("INBOX", "outlook-invitation"), ("Sent", "outlook-sent-answer")])
        let invitation = try shown(threads, "<x0ed7e7f708593139@example.com>")
        let answer = try shown(threads, "<answer-outlook-invitation@example.org>")
        XCTAssertEqual(invitation.conversation, answer.conversation)
        XCTAssertEqual(invitation.card.title, "Test from Zirbe Test (outlook.com personal)")
        XCTAssertEqual(invitation.start, at("2026-12-01T17:00:00Z"))
        XCTAssertEqual(invitation.card.state, .live)
        XCTAssertEqual(invitation.card.mine, MyAnswer(status: .accepted, address: me))
        XCTAssertEqual(answer.card.title, invitation.card.title)
        XCTAssertNil(answer.card.mine)
    }

    func testCPanelInvitationsNameTheirOrganizerOnlyInTheCalendarPart() throws {
        let threads = try delivered([("INBOX", "cpanel-invitation"), ("INBOX", "cpanel-weekly")])
        let single = try shown(threads, "<E1xYR75-00000004KE3-09Jo@example.com>")
        let weekly = try shown(threads, "<E1xYRId-00000004cNK-3I9c@example.com>")
        XCTAssertNotEqual(single.conversation, weekly.conversation)
        for shown in [single, weekly] {
            XCTAssertEqual(shown.organizer, "organizer-cpanel@example.com")
            XCTAssertNil(shown.card.mine)
            XCTAssertNil(shown.card.invitedAs)
        }
        XCTAssertEqual(single.card.title, "Zirbe probe cpanel single")
        XCTAssertEqual(single.start, at("2026-12-15T17:00:00Z"))
        XCTAssertEqual(single.card.state, .live)
        XCTAssertEqual(weekly.card.title, "Zirbe probe cpanel weekly")
        XCTAssertEqual(weekly.start, at("2026-12-16T16:00:00Z"))
        XCTAssertEqual(weekly.card.state, .live)
    }

    func testAProtonInvitationInChicagoTime() throws {
        let invitation = try shown(try delivered([("INBOX", "proton-invitation")]), "<proton-invitation@example.com>")
        XCTAssertEqual(invitation.card.title, "Test invitation from Proton")
        XCTAssertEqual(invitation.start, at("2026-12-01T20:00:00Z"))
        XCTAssertEqual(invitation.organizer, "organizer-proton@example.com")
        XCTAssertEqual(invitation.card.state, .live)
        XCTAssertNil(invitation.card.mine)
        XCTAssertNil(invitation.card.invitedAs)
    }

    func testAnICloudCancellationJoinsItsInvitationThroughTheOrganizersEmail() throws {
        let threads = try delivered([("INBOX", "icloud-invitation"), ("INBOX", "icloud-cancellation")])
        let invitation = try shown(threads, "<67714195.197024209.1796150593275@example.com>")
        let cancellation = try shown(threads, "<1043545010.196156976.1796150896103@example.com>")
        XCTAssertEqual(invitation.conversation, cancellation.conversation)
        for shown in [invitation, cancellation] {
            XCTAssertEqual(shown.card.title, "Zirbe probe icloud mail")
            XCTAssertEqual(shown.start, at("2026-12-17T16:00:00Z"))
            XCTAssertEqual(shown.organizer, "organizer-icloud@example.com")
            XCTAssertNil(shown.card.mine)
        }
        XCTAssertEqual(invitation.card.state, .cancelled)
        XCTAssertEqual(cancellation.card.state, .live)
    }

    func testAPublishedSignUpSlotShowsAsALiveCard() throws {
        let slot = try shown(try delivered([("INBOX", "publish-signup")]), "<signup-confirmation-4821@example.com>")
        XCTAssertEqual(slot.card.title, "Pancake breakfast: Kitchen helper")
        XCTAssertEqual(slot.start, at("2027-01-09T13:30:00Z"))
        XCTAssertEqual(slot.card.state, .live)
        XCTAssertNil(slot.card.mine)
    }

    func testAnAnswerCountsOnceItsRowIsFiledOutsideDrafts() throws {
        let answered = "<x0ed7e7f708593139@example.com>"
        let inDrafts = try delivered([("INBOX", "outlook-invitation"), ("Drafts", "outlook-sent-answer")])
        XCTAssertNil(try shown(inDrafts, answered).card.mine)
        let inTrash = try delivered([("INBOX", "outlook-invitation"), ("Trash", "outlook-sent-answer")])
        XCTAssertEqual(try shown(inTrash, answered).card.mine, MyAnswer(status: .accepted, address: me))
    }
}
