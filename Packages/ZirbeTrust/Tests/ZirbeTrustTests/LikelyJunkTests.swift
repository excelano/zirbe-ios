// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import XCTest
@testable import ZirbeTrust

private let accounts = [TrustAccount(address: "me@example.com", name: "Sam Rivera")]
private let junkWords = ["jackpot", "claim", "prize"]

private func person(_ name: String?, _ address: String) -> TrustPerson {
    TrustPerson(address: address, name: name)
}

private func readyFilter(trainedGood: [String] = []) -> JunkFilter {
    var filter = JunkFilter()
    for index in 0..<20 {
        filter.train(key: "junk-\(index)", tokens: junkWords + ["junk\(index)"], class: .junk)
        filter.train(key: "good-\(index)", tokens: ["minutes", "agenda", "good\(index)"], class: .good)
    }
    for key in trainedGood {
        filter.train(key: key, tokens: junkWords, class: .good)
    }
    return filter
}

private func arrival(
    _ address: String, key: String = "k", name: String? = nil, date: Double = 10, tokens: [String] = junkWords, inbox: Bool = true
) -> TrustMessage {
    TrustMessage(
        from: person(name, address), to: [person(nil, "me@example.com")], subject: "Hello", date: date,
        inInbox: inbox, junkKey: key, junkTokens: tokens
    )
}

private func sent(to address: String, date: Double = 1) -> TrustMessage {
    TrustMessage(from: person(nil, "me@example.com"), to: [person(nil, address)], subject: "Hi", date: date, inSent: true)
}

private func likelyJunk(
    _ conversations: [TrustConversation], lists: TrustLists = TrustLists(), filter: JunkFilter = readyFilter()
) -> [Bool] {
    Trust(lists: lists, book: [], accounts: accounts).judge(conversations, filter: filter).conversations.map(\.likelyJunk)
}

private func thread(_ id: String, _ messages: [TrustMessage]) -> TrustConversation {
    TrustConversation(id: id, members: [], messages: messages)
}

final class LikelyJunkTests: XCTestCase {
    func testAStrangersJunkScoringConversationIsLikelyJunk() {
        XCTAssertEqual(likelyJunk([thread("a", [arrival("winner@prize.example")])]), [true])
    }

    func testAConversationWithoutAReadyFilterIsNotLikelyJunk() {
        XCTAssertEqual(likelyJunk([thread("a", [arrival("winner@prize.example")])], filter: JunkFilter()), [false])
    }

    func testAKnownConversationIsNeverLikelyJunk() {
        let lists = TrustLists(knownSenders: [KnownSender(entry: "winner@prize.example", name: nil)])
        XCTAssertEqual(likelyJunk([thread("a", [arrival("winner@prize.example")])], lists: lists), [false])
    }

    func testAConversationTheUserWroteInIsNeverLikelyJunk() {
        let answered = thread("a", [sent(to: "winner@prize.example"), arrival("winner@prize.example")])
        XCTAssertEqual(likelyJunk([answered]), [false])
    }

    func testASenderTheUserWroteToIsNotMarkedUnlessTheMessageIsWarned() {
        let earlier = thread("b", [sent(to: "winner@prize.example")])
        XCTAssertEqual(likelyJunk([thread("a", [arrival("winner@prize.example")]), earlier]), [false, false])
        let warned = arrival("winner@prize.example", name: "PayPal")
        XCTAssertEqual(likelyJunk([thread("a", [warned]), earlier]), [true, false])
    }

    func testASenderWrittenToOnlyBeforeTheNewestSentWindowIsStillNotMarked() {
        let earlier = thread("early", [sent(to: "winner@prize.example", date: 1)])
        let later = thread("later", (0..<Trust.sentWindow).map { sent(to: "other\($0)@x.example", date: Double(10 + $0)) })
        XCTAssertEqual(likelyJunk([thread("a", [arrival("winner@prize.example", date: 1000)]), earlier, later]), [false, false, false])
    }

    func testAForgedKnownAddressWithAWarningCanBeMarked() {
        let lists = TrustLists(knownSenders: [KnownSender(entry: "help@evil.example", name: nil)])
        let friend = arrival("help@evil.example", key: "friend", date: 5, tokens: ["minutes"])
        let forged = arrival("winner@prize.example", name: "PayPal", date: 6)
        XCTAssertEqual(likelyJunk([thread("a", [friend, forged])], lists: lists), [true])
    }

    func testOnlyTheNewestInboxMessageIsJudged() {
        let older = arrival("winner@prize.example", key: "old", date: 5)
        let newest = arrival("winner@prize.example", key: "new", date: 6, tokens: ["minutes", "agenda"])
        let outsideInbox = arrival("winner@prize.example", key: "later", date: 7, inbox: false)
        XCTAssertEqual(likelyJunk([thread("a", [older, newest])]), [false])
        XCTAssertEqual(likelyJunk([thread("a", [older, newest, outsideInbox])]), [false])
        XCTAssertEqual(likelyJunk([thread("a", [newest, older])]), [true])
    }

    func testAMessageTrainedGoodIsNeverJudgedJunk() {
        XCTAssertEqual(likelyJunk([thread("a", [arrival("winner@prize.example", key: "kept")])], filter: readyFilter(trainedGood: ["kept"])), [false])
    }

    func testJunkForgedFromTheUsersOwnAddressIntoTheInboxIsJudged() {
        XCTAssertEqual(likelyJunk([thread("a", [arrival("me@example.com")])]), [true])
        let older = arrival("winner@prize.example", key: "old", date: 5)
        let own = arrival("me@example.com", key: "own", date: 6, tokens: ["minutes", "agenda"])
        XCTAssertEqual(likelyJunk([thread("a", [older, own])]), [false])
    }
}
