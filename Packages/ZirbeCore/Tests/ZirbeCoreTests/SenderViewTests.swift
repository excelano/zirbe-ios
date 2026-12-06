// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import XCTest
@testable import ZirbeCore

final class SenderViewTests: XCTestCase {
    private func summary(_ id: String, unread: Int = 0, media: MessageMedia = []) -> ThreadSummary {
        ThreadSummary(
            id: id, accountID: "me@example.com", subject: id, participants: [], lastActivity: nil,
            isUnread: unread > 0, unreadCount: unread, messageCount: max(unread, 1), media: media
        )
    }

    private let known: Bool? = true
    private let stranger: Bool? = false

    func testKnownShowsKnownConversationsAndUnknownTheRest() {
        XCTAssertTrue(SenderView.known.shows(known, together: false, searching: false))
        XCTAssertFalse(SenderView.unknown.shows(known, together: false, searching: false))
        XCTAssertTrue(SenderView.unknown.shows(stranger, together: false, searching: false))
        XCTAssertFalse(SenderView.known.shows(stranger, together: false, searching: false))
    }

    func testAConversationNotJudgedYetIsInUnknownAlone() {
        XCTAssertEqual(SenderView.of(nil), .unknown)
        XCTAssertTrue(SenderView.unknown.shows(nil, together: false, searching: false))
        XCTAssertFalse(SenderView.known.shows(nil, together: false, searching: false))
    }

    func testAllSendersTogetherOrASearchShowsEverythingInBothViews() {
        for view in [SenderView.known, .unknown] {
            for judged in [known, stranger, nil] {
                XCTAssertTrue(view.shows(judged, together: true, searching: false))
                XCTAssertTrue(view.shows(judged, together: false, searching: true))
            }
        }
    }

    private func split(_ summaries: [ThreadSummary], filter: InboxFilter, _ placed: [String: Bool]) -> SenderSplit? {
        SenderSplit.of(summaries, in: .known, filter: filter, together: false, judged: true, keeping: nil) { placed[$0.id] }
    }

    func testUnknownCountsTheUnreadMessagesOfUnknownConversations() {
        let summaries = [summary("ana", unread: 2), summary("bo", unread: 3), summary("cy"), summary("dee", unread: 1)]
        let tally = split(summaries, filter: .all, ["ana": true, "bo": false, "cy": false])
        XCTAssertEqual(tally?.unknownUnread, 4)
        XCTAssertEqual(tally?.unknownConversations, 3)
        XCTAssertEqual(tally?.shown.map(\.id), ["ana"])
    }

    func testUnknownCountsOnlyConversationsThatPassTheFilter() {
        let summaries = [
            summary("memo", unread: 2, media: .audio),
            summary("clip", unread: 5, media: .video),
            summary("read", media: .audio),
            summary("known memo", unread: 7, media: .audio),
        ]
        let placed = ["memo": false, "clip": false, "read": false, "known memo": true]

        let voice = split(summaries, filter: .voice, placed)
        XCTAssertEqual(voice?.unknownUnread, 2)
        XCTAssertEqual(voice?.unknownConversations, 2)
        XCTAssertEqual(voice?.shown.map(\.id), ["known memo"])

        let unread = split(summaries, filter: .unread, placed)
        XCTAssertEqual(unread?.unknownUnread, 7)
        XCTAssertEqual(unread?.unknownConversations, 2)

        let none = split([summaries[3]], filter: .all, placed)
        XCTAssertEqual(none?.unknownUnread, 0)
        XCTAssertEqual(none?.unknownConversations, 0)
    }

    func testTheSplitIsLoadingUntilEveryAccountOfTheScopeIsJudged() {
        let summaries = [summary("ana", unread: 2), summary("bo", unread: 3)]
        let placed: [String: Bool] = ["ana": true]
        let loading = SenderSplit.of(summaries, in: .known, filter: .all, together: false, judged: false, keeping: nil) { placed[$0.id] }
        XCTAssertNil(loading)

        let split = SenderSplit.of(summaries, in: .known, filter: .all, together: false, judged: true, keeping: nil) { placed[$0.id] }
        XCTAssertEqual(split?.shown.map(\.id), ["ana"])
        XCTAssertEqual(split?.unknownUnread, 3)
        XCTAssertEqual(split?.unknownConversations, 1)
    }

    func testTogetherNeedsNoJudgmentToListEverything() {
        let summaries = [summary("ana", unread: 2), summary("bo")]
        let split = SenderSplit.of(summaries, in: .known, filter: .unread, together: true, judged: false, keeping: nil) { _ in nil }
        XCTAssertEqual(split?.shown.map(\.id), ["ana"])
    }

    func testTheSplitKeepsTheOpenConversationInEitherView() {
        let summaries = [summary("ana"), summary("bo")]
        let placed: [String: Bool] = ["ana": true, "bo": false]
        let split = SenderSplit.of(summaries, in: .known, filter: .unread, together: false, judged: true, keeping: summaries[1].key) { placed[$0.id] }
        XCTAssertEqual(split?.shown.map(\.id), ["bo"])
    }
}
