// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import XCTest
@testable import ZirbeTrust

final class SenderNotesTests: XCTestCase {
    private func notes(replyTo: [String], first: Bool = false, own: Bool = false) -> [String] {
        SenderNotes(from: "ana@mail.example.com", replyTo: replyTo, own: own).notes(first: first)
    }

    func testRepliesToAnotherDomainAreNotedWithTheAddressShown() {
        XCTAssertEqual(notes(replyTo: ["desk@xn--bcher-kva.example"]), ["Replies go to desk@bücher.example"])
    }

    func testHiddenCharactersInAnAddressAreShown() {
        XCTAssertEqual(notes(replyTo: ["d\u{200B}esk@other.example"]), ["Replies go to d<U+200B>esk@other.example"])
    }

    func testRepliesWithinTheSendersDomainAreNotNoted() {
        XCTAssertEqual(notes(replyTo: ["desk@example.com"]), [])
        XCTAssertEqual(notes(replyTo: ["Desk@Mail.Example.com"]), [])
    }

    func testAFirstMessageFromAnAddressIsNoted() {
        XCTAssertEqual(notes(replyTo: ["desk@example.com"], first: true), ["First message from this address"])
    }

    func testEveryReplyToAddressElsewhereIsNamedBeforeTheFirstMessageNote() {
        XCTAssertEqual(
            notes(replyTo: ["desk@other.example", "help@example.com", "billing@third.example"], first: true),
            ["Replies go to desk@other.example, billing@third.example", "First message from this address"]
        )
    }

    func testAMessageWithoutASenderNotesEveryReplyToAddress() {
        XCTAssertEqual(
            SenderNotes(from: nil, replyTo: ["desk@example.com"], own: false).notes(first: false),
            ["Replies go to desk@example.com"]
        )
    }

    func testTheUsersOwnMailAndDraftsAreNeverNoted() {
        XCTAssertEqual(notes(replyTo: ["desk@other.example"], first: true, own: true), [])
    }
}
