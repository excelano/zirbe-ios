// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import XCTest
import ZirbeTrust
@testable import ZirbeCore

final class AttachmentCacheNameTests: XCTestCase {
    override func tearDown() {
        AttachmentCache.removeAll()
        super.tearDown()
    }

    func testTheFileWrittenIsNamedAsJudged() throws {
        let names = ["invoice\u{202E}fdp.exe", "report.pdf.exe.", "CON.txt", "run.bat\t", "a/b:c.zip"]
        for name in names {
            let url = try XCTUnwrap(AttachmentCache.save(Data("x".utf8), messageID: "mid:one", filename: name, mimeType: "application/octet-stream"))
            XCTAssertEqual(url.lastPathComponent, Attachments.diskName(name), name)
            XCTAssertEqual(AttachmentCache.writtenName(filename: name, mimeType: "application/octet-stream"), Attachments.diskName(name))
        }
    }

    func testANameWithoutAnExtensionTakesItsTypesBeforeItIsJudged() {
        XCTAssertEqual(AttachmentCache.judgedName(filename: "PDF", mimeType: "application/pdf"), "PDF.pdf")
        XCTAssertEqual(AttachmentCache.writtenName(filename: "PDF", mimeType: "application/pdf"), "PDF.pdf")
        XCTAssertEqual(AttachmentCache.judgedName(filename: "notes.txt", mimeType: "application/pdf"), "notes.txt")
        XCTAssertEqual(AttachmentCache.writtenName(filename: "", mimeType: "application/x-unknown-zirbe"), "attachment")
    }

    func testTheCacheReadsBackWhatItSaved() {
        let bytes = Data([1, 2, 3])
        AttachmentCache.save(bytes, messageID: "mid:two", filename: "photo.jpg", mimeType: "image/jpeg")
        XCTAssertEqual(AttachmentCache.data(messageID: "mid:two", filename: "photo.jpg", mimeType: "image/jpeg"), bytes)
        XCTAssertNil(AttachmentCache.data(messageID: "mid:three", filename: "photo.jpg", mimeType: "image/jpeg"))
    }

    func testTwoMessagesWithOneFileNameDoNotShareAFile() throws {
        let first = try XCTUnwrap(AttachmentCache.save(Data("a".utf8), messageID: "mid:a", filename: "same.pdf", mimeType: "application/pdf"))
        let second = try XCTUnwrap(AttachmentCache.save(Data("b".utf8), messageID: "mid:b", filename: "same.pdf", mimeType: "application/pdf"))
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(try Data(contentsOf: first), Data("a".utf8))
    }
}

@MainActor
final class AttachmentVerdictsTests: XCTestCase {
    private let windowsProgram = Data([0x4D, 0x5A, 0x90, 0x00, 0x03, 0x00])

    private func message(uid: UInt32? = 7, id: String? = "<a@example.com>", mailbox: String? = "INBOX", name: String = "invoice.pdf") -> Message {
        Message(
            messageID: id,
            uid: uid,
            subject: "Invoice",
            date: Date(timeIntervalSince1970: 1_000),
            attachments: [MessageAttachment(filename: name, mimeType: "application/pdf", partID: "2")],
            mailboxName: mailbox
        )
    }

    func testBeforeADownloadTheVerdictIsTheNames() {
        let verdicts = AttachmentVerdicts()
        XCTAssertEqual(verdicts.verdict(account: "me", message: message(), index: 0).group, .ordinary)
        XCTAssertEqual(verdicts.verdict(account: "me", message: message(name: "setup.exe"), index: 0).group, .program)
    }

    func testBytesRaiseTheVerdictForTheRestOfTheSession() async {
        let verdicts = AttachmentVerdicts()
        let found = await verdicts.judged(windowsProgram, account: "me", message: message(), index: 0)
        XCTAssertEqual(found.group, .program)
        XCTAssertEqual(found.text, AttachmentReason.windowsProgram.text)
        XCTAssertEqual(verdicts.verdict(account: "me", message: message(), index: 0).group, .program)
    }

    func testARaisedVerdictIsNeverLowered() async {
        let verdicts = AttachmentVerdicts()
        _ = await verdicts.judged(windowsProgram, account: "me", message: message(), index: 0)
        let later = await verdicts.judged(Data("%PDF-1.7".utf8), account: "me", message: message(), index: 0)
        XCTAssertEqual(later.group, .program)
        XCTAssertEqual(verdicts.verdict(account: "me", message: message(), index: 0).group, .program)
    }

    func testARaiseBelongsToOneAccountOneMessageAndOneAttachment() async {
        let verdicts = AttachmentVerdicts()
        _ = await verdicts.judged(windowsProgram, account: "me", message: message(), index: 0)
        XCTAssertEqual(verdicts.verdict(account: "other", message: message(), index: 0).group, .ordinary)
        XCTAssertEqual(verdicts.verdict(account: "me", message: message(uid: 8), index: 0).group, .ordinary)
        XCTAssertEqual(verdicts.verdict(account: "me", message: message(mailbox: "Archive"), index: 0).group, .ordinary)
        var two = message()
        two.attachments.append(MessageAttachment(filename: "b.pdf", mimeType: "application/pdf", partID: "3"))
        XCTAssertEqual(verdicts.verdict(account: "me", message: two, index: 1).group, .ordinary)
    }

    func testAMessageWithoutAUIDIsHeldByItsMessageID() async {
        let verdicts = AttachmentVerdicts()
        _ = await verdicts.judged(windowsProgram, account: "me", message: message(uid: nil), index: 0)
        XCTAssertEqual(verdicts.verdict(account: "me", message: message(uid: nil, mailbox: "Sent"), index: 0).group, .program)
        XCTAssertEqual(verdicts.verdict(account: "me", message: message(uid: nil, id: "<b@example.com>"), index: 0).group, .ordinary)
    }

    func testOrdinaryBytesLeaveTheVerdictAsTheNameGaveIt() async {
        let verdicts = AttachmentVerdicts()
        let found = await verdicts.judged(Data("%PDF-1.7".utf8), account: "me", message: message(), index: 0)
        XCTAssertEqual(found.group, .ordinary)
        XCTAssertEqual(verdicts.verdict(account: "me", message: message(), index: 0).group, .ordinary)
    }
}

final class AttachmentPageTests: XCTestCase {
    func testAPageIsReadInTheCharsetItDeclares() {
        let bytes: [UInt8] = Array("<html><head><meta charset=\"iso-8859-1\"></head><body>Gr".utf8) + [0xFC] + Array("n</body></html>".utf8)
        XCTAssertTrue(AttachmentPage.html(name: "page.html", data: Data(bytes)).contains("Grün"))
    }

    func testAPageWithoutACharsetIsReadAsUTF8() {
        XCTAssertEqual(AttachmentPage.html(name: "page.htm", data: Data("<p>Grüße</p>".utf8)), "<p>Grüße</p>")
    }

    func testAnSVGIsShownAsAPicture() {
        let svg = Data("<svg xmlns=\"http://www.w3.org/2000/svg\"/>".utf8)
        XCTAssertEqual(AttachmentPage.html(name: "logo.svg", data: svg), "<img src=\"data:image/svg+xml;base64,\(svg.base64EncodedString())\">")
    }

    func testOnlyTheDesktopOpensASavedWebArchive() {
        XCTAssertTrue(AttachmentPage.opensOnDesktopOnly("page.mht"))
        XCTAssertTrue(AttachmentPage.opensOnDesktopOnly("Page.MHTML"))
        XCTAssertFalse(AttachmentPage.opensOnDesktopOnly("page.html"))
    }
}
