// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import XCTest
@testable import ZirbeCore

final class SenderViewTests: XCTestCase {
    private typealias Judged = (known: Bool, warned: Bool)

    private func summary(_ id: String, unread: Int = 0, media: MessageMedia = []) -> ThreadSummary {
        ThreadSummary(
            id: id, accountID: "me@example.com", subject: id, participants: [], lastActivity: nil,
            isUnread: unread > 0, unreadCount: unread, messageCount: max(unread, 1), media: media
        )
    }

    private let known: Judged = (known: true, warned: false)
    private let stranger: Judged = (known: false, warned: false)
    private let warned: Judged = (known: false, warned: true)

    func testKnownShowsKnownConversationsAndUnknownTheRest() {
        XCTAssertTrue(SenderView.known.shows(known, together: false, searching: false))
        XCTAssertFalse(SenderView.unknown.shows(known, together: false, searching: false))
        XCTAssertTrue(SenderView.unknown.shows(stranger, together: false, searching: false))
        XCTAssertFalse(SenderView.known.shows(stranger, together: false, searching: false))
        XCTAssertTrue(SenderView.unknown.shows(warned, together: false, searching: false))
        XCTAssertFalse(SenderView.known.shows(warned, together: false, searching: false))
    }

    func testAConversationNotJudgedYetIsInUnknownAlone() {
        XCTAssertEqual(SenderView.of(nil), .unknown)
        XCTAssertTrue(SenderView.unknown.shows(nil, together: false, searching: false))
        XCTAssertFalse(SenderView.known.shows(nil, together: false, searching: false))
    }

    func testAllSendersTogetherOrASearchShowsEverythingInBothViews() {
        for view in [SenderView.known, .unknown] {
            for judged in [known, stranger, warned, nil] as [Judged?] {
                XCTAssertTrue(view.shows(judged, together: true, searching: false))
                XCTAssertTrue(view.shows(judged, together: false, searching: true))
            }
        }
    }

    func testUnknownCountsTheUnreadMessagesOfUnknownConversations() {
        let summaries = [summary("ana", unread: 2), summary("bo", unread: 3), summary("cy"), summary("dee", unread: 1)]
        let judgments: [String: Judged] = ["ana": known, "bo": stranger, "cy": stranger]
        let tally = SenderView.unknownTally(in: summaries, filter: .all) { judgments[$0.id] }
        XCTAssertEqual(tally.unread, 4)
        XCTAssertEqual(tally.conversations, 3)
    }

    func testUnknownCountsOnlyConversationsThatPassTheFilter() {
        let summaries = [
            summary("memo", unread: 2, media: .audio),
            summary("clip", unread: 5, media: .video),
            summary("read", media: .audio),
            summary("known memo", unread: 7, media: .audio),
        ]
        let judgments: [String: Judged] = ["memo": stranger, "clip": warned, "read": stranger, "known memo": known]
        let judged = { (summary: ThreadSummary) in judgments[summary.id] }

        let voice = SenderView.unknownTally(in: summaries, filter: .voice, judged: judged)
        XCTAssertEqual(voice.unread, 2)
        XCTAssertEqual(voice.conversations, 2)

        let unread = SenderView.unknownTally(in: summaries, filter: .unread, judged: judged)
        XCTAssertEqual(unread.unread, 7)
        XCTAssertEqual(unread.conversations, 2)

        let none = SenderView.unknownTally(in: [summaries[3]], filter: .all, judged: judged)
        XCTAssertEqual(none.unread, 0)
        XCTAssertEqual(none.conversations, 0)
    }
}
