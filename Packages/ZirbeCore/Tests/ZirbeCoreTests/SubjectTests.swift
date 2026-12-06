// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import XCTest
import ZirbeTrust

final class SubjectTests: XCTestCase {
    func testStripsSingleRe() {
        XCTAssertEqual(Subject.normalized("Re: Hello"), "Hello")
    }

    func testStripsRepeatedMixedPrefixes() {
        XCTAssertEqual(Subject.normalized("RE: re: Fwd: Hello"), "Hello")
    }

    func testStripsCounterForm() {
        XCTAssertEqual(Subject.normalized("Re[2]: Hello"), "Hello")
    }

    func testLeavesPlainSubject() {
        XCTAssertEqual(Subject.normalized("Hello"), "Hello")
    }

    func testDoesNotStripInteriorWord() {
        XCTAssertEqual(Subject.normalized("Regarding the report"), "Regarding the report")
    }

    func testEmpty() {
        XCTAssertEqual(Subject.normalized(""), "")
        XCTAssertEqual(Subject.normalized("   "), "")
    }

    func testTellsAReplyFromAForward() {
        XCTAssertTrue(Subject.isReply("Re: Lunch"))
        XCTAssertTrue(Subject.isReply("SV: Möte"))
        XCTAssertTrue(Subject.isReply("Antw: Afspraak"))
        XCTAssertTrue(Subject.isReply("RE[2]: Lunch"))
        XCTAssertFalse(Subject.isReply("Fwd: Re: Lunch"))
        XCTAssertFalse(Subject.isReply("Lunch"))
        XCTAssertFalse(Subject.isReply("Review: draft"))
        XCTAssertEqual(Subject.normalized("SV: VS: Möte"), "Möte")
        XCTAssertEqual(Subject.normalized("WG: AW: Termin"), "Termin")
    }
}
