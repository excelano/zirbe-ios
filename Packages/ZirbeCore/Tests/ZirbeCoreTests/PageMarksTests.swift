// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import XCTest
import Klartext
import ZirbeTrust
@testable import ZirbeCore

final class PageMarksTests: XCTestCase {
    private func marks(approving sites: [String] = [], asAddresses: Bool = false) -> LinkMarks {
        LinkMarks(sites: Sites(approved: sites, vouched: nil), claimed: nil, targets: Targets([]), asAddresses: asAddresses)
    }

    private struct Unreadable: Error {}

    func testEachMarkBecomesTheRewriteKlartextDraws() {
        XCTAssertEqual(PageMarks.rewrite(.leave), .leave)
        XCTAssertEqual(PageMarks.rewrite(.red(host: "evil.example")), .mark(after: " (evil.example)"))
        XCTAssertEqual(PageMarks.rewrite(.red(host: nil)), .mark(after: nil))
        XCTAssertEqual(PageMarks.rewrite(.lock), .lock)
        XCTAssertEqual(PageMarks.rewrite(.asAddress("evil.example/a", red: true)), .replaceText("evil.example/a", marked: true))
        XCTAssertEqual(PageMarks.rewrite(.asAddress("garden.example/a", red: false)), .replaceText("garden.example/a", marked: false))
    }

    func testEachLinkIsDecidedFromItsFactsAsKlartextGivesThem() {
        let judged = marks(approving: ["garden.example"])
        let facts = [
            AnchorFacts(index: 0, href: "https://garden.example/a", text: "Garden", holdsElement: false, holdsImage: false),
            AnchorFacts(index: 1, href: "https://evil.example/a", text: "Pay", holdsElement: true, holdsImage: false),
            AnchorFacts(index: 2, href: "https://evil.example/b", text: "", holdsElement: true, holdsImage: true),
            AnchorFacts(index: 3, href: "https://evil.example/c", text: "", holdsElement: false, holdsImage: false),
            AnchorFacts(index: 4, href: " https://evil.example/d", text: "www.bank.example", holdsElement: false, holdsImage: false),
            AnchorFacts(index: 5, href: "mailto:a@evil.example", text: "Write", holdsElement: false, holdsImage: false),
        ]
        var decided: [AnchorRewrite] = []
        let page = PageMarks.page("<p>page</p>", marks: judged) { html, decide in
            decided = facts.map(decide)
            return html + "<!-- marked -->"
        }
        XCTAssertEqual(page, .page("<p>page</p><!-- marked -->"))
        XCTAssertEqual(decided, facts.map {
            PageMarks.rewrite(judged.mark(href: $0.href, text: $0.text, holdsElement: $0.holdsElement, holdsImage: $0.holdsImage))
        })
        XCTAssertEqual(decided, [.leave, .mark(after: " (evil.example)"), .lock, .mark(after: " (evil.example)"), .mark(after: nil), .leave])
    }

    func testAPageThatCannotBeReadIsRefusedRatherThanShownUnmarked() {
        var asked = false
        let page = PageMarks.page("<a href=\"https://evil.example/\">Pay</a>", marks: marks()) { _, _ in
            asked = true
            throw Unreadable()
        }
        XCTAssertTrue(asked)
        XCTAssertEqual(page, .refused)
    }

    func testKlartextMarksAnUnapprovedLinkAndLeavesAnApprovedOne() throws {
        let page = PageMarks.page(
            "<p><a href=\"https://garden.example/a\">Garden</a> <a href=\"https://evil.example/a\">Pay</a></p>",
            marks: marks(approving: ["garden.example"])
        )
        guard case .page(let html) = page else { return XCTFail("\(page)") }
        XCTAssertTrue(html.contains("(evil.example)"), html)
        XCTAssertFalse(html.contains("(garden.example)"), html)
    }

    func testShowingLinksAsTheirAddressesWritesTheHostAndPath() throws {
        let page = PageMarks.page("<a href=\"https://evil.example/pay/now\">Pay</a>", marks: marks(asAddresses: true))
        guard case .page(let html) = page else { return XCTFail("\(page)") }
        XCTAssertTrue(html.contains(">evil.example/pay/now<"), html)
    }

    func testMarkingTimes() throws {
        let row = "<tr><td style=\"padding:8px\"><p>Our autumn range is here, with a word from the head gardener about what to plant before the frost and how to keep it.</p>"
            + "<a href=\"https://shop.example/item\">See the range</a> <a href=\"https://garden.example/a\"><img src=\"cid:x\" alt=\"\"></a></td></tr>"
        var large = "<html><body><table>"
        while large.utf8.count < 500_000 { large += row }
        large += "</table></body></html>"
        let judged = marks(approving: ["garden.example"])
        for (name, html) in [("fixture", DemoData.markedLinksPage), ("500 KB", large)] {
            var page = MarkedPage.refused
            let took = ContinuousClock().measure { page = PageMarks.page(html, marks: judged) }
            XCTAssertNotEqual(page, .refused, name)
            print("marking time: \(name), \(html.utf8.count) bytes: \(took)")
        }
    }
}
