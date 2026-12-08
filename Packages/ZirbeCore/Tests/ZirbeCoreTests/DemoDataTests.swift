// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)
//
// The demo seed must always load: it is what screenshots and the App Review
// demo run on, and a seed that throws leaves the app on its splash screen.

import XCTest
import ZirbeTrust
@testable import ZirbeCore

final class DemoDataTests: XCTestCase {
    func testTheDemoListsFillEverySectionAndHoldEntriesTheRulesRefuse() {
        let lists = DemoData.trustLists

        XCTAssertTrue(lists.knownSenders.contains { $0.name != nil })
        XCTAssertTrue(lists.knownSenders.contains { $0.name == nil })
        XCTAssertFalse(lists.favorites.isEmpty)
        XCTAssertTrue(lists.favorites.contains { Broad.sender($0) != nil })
        XCTAssertTrue(lists.approvedSites.contains { Broad.site($0) == nil })
        XCTAssertTrue(lists.approvedSites.contains { Broad.site($0) != nil })
    }

    func testTheLinksEmailHoldsEveryKindOfLinkAndTheApprovedSiteIsSeeded() {
        XCTAssertTrue(DemoData.trustLists.approvedSites.contains("fernweh.example"))
        XCTAssertFalse(DemoData.trustLists.approvedSites.contains("harrowgate-masonry.example"))
        for href in [
            "https://fernweh.example/winter",
            "https://lindenmoor-offers.example/spring",
            "https://claims-desk.example/refund",
            "https://allotment-notes.example/wp-content/uploads/calendar.html",
            "https://eur01.safelinks.protection.outlook.com/?url=https%3A%2F%2Fseedswap.example%2Fspring",
            "https://docs.google.com/forms/d/e/demo/viewform",
            "https://tiny-offer.example/claim",
            "https://pay-portal.example/q",
        ] {
            XCTAssertTrue(DemoData.linksPage.contains("href=\"\(href)"), href)
        }
    }

    func testTheDemoBlocksSendersOnBothAccounts() async throws {
        let store = try MailStore()
        try await DemoData.seed(into: store)
        try await DemoData.seedSecondAccount(into: store)

        let first = try await store.blockedSenders(accountID: DemoData.account.id)
        let second = try await store.blockedSenders(accountID: DemoData.secondAccount.id)
        XCTAssertFalse(first.isEmpty)
        XCTAssertFalse(second.isEmpty)
        XCTAssertFalse(Set(first).isDisjoint(with: second), "one address blocked on both shows a line per account")
        let summaries = try await store.threadSummaries(accountID: DemoData.secondAccount.id)
        XCTAssertTrue(summaries.isEmpty)
    }

    /// Demo mode reaches no server: a reply goes through the demo transports
    /// and is recorded as sent. Real transports could only fail here, at best,
    /// since the demo account's password is not real.
    @MainActor
    func testADemoReplyIsSentWithoutAServer() async throws {
        let store = try MailStore()
        try await DemoData.seed(into: store)
        let model = DemoData.model(store: store)
        let summaries = try await store.threadSummaries(accountID: DemoData.account.id)
        let cabin = try XCTUnwrap(summaries.first { $0.subject == "Cabin weekend" })
        let loaded = try await store.thread(id: cabin.id, accountID: DemoData.account.id)
        let thread = try XCTUnwrap(loaded)

        let sent = await model.sendReply(to: thread, body: "Bringing the board games too")
        let updated = try XCTUnwrap(sent, model.errorMessage ?? "no thread came back")

        let reply = try XCTUnwrap(updated.messages.last)
        XCTAssertTrue(reply.bodyText?.hasPrefix("Bringing the board games too") == true)
        XCTAssertEqual(reply.sendState, .sent)
    }

    func testDemoTransportsAnswerReadsWithoutTheNetwork() async throws {
        let demo = DemoTransport()
        do {
            _ = try await demo.mailboxState(in: "INBOX")
            XCTFail("a demo read has no server to answer it")
        } catch is DemoTransport.Offline {}
    }

    func testTheSeedLoadsAndThreadsTheMeetingAsOneConversation() async throws {
        let store = try MailStore()
        try await DemoData.seed(into: store)

        let summaries = try await store.threadSummaries(accountID: DemoData.account.id)
        XCTAssertGreaterThan(summaries.count, 3)
        let meeting = try XCTUnwrap(summaries.first { $0.subject.contains("planning call") })
        XCTAssertEqual(meeting.preview, "daniel.okafor@gmail.com accepted Cabin weekend planning call")
        let loaded = try await store.thread(id: meeting.id, accountID: DemoData.account.id)
        let thread = try XCTUnwrap(loaded)
        XCTAssertEqual(thread.messages.count, 3)
        XCTAssertEqual(thread.conversationMessages.count, 2, "the replaced invite stays as a card; the answer is a line")
        let cards = thread.cards(account: DemoData.account, draftsFolder: nil)
        XCTAssertEqual(thread.conversationMessages.map { cards[$0.id]?.state }, [.replaced, .live])
        XCTAssertEqual(
            thread.inviteResponses(cards: cards, account: DemoData.account, names: Trust(lists: DemoData.trustLists, book: [], accounts: [])).map(\.text),
            ["daniel.okafor@gmail.com accepted Cabin weekend planning call"]
        )
    }

