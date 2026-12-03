// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import XCTest
import SwiftMail
@testable import ZirbeMail

final class MailEngineTests: XCTestCase {
    private func engine(_ fake: FakeIMAP) async throws -> MailEngine {
        let engine = MailEngine(server: fake)
        try await engine.connect(username: "me@example.org", login: .password("secret"))
        return engine
    }

    private func outgoing(_ subject: String) -> OutgoingMessage {
        OutgoingMessage(
            from: OutgoingAddress(address: "me@example.org", name: "Me"),
            to: [OutgoingAddress(address: "ana@example.org", name: "Ana")],
            subject: subject,
            textBody: "hi",
            messageID: "<\(subject)@example.org>"
        )
    }

    func testAMoveWithoutMOVECopiesOnceWhenTheDeleteDropsTheConnection() async throws {
        let fake = FakeIMAP()
        await fake.add("Trash", as: .trash)
        await fake.deliver("Lunch")
        await fake.setOffersMove(false)
        await fake.fail("store", dropping: true, times: 1)
        let engine = try await engine(fake)

        try await engine.trash(in: "INBOX", uids: [1])

        let inbox = await fake.subjects(in: "INBOX")
        let trash = await fake.subjects(in: "Trash")
        XCTAssertEqual(inbox, [])
        XCTAssertEqual(trash, ["Lunch"])
        let copies = await fake.takeLog().filter { $0.hasPrefix("copy") }
        XCTAssertEqual(copies, ["copy 1 Trash"])
    }

    func testSavingToSentFindsTheSentFolderAgainAfterItIsRenamed() async throws {
        let fake = FakeIMAP()
        await fake.add("Sent", as: .sent)
        let engine = try await engine(fake)
        try await engine.saveToSent(outgoing("First"))
        await fake.rename("Sent", to: "Sent Items")

        do {
            try await engine.saveToSent(outgoing("Second"))
            XCTFail("the folder it knew is gone")
        } catch {}
        try await engine.saveToSent(outgoing("Second"))

        let sent = await fake.subjects(in: "Sent Items")
        XCTAssertEqual(sent, ["First", "Second"])
    }

    func testAJunkMoveWithoutMOVEIsCopiedOnceWhenItIsTriedAgain() async throws {
        let fake = FakeIMAP()
        await fake.add("Junk", as: .junk)
        await fake.deliver("Offer")
        await fake.setOffersMove(false)
        await fake.fail("store")
        let engine = try await engine(fake)

        for _ in 0..<3 {
            do {
                try await engine.markJunk(in: "INBOX", uids: [1])
                XCTFail("the delete fails")
            } catch {}
        }
        await fake.succeed("store")
        try await engine.markJunk(in: "INBOX", uids: [1])

        let inbox = await fake.subjects(in: "INBOX")
        let junk = await fake.subjects(in: "Junk")
        XCTAssertEqual(inbox, [])
        XCTAssertEqual(junk, ["Offer"])
    }

    func testReadingBodiesSkipsAMessageTheServerNoLongerHolds() async throws {
        let fake = FakeIMAP()
        await fake.deliver("Lunch")
        let engine = try await engine(fake)

        let bodies = try await engine.fetchTextBodies(in: "INBOX", messages: [("gone", 7), ("lunch", 1)])

        XCTAssertEqual(bodies.count, 0)
    }

    func testReadingBodiesStillFailsWhenTheServerCannotAnswerForAMessageItHolds() async throws {
        let fake = FakeIMAP()
        await fake.deliver("Lunch")
        await fake.fail("structure", with: IMAPError.fetchFailed("busy"))
        let engine = try await engine(fake)

        do {
            _ = try await engine.fetchTextBodies(in: "INBOX", messages: [("lunch", 1)])
            XCTFail("a busy server is tried again later")
        } catch {}
    }
}
