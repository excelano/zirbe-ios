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

    func testEveryRefusalKlartextThrowsRefusesThePage() {
        let link = "<a href=\"https://evil.example/\">Pay</a>"
        let deep = String(repeating: "<div>", count: 600) + link + String(repeating: "</div>", count: 600)
        XCTAssertEqual(PageMarks.page(deep, marks: marks()), .refused, "too deep")
        let grown = "<a href=\"https://evil.example/\">" + String(repeating: "<br>", count: 20_000) + "</a>"
        XCTAssertEqual(PageMarks.page(grown, marks: marks()), .refused, "too large once marked")
        let late = PageMarks.page(link, marks: marks()) { try Klartext.rewriteAnchors(in: $0, timeLimit: .zero, $1) }
        XCTAssertEqual(late, .refused, "over the time limit")
        let lateChip = PageMarks.page(
            "<img src=\"cid:a\">", marks: marks(), codes: [ImageCodes(source: "cid:a", links: ["https://pay-portal.example/q"])],
            inserter: { try Klartext.insertLink(in: $0, afterImageWithSource: $1, href: $2, text: $3, timeLimit: .zero) }
        )
        XCTAssertEqual(lateChip, .refused, "a chip over the time limit")
        XCTAssertNotEqual(PageMarks.page(link, marks: marks()), .refused)
    }

    func testEachCodesChipIsAddedAfterItsImageBeforeTheLinksAreMarked() {
        var inserted: [[String]] = []
        var rewritten: String?
        let codes = [
            ImageCodes(source: "cid:a", links: ["https://garden.example/one", "https://evil.example/two"]),
            ImageCodes(source: "data:b", links: ["mailto:x@evil.example", "https://evil.example/three"]),
        ]
        let page = PageMarks.page(
            "<p>page</p>",
            marks: marks(approving: ["garden.example"]),
            codes: codes,
            inserter: { html, source, href, text in
                inserted.append([source, href, text])
                return html + "[\(text)]"
            },
            rewriter: { html, _ in
                rewritten = html
                return html
            }
        )
        XCTAssertEqual(inserted, [
            ["cid:a", "https://evil.example/two", "evil.example"],
            ["cid:a", "https://garden.example/one", "garden.example"],
            ["data:b", "https://evil.example/three", "evil.example"],
        ])
        XCTAssertEqual(rewritten, "<p>page</p>[evil.example][garden.example][evil.example]")
        XCTAssertEqual(page, .page("<p>page</p>[evil.example][garden.example][evil.example]"))
    }

    func testAChipThatCannotBeAddedRefusesThePage() {
        let page = PageMarks.page(
            "<p>page</p>",
            marks: marks(),
            codes: [ImageCodes(source: "cid:a", links: ["https://evil.example/"])],
            inserter: { _, _, _, _ in throw Unreadable() }
        )
        XCTAssertEqual(page, .refused)
    }

    func testKlartextDrawsChipsInOrderAndMarksTheUnapprovedOne() throws {
        let page = PageMarks.page(
            "<p>Scan to pay:</p><img src=\"cid:code\"><p>Thanks</p>",
            marks: marks(approving: ["garden.example"]),
            codes: [ImageCodes(source: "cid:code", links: ["https://garden.example/a", "https://pay-portal.example/q"])]
        )
        guard case .page(let html) = page else { return XCTFail("\(page)") }
        let garden = try XCTUnwrap(html.range(of: ">garden.example</a>"), html)
        let portal = try XCTUnwrap(html.range(of: "pay-portal.example</a>"), html)
        XCTAssertLessThan(garden.lowerBound, portal.lowerBound, html)
        XCTAssertLessThan(try XCTUnwrap(html.range(of: "cid:code")).lowerBound, garden.lowerBound, html)
        XCTAssertLessThan(portal.lowerBound, try XCTUnwrap(html.range(of: "Thanks")).lowerBound, html)
        XCTAssertEqual(html.components(separatedBy: "\u{29C9} ").count, 3, html)
        XCTAssertFalse(html.contains("(pay-portal.example)"), "a chip's text is its host, so no host follows it")
        XCTAssertFalse(html.contains("(garden.example)"))
        func opening(_ text: Range<String.Index>) -> String {
            let start = html[..<text.lowerBound].range(of: "<a ", options: .backwards)?.lowerBound ?? text.lowerBound
            return String(html[start..<text.lowerBound])
        }
        XCTAssertTrue(opening(portal).contains("font-weight: bold"), opening(portal))
        XCTAssertFalse(opening(garden).contains("font-weight: bold"), opening(garden))
    }

    func testAChipFollowsAnImageWhoseSourceHoldsAnEntity() throws {
        let html = "<p>Scan:</p><img src=\"cid:a&amp;b@shop.example\"><p>Thanks</p>"
        let source = try XCTUnwrap(PageImages.sources(in: html).first)
        let page = PageMarks.page(html, marks: marks(), codes: [ImageCodes(source: source, links: ["https://pay-portal.example/q"])])
        guard case .page(let marked) = page else { return XCTFail("\(page)") }
        XCTAssertTrue(marked.contains("pay-portal.example</a>"), marked)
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
            let took = ContinuousClock().measure {
                page = PageMarks.page(html, marks: judged) { try Klartext.rewriteAnchors(in: $0, timeLimit: .seconds(60), $1) }
            }
            XCTAssertNotEqual(page, .refused, name)
            print("marking time: \(name), \(html.utf8.count) bytes: \(took)")
        }
    }
}
