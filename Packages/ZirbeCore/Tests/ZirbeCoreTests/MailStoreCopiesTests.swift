// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import XCTest
@testable import ZirbeCore

final class MailStoreCopiesTests: XCTestCase {
    private let account = Account(emailAddress: "me@example.com", imapHost: "imap.example.com", smtpHost: "smtp.example.com")
    private let hiking = MailingList(id: "hiking.example.org", name: "Hiking Club", post: "hiking@example.org")
    private var store: MailStore!

    override func setUp() async throws {
        store = try MailStore()
        try await store.upsert(account)
        try await store.upsert(Mailbox(accountID: account.id, name: "INBOX", role: .inbox))
        try await store.upsert(Mailbox(accountID: account.id, name: "Sent", role: .sent))
    }

    private func post(listed: Bool) -> Message {
        Message(
            messageID: "<post@example.com>",
            uid: listed ? 7 : 3,
            subject: listed ? "[Hiking] Saturday" : "Saturday",
            from: Participant(address: account.emailAddress, claimedName: "Me"),
            to: [Participant(address: "hiking@example.org")],
            date: Date(timeIntervalSince1970: 60),
            mailingList: listed ? hiking : nil
        )
    }

    private func assertTheUsersPostKeepsItsList() async throws {
        try await store.rethread(accountID: account.id)
        let summaries = try await store.threadSummaries(accountID: account.id)
        XCTAssertEqual(summaries.map(\.subject), ["Hiking Club"])
        let loaded = try await store.thread(id: try XCTUnwrap(summaries.first?.id), accountID: account.id)
        let thread = try XCTUnwrap(loaded)
        XCTAssertEqual(thread.messages.map(\.subject), ["Saturday"])
        XCTAssertEqual(thread.mailingList, hiking)
    }

    func testTheSentCopyTakingOverARowKeepsTheListOfTheInboxCopy() async throws {
        try await store.save([post(listed: true)], accountID: account.id, mailboxName: "INBOX")
        try await store.save([post(listed: false)], accountID: account.id, mailboxName: "Sent")
        try await assertTheUsersPostKeepsItsList()
    }

    func testAnInboxCopyArrivingAfterTheSentCopyBringsItsList() async throws {
        try await store.save([post(listed: false)], accountID: account.id, mailboxName: "Sent")
        try await store.save([post(listed: true)], accountID: account.id, mailboxName: "INBOX")
        try await assertTheUsersPostKeepsItsList()
    }
}
