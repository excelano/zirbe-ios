// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import XCTest
import ZirbeTrust
@testable import ZirbeCore

final class TrustFactsTokensTests: XCTestCase {
    private let account = Account(emailAddress: "me@x.com", imapHost: "imap.x.com", smtpHost: "smtp.x.com")

    private func seed(threads: Int, tokens: Int) async throws -> MailStore {
        let store = try MailStore()
        try await store.upsert(account)
        try await store.upsert(Mailbox(accountID: account.id, name: "INBOX", role: .inbox))
        let words = (0..<tokens).map { "token\($0)" }
        var uid: UInt32 = 0
        var batch: [Message] = []
        for thread in 0..<threads {
            for index in 0..<3 {
                uid += 1
                batch.append(Message(
                    messageID: "<t\(thread)m\(index)@x>", uid: uid,
                    inReplyTo: index > 0 ? "<t\(thread)m\(index - 1)@x>" : nil,
                    references: index > 0 ? ["<t\(thread)m0@x>"] : [],
                    subject: "Thread \(thread)", from: Participant(address: "p\(thread)@x.example"),
                    to: [Participant(address: account.emailAddress)],
                    date: Date(timeIntervalSince1970: TimeInterval(1_000 + thread * 10 + index)), junkTokens: words
                ))
            }
        }
        try await store.save(batch, accountID: account.id, mailboxName: "INBOX")
        try await store.rethread(accountID: account.id)
        return store
    }

    func testOnlyEachConversationsNewestInboxMessageFromOthersHoldsTokens() async throws {
        let store = try await seed(threads: 20, tokens: 5)

        let conversations = try await store.trustFacts(accountID: account.id)

        XCTAssertEqual(conversations.count, 20)
        for conversation in conversations {
            let held = conversation.messages.filter { !$0.junkTokens.isEmpty }
            XCTAssertEqual(held.count, 1, conversation.id)
            XCTAssertEqual(held.first?.rowID, conversation.messages.last?.rowID)
        }
    }

    func testTokensAreLoadedOnlyForTheThreadsAsked() async throws {
        let store = try await seed(threads: 5, tokens: 5)
        let all = try await store.trustFacts(accountID: account.id)
        let asked = try XCTUnwrap(all.first).id

        let conversations = try await store.trustFacts(accountID: account.id, tokensFor: [asked])

        for conversation in conversations {
            let held = conversation.messages.contains { !$0.junkTokens.isEmpty }
            XCTAssertEqual(held, conversation.id == asked, conversation.id)
        }
    }

    func testNoThreadsAskedLoadsNoTokens() async throws {
        let store = try await seed(threads: 5, tokens: 5)

        let conversations = try await store.trustFacts(accountID: account.id, tokensFor: [])

        XCTAssertEqual(conversations.count, 5)
        XCTAssertTrue(conversations.flatMap(\.messages).allSatisfy { $0.junkTokens.isEmpty })
    }
}
