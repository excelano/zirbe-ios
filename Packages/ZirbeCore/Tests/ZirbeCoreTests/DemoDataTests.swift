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
        let rows = MessageStack.rows(thread.messages, ownedBy: DemoData.account.ownAddresses)
        XCTAssertEqual(rows.map(\.isOwn), [false, false, true, false])
    }
}
