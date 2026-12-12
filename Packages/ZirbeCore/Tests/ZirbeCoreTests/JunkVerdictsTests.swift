// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import XCTest
import ZirbeTrust
@testable import ZirbeCore

final class JunkVerdictsTests: XCTestCase {
    private let work = Account(emailAddress: "me@example.com", imapHost: "imap.example.com", smtpHost: "smtp.example.com")
    private let trust = Trust(lists: TrustLists(), book: [], accounts: [TrustAccount(address: "me@example.com", name: "Me")])

    private func prize(_ id: String) -> TrustConversation {
        let message = TrustMessage(
            id: id, rowID: id, from: TrustPerson(address: "win@prize.example", name: nil), to: [TrustPerson(address: "me@example.com", name: nil)],
            subject: "Prize", date: 100, account: "me@example.com", inInbox: true, junkKey: "id:\(id)", junkTokens: ["prize", "claim"]
        )
        return TrustConversation(id: id, members: [], messages: [message])
    }

    private func readyFilter() -> JunkFilter {
        var filter = JunkFilter()
        for index in 0..<20 {
            filter.train(key: "j\(index)", tokens: ["prize", "claim", "j\(index)"], class: .junk)
            filter.train(key: "g\(index)", tokens: ["agenda", "g\(index)"], class: .good)
        }
        return filter
    }

    func testTheReadAsksForTheTokensOfTheListedThreadsOnly() async throws {
        let source = FakeTrustFacts()
        await source.set([prize("a"), prize("b")], accountID: work.id)

        let junk = try await JunkVerdicts.likelyJunk(
            in: [work], source: source, trust: trust, filter: readyFilter(), tokensFor: [work.id: ["a"]], limit: .seconds(5)
        )

        XCTAssertEqual(junk, [ThreadKey(accountID: work.id, threadID: "a"), ThreadKey(accountID: work.id, threadID: "b")])
        let requests = await source.tokenRequests
        XCTAssertEqual(requests, [["a"]])
    }

    func testAnAccountWithNothingListedAsksForNoTokens() async throws {
        let home = Account(emailAddress: "me@home.example", imapHost: "imap.home.example", smtpHost: "smtp.home.example")
        let source = FakeTrustFacts()

        _ = try await JunkVerdicts.likelyJunk(
            in: [work, home], source: source, trust: trust, filter: readyFilter(), tokensFor: [work.id: ["a"]], limit: .seconds(5)
        )

        let requests = await source.tokenRequests
        XCTAssertEqual(requests, [["a"], []])
    }

    func testASlowReadGivesUpAtTheLimitSoTheCallerCanNotifyUnmarked() async throws {
        let source = FakeTrustFacts()
        await source.set([prize("a")], accountID: work.id)
        await source.hold(work.id)

        do {
            _ = try await JunkVerdicts.likelyJunk(
                in: [work], source: source, trust: trust, filter: readyFilter(), tokensFor: [:], limit: .milliseconds(50)
            )
            XCTFail("expected the read to time out")
        } catch {
            XCTAssertTrue(error is ReadTimedOut)
        }
        await source.release(work.id)
    }
}
