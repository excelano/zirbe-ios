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

    private func refusal(_ answer: any Error, login: MailLogin = .password("secret")) async -> (error: MailEngineError?, connected: Bool) {
        let fake = FakeIMAP()
        await fake.fail("login", with: answer)
        do {
            try await MailEngine(server: fake).connect(username: "me@example.org", login: login)
            return (nil, await fake.isConnected)
        } catch {
            return (error as? MailEngineError, await fake.isConnected)
        }
    }

    func testALoginRefusedByABusyServerIsNotAWrongPassword() async {
        for answer in [
            "no([LIMIT] Maximum number of connections from user+IP exceeded (mail_max_userip_connections=20))",
            "no([ALERT] Too many simultaneous connections. (Failure))",
            "no([unavailable] Temporary authentication failure.)",
            "no([INUSE] Mailbox in use)",
            "no([SERVERBUG] Internal error)",
        ] {
            let refused = await refusal(IMAPError.loginFailed(answer))
            XCTAssertEqual(refused.error, .serverBusy, answer)
            XCTAssertFalse(refused.connected, "a connection left open counts against the server's limit")
        }
    }

    func testATokenRefusedByABusyServerIsNotAWrongPassword() async {
        let refused = await refusal(IMAPError.authFailed("no([UNAVAILABLE] Try later)"), login: .accessToken { "token" })
        XCTAssertEqual(refused.error, .serverBusy)
    }

    func testAnyOtherRefusedLoginIsAWrongPassword() async {
        for answer in [
            "no([AUTHENTICATIONFAILED] Authentication failed.)",
            "no([ALERT] Invalid credentials (Failure))",
            "no(LOGIN failed.)",
        ] {
            let refused = await refusal(IMAPError.loginFailed(answer))
            XCTAssertEqual(refused.error, .authenticationRejected, answer)
        }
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

    private func leaf(_ section: String, _ type: String, filename: String? = nil, disposition: String? = nil, size: Int? = nil) -> MessagePart {
        MessagePart(
            sectionString: section, contentType: type, disposition: disposition, filename: filename,
            contentId: nil, size: size, enclosingMultiparts: [EnclosingMultipart(path: [], subtype: "alternative")]
        )
    }

    func testFilterPartsReadThePlainPartAndSkipAnAttachedTextFile() async throws {
        let fake = FakeIMAP()
        await fake.deliver("Offer", parts: [
            (leaf("1", "text/plain", filename: "notes.txt"), Data("A file.".utf8)),
            (leaf("2", "text/plain; charset=utf-8"), Data("Cheap watches.".utf8)),
            (leaf("3", "text/html; charset=utf-8"), Data("<p>Cheap watches.</p>".utf8)),
        ])
        let engine = try await engine(fake)

        let parts = try await engine.fetchFilterParts(in: "INBOX", uids: [1])

        XCTAssertEqual(parts[1], FilterPart(text: "Cheap watches.", html: false))
    }

    func testFilterPartsFallBackToTheHTMLPartAndSayItIsHTML() async throws {
        let fake = FakeIMAP()
        await fake.deliver("Offer", parts: [(leaf("1", "text/html; charset=utf-8"), Data("<p>Cheap watches.</p>".utf8))])
        let engine = try await engine(fake)

        let parts = try await engine.fetchFilterParts(in: "INBOX", uids: [1])

        XCTAssertEqual(parts[1], FilterPart(text: "<p>Cheap watches.</p>", html: true))
    }

    func testFilterPartsHoldTheWholeHTMLOnlyWhereAskedAndLeaveTheTextAsItWas() async throws {
        let fake = FakeIMAP()
        for subject in ["First", "Second"] {
            await fake.deliver(subject, parts: [
                (leaf("1", "text/plain; charset=utf-8"), Data("Hello.".utf8)),
                (leaf("2", "text/html; charset=utf-8"), Data("<p>Hello.</p>".utf8)),
                (leaf("3", "text/html", filename: "page.html"), Data("<p>Attached.</p>".utf8)),
            ])
        }
        let engine = try await engine(fake)

        let parts = try await engine.fetchFilterParts(in: "INBOX", uids: [1, 2], wholeHTMLFor: [2])

        XCTAssertEqual(parts[1], FilterPart(text: "Hello.", html: false))
        XCTAssertEqual(parts[2], FilterPart(text: "Hello.", html: false, wholeHTML: "<p>Hello.</p>"))
    }

    func testTheWholeHTMLLeavesOutTheHTMLOfAnAttachedMessage() async throws {
        let fake = FakeIMAP()
        await fake.deliver("Forward", parts: [
            (leaf("1", "text/plain; charset=utf-8"), Data("See below.".utf8)),
            (leaf("2", "message/rfc822"), nil),
            (leaf("2.1", "text/html; charset=utf-8"), Data("<p>Inside.</p>".utf8)),
        ])
        let engine = try await engine(fake)

        let parts = try await engine.fetchFilterParts(in: "INBOX", uids: [1], wholeHTMLFor: [1])

        XCTAssertEqual(parts[1], FilterPart(text: "See below.", html: false))
    }

    func testAHTMLOnlyFilterPartIsNotFetchedTwice() async throws {
        let fake = FakeIMAP()
        await fake.deliver("Offer", parts: [(leaf("1", "text/html; charset=utf-8"), Data("<p>Hi.</p>".utf8))])
        let engine = try await engine(fake)

        let parts = try await engine.fetchFilterParts(in: "INBOX", uids: [1], wholeHTMLFor: [1])

        XCTAssertEqual(parts[1], FilterPart(text: "<p>Hi.</p>", html: true, wholeHTML: "<p>Hi.</p>"))
    }

    func testTheBodyOfAMessageHoldsItsWholeHTML() async throws {
        let fake = FakeIMAP()
        await fake.deliver("Offer", parts: [
            (leaf("1", "text/plain; charset=utf-8"), Data("Hello.".utf8)),
            (leaf("2", "text/html; charset=utf-8"), Data("<p>Hello.</p>".utf8)),
        ])
        await fake.deliver("Words", parts: [(leaf("1", "text/plain; charset=utf-8"), Data("Hello.".utf8))])
        let engine = try await engine(fake)

        let bodies = try await engine.fetchTextBodies(in: "INBOX", messages: [("offer", 1), ("words", 2)])

        XCTAssertEqual(bodies["offer"]?.html, "<p>Hello.</p>")
        XCTAssertNil(bodies["words"]?.html)
    }

    func testWebViewHoldsTheTextAfterAPictureInAFormattedAppleMailMessage() async throws {
        let mixed = [EnclosingMultipart(path: [], subtype: "alternative"), EnclosingMultipart(path: [2], subtype: "mixed")]
        func piece(_ section: String, _ type: String, filename: String? = nil, contentID: String? = nil) -> MessagePart {
            MessagePart(sectionString: section, contentType: type, disposition: filename.map { _ in "inline" }, filename: filename, contentId: contentID, enclosingMultiparts: mixed)
        }
        let fake = FakeIMAP()
        await fake.deliver("Garden", parts: [
            (leaf("1", "text/plain; charset=utf-8"), Data("The roses came up. The tulips did not.".utf8)),
            (piece("2.1", "text/html; charset=utf-8"), Data("<p>The roses came up.</p>".utf8)),
            (piece("2.2", "image/jpeg", filename: "roses.jpg", contentID: "<roses@example.org>"), Data([0xFF, 0xD8])),
            (piece("2.3", "text/html; charset=utf-8"), Data("<p>The tulips did not.</p><img src=\"cid:roses@example.org\">".utf8)),
            (piece("2.4", "text/html", filename: "page.html"), Data("<p>A file.</p>".utf8)),
        ])
        let engine = try await engine(fake)

        let body = try await engine.fetchHTMLBody(in: "INBOX", uid: 1)

        XCTAssertEqual(body?.html, "<p>The roses came up.</p>\n<p>The tulips did not.</p><img src=\"cid:roses@example.org\">")
        XCTAssertEqual(body?.images.map(\.contentID), ["<roses@example.org>"])
    }

    func testWebViewIsNotShownWithAPieceMissing() async throws {
        let fake = FakeIMAP()
        await fake.deliver("Garden", parts: [
            (leaf("1", "text/html"), Data("<p>The roses came up.</p>".utf8)),
            (leaf("2", "text/html"), nil),
        ])
        let engine = try await engine(fake)

        let body = try await engine.fetchHTMLBody(in: "INBOX", uid: 1)

        XCTAssertNil(body)
    }

    func testWebViewLeavesOutAnEmptyPiece() async throws {
        let fake = FakeIMAP()
        await fake.deliver("Garden", parts: [
            (leaf("1", "text/html", size: 28), Data("<p>The roses came up.</p>".utf8)),
            (leaf("2", "text/html", size: 0), nil),
        ])
        let engine = try await engine(fake)

        let body = try await engine.fetchHTMLBody(in: "INBOX", uid: 1)

        XCTAssertEqual(body?.html, "<p>The roses came up.</p>")
    }

    func testWebViewStillOpensAMessageWhoseOnlyHTMLIsNamed() async throws {
        let fake = FakeIMAP()
        await fake.deliver("Page", parts: [
            (leaf("1", "text/html", filename: "page.html", disposition: "inline"), Data("<p>Hi.</p>".utf8)),
        ])
        let engine = try await engine(fake)

        let body = try await engine.fetchHTMLBody(in: "INBOX", uid: 1)

        XCTAssertEqual(body?.html, "<p>Hi.</p>")
    }

    func testFilterPartsAreCutToTheCapOnACharacterBoundary() async throws {
        let fake = FakeIMAP()
        let text = String(repeating: "a", count: MailEngine.filterTextCap - 1) + "\u{e9}tail"
        await fake.deliver("Long", parts: [(leaf("1", "text/plain; charset=utf-8"), Data(text.utf8))])
        let engine = try await engine(fake)

        let parts = try await engine.fetchFilterParts(in: "INBOX", uids: [1])

        XCTAssertEqual(parts[1]?.text, String(repeating: "a", count: MailEngine.filterTextCap - 1))
    }

    func testFilterPartsLeaveOutAPartTooLargeToDownloadAndAMessageTheServerLost() async throws {
        let fake = FakeIMAP()
        await fake.deliver("Huge", parts: [(leaf("1", "text/plain", size: MailEngine.filterPartUpTo + 1), Data("big".utf8))])
        let engine = try await engine(fake)

        let parts = try await engine.fetchFilterParts(in: "INBOX", uids: [1, 9])

        XCTAssertTrue(parts.isEmpty)
    }

    func testFilterPartsForManyMessagesCostOneStructureRequest() async throws {
        let fake = FakeIMAP()
        for index in 1...30 {
            await fake.deliver("Mail \(index)", parts: [(leaf("1", "text/plain; charset=utf-8"), Data("Hello \(index).".utf8))])
        }
        let engine = try await engine(fake)
        _ = await fake.takeLog()

        let parts = try await engine.fetchFilterParts(in: "INBOX", uids: Array(1...30))

        XCTAssertEqual(parts.count, 30)
        XCTAssertEqual(parts[7]?.text, "Hello 7.")
        let log = await fake.takeLog()
        XCTAssertEqual(log.filter { $0.hasPrefix("fetch") }.count, 1)
        XCTAssertEqual(log.filter { $0.hasPrefix("structure") }.count, 0)
    }
}
