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

    func testTheTextWrittenAfterAnInlinePictureIsRead() async throws {
        let mixed = [EnclosingMultipart(path: [], subtype: "mixed")]
        func leaf(_ section: String, _ type: String, filename: String? = nil, disposition: String? = nil) -> MessagePart {
            MessagePart(sectionString: section, contentType: type, disposition: disposition, filename: filename, contentId: nil, enclosingMultiparts: mixed)
        }
        let fake = FakeIMAP()
        await fake.deliver("Garden", parts: [
            (leaf("1", "text/plain; charset=utf-8"), Data("The roses came up.\r\n".utf8)),
            (leaf("2", "image/jpeg", filename: "roses.jpg", disposition: "inline"), Data([0xFF, 0xD8])),
            (leaf("3", "text/plain; charset=utf-8"), Data("The tulips did not.\r\n".utf8)),
            (leaf("4", "text/plain", filename: "notes.txt", disposition: "inline"), Data("A file.".utf8)),
        ])
        let engine = try await engine(fake)

        let bodies = try await engine.fetchTextBodies(in: "INBOX", messages: [("garden", 1)])

        XCTAssertEqual(bodies["garden"]?.text, "The roses came up.\n\nThe tulips did not.")
        XCTAssertEqual(bodies["garden"]?.attachments.map(\.filename), ["roses.jpg", "notes.txt"])
    }

    func testAMessageWhoseLaterTextDidNotArriveIsReadAgainLater() async throws {
        let mixed = [EnclosingMultipart(path: [], subtype: "mixed")]
        let fake = FakeIMAP()
        await fake.deliver("Garden", parts: [
            (MessagePart(sectionString: "1", contentType: "text/plain", disposition: nil, filename: nil, contentId: nil, enclosingMultiparts: mixed), Data("The roses came up.".utf8)),
            (MessagePart(sectionString: "2", contentType: "text/plain", disposition: nil, filename: nil, contentId: nil, enclosingMultiparts: mixed), nil),
        ])
        let engine = try await engine(fake)

        let bodies = try await engine.fetchTextBodies(in: "INBOX", messages: [("garden", 1)])

        XCTAssertNil(bodies["garden"])
    }

    func testOnlyTheTopOfAMixedMessageAddsTextAfterItsFirstPart() async throws {
        let alternative = [EnclosingMultipart(path: [], subtype: "alternative")]
        let fake = FakeIMAP()
        await fake.deliver("Hello", parts: [
            (MessagePart(sectionString: "1", contentType: "text/plain", disposition: nil, filename: nil, contentId: nil, enclosingMultiparts: alternative), Data("Hello.".utf8)),
            (MessagePart(sectionString: "2", contentType: "text/plain", disposition: nil, filename: nil, contentId: nil, enclosingMultiparts: alternative), Data("Hello again.".utf8)),
        ])
        let engine = try await engine(fake)

        let bodies = try await engine.fetchTextBodies(in: "INBOX", messages: [("hello", 1)])

        XCTAssertEqual(bodies["hello"]?.text, "Hello.")
    }

    func testATrailingTextPartTooLargeToReadIsLeftOut() {
        let mixed = [EnclosingMultipart(path: [], subtype: "mixed")]
        let parts = [
            MessagePart(section: Section([1]), contentType: "text/plain", size: 10, enclosingMultiparts: mixed),
            MessagePart(section: Section([2]), contentType: "text/plain", size: 10, enclosingMultiparts: mixed),
            MessagePart(section: Section([3]), contentType: "text/plain", size: MailEngine.trailingTextUpTo + 1, enclosingMultiparts: mixed),
        ]
        XCTAssertEqual(MailEngine.trailingTextLeaves(in: parts).map(\.section), [Section([2])])
    }
}