    func testEachDemoMeetingMessageCarriesTheCalendarItShows() async throws {
        let store = try MailStore()
        try await DemoData.seed(into: store)

        let summaries = try await store.threadSummaries(accountID: DemoData.account.id)
        let meeting = try XCTUnwrap(summaries.first { $0.subject.contains("planning call") })
        let thread = try await store.thread(id: meeting.id, accountID: DemoData.account.id)
        for message in try XCTUnwrap(thread).messages {
            let invite = try XCTUnwrap(message.invite)
            XCTAssertEqual(InviteParser.parse(iCalendar: invite.ics), invite)
        }
    }

    func testTheCabinConversationCarriesAVoiceMessage() async throws {
        let store = try MailStore()
        try await DemoData.seed(into: store)

        let summaries = try await store.threadSummaries(accountID: DemoData.account.id)
        let cabin = try XCTUnwrap(summaries.first { $0.subject == "Cabin weekend" })
        XCTAssertEqual(cabin.media, .audio)
    }

    func testTheDemoUsersOwnMessagesAreHeldInSentAndDrawnAsTheirs() async throws {
        let store = try MailStore()
        try await DemoData.seed(into: store)

        let summaries = try await store.threadSummaries(accountID: DemoData.account.id)
        let cabin = try XCTUnwrap(summaries.first { $0.subject == "Cabin weekend" })
        let loaded = try await store.thread(id: cabin.id, accountID: DemoData.account.id)
        let thread = try XCTUnwrap(loaded)
        let rows = MessageStack.rows(thread.messages, ownedBy: DemoData.account.trustAccount)
        XCTAssertEqual(rows.map(\.isOwn), [false, false, true, false])
    }

    private static let samples: Set<String> = [
        "Quote for the garden wall", "Delivery attempt missed", "Your statement is ready", "Your card expires soon",
        "Verify your login", "Your order has shipped", "tidewell-parcel.example",
    ]

    func testTheSampleSendersCarryTheirWarningsAndNoOneElseDoes() async throws {
        let store = try MailStore()
        try await DemoData.seed(into: store)
        let summaries = try await store.threadSummaries(accountID: DemoData.account.id)
        let subjects = Dictionary(uniqueKeysWithValues: summaries.map { ($0.id, $0.subject) })
        let trust = Trust(lists: DemoData.trustLists, book: [], accounts: [DemoData.account.trustAccount])

        let judged = trust.judge(try await store.trustFacts(accountID: DemoData.account.id)).conversations

        var warned: [String: [SenderWarning]] = [:]
        for conversation in judged where conversation.messages.contains(where: { !$0.warnings.isEmpty }) {
            warned[subjects[conversation.id] ?? conversation.id] = conversation.messages.flatMap(\.warnings)
        }
        XCTAssertEqual(warned, [
            "Quote for the garden wall": [.fakeReply],
            "Delivery attempt missed": [.invisible],
            "Your statement is ready": [.addressInName(domain: "glenmoor-pay.example")],
            "Your card expires soon": [.lookAlike(domain: "riverside-libary.example", like: "riverside-library.example")],
            "Verify your login": [.mixedScript(from: "supp\u{043E}rt@cedar-bank.example")],
        ])
        let samples = judged.filter { Self.samples.contains(subjects[$0.id] ?? "") }
        XCTAssertEqual(samples.count, Self.samples.count)
        XCTAssertTrue(samples.allSatisfy { !$0.known && $0.messages.allSatisfy(\.firstFrom) })
    }

    func testTheSamplesShowBothNotesAndAListTitledByItsSendersDomain() async throws {
        let store = try MailStore()
        try await DemoData.seed(into: store)
        let summaries = try await store.threadSummaries(accountID: DemoData.account.id)

        let order = try XCTUnwrap(summaries.first { $0.subject == "Your order has shipped" })
        let loaded = try await store.thread(id: order.id, accountID: DemoData.account.id)
        let message = try XCTUnwrap(loaded?.messages.first)
        let notes = SenderNotes(from: message.from?.address, replyTo: message.replyTo.map(\.address), own: false)
        XCTAssertEqual(notes.notes(first: true), ["Replies go to refunds@quick-refunds.example", "First message from this address"])
        XCTAssertNotNil(summaries.first { $0.subject == "tidewell-parcel.example" })
    }

    func testTheSamplesSitBelowEveryFriendlyConversation() async throws {
        let store = try MailStore()
        try await DemoData.seed(into: store)

        let subjects = try await store.threadSummaries(accountID: DemoData.account.id).map(\.subject)

        let firstSample = try XCTUnwrap(subjects.firstIndex { Self.samples.contains($0) })
        XCTAssertEqual(subjects.count - firstSample, Self.samples.count, "\(subjects)")
    }
}
