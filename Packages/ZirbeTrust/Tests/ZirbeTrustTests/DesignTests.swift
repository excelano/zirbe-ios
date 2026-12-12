// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import XCTest
@testable import ZirbeTrust

extension Runners {
    static let design: Runner = { testCase, check in
        check.equal("output", designed(html: try testCase.string("html")))
    }
}

final class DesignTests: XCTestCase {
    func testAPictureLoadedFromTheWebMakesItDesigned() {
        XCTAssertTrue(designed(html: #"<p>Hi.</p><img src="https://cdn.example.com/hero.jpg" width="600">"#))
    }

    func testAPersonalNoteIsNotDesigned() {
        XCTAssertFalse(designed(html: #"<div dir="ltr">See you at noon.</div>"#))
    }

    func testAReplyIsJudgedByItsOwnWords() {
        XCTAssertFalse(designed(html: #"<div>Yes.</div><blockquote><img src="https://x.example.com/a.png"></blockquote>"#))
    }
}
