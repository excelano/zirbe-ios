// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import XCTest
@testable import ZirbeTrust

final class LinkMarksTests: XCTestCase {
    private func marks(approving site: String? = nil, claimed: String? = nil, asAddresses: Bool = false) -> LinkMarks {
        LinkMarks(
            sites: Sites(approved: site.map { [$0] } ?? [], vouched: nil),
            claimed: claimed,
            targets: Targets([]),
            asAddresses: asAddresses
        )
    }

    private func text(_ href: String, _ text: String, holdsElement: Bool = false, _ marks: LinkMarks) -> LinkMark {
        marks.mark(href: href, text: text, holdsElement: holdsElement, holdsImage: false)
    }

    private func image(_ href: String, _ marks: LinkMarks) -> LinkMark {
        marks.mark(href: href, text: "", holdsElement: true, holdsImage: true)
    }

    func testAnUnapprovedLinkIsRedWithItsHostAfterIt() {
        XCTAssertEqual(text("https://evil.example/a", "Click here", holdsElement: true, marks()), .red(host: "evil.example"))
    }

    func testAnApprovedLinkKeepsTheSendersStyle() {
        XCTAssertEqual(text("https://evil.example/a", "Click here", marks(approving: "evil.example")), .leave)
    }

    func testAnApprovedSitesWarnedLinkIsMarked() {
        XCTAssertEqual(text("https://www.example.org/wp-admin/x", "Sign in", marks(approving: "example.org")), .red(host: "www.example.org"))
    }

    func testALinkLeavingTheBrandTheSenderClaimsIsMarked() {
        XCTAssertEqual(text("https://evil.example/a", "Pay", marks(approving: "evil.example", claimed: "PayPal")), .red(host: "evil.example"))
    }

    func testALinkWhoseTextIsItsHostGetsNoHostAfterIt() {
        for written in ["www.evil.example", "evil.example", "https://www.evil.example/"] {
            XCTAssertEqual(text("https://www.evil.example/", written, marks()), .red(host: nil), written)
        }
    }

    func testALinkWhoseTextIsAnotherSitesAddressIsMarkedForThatSite() {
        let approving = marks(approving: "evil.example")
        XCTAssertEqual(text("https://evil.example/", "www.paypal.com", approving), .red(host: nil))
        XCTAssertEqual(text("https://www.paypal.com/", "evil.example", approving), .leave)
    }

    func testAnImageLinkGetsALockBadge() {
        XCTAssertEqual(image("https://evil.example/", marks()), .lock)
        XCTAssertEqual(image("https://evil.example/b", marks()), .lock)
    }

    func testAnApprovedImageLinkGetsNoBadge() {
        XCTAssertEqual(image("https://evil.example/", marks(approving: "evil.example")), .leave)
    }

    func testLinksShownAsAddressesReadTheirHostAndPath() {
        let shown = marks(approving: "good.example", asAddresses: true)
        XCTAssertEqual(text("https://evil.example/account/verify?id=1", "Verify", shown), .asAddress("evil.example/account/verify", red: true))
        XCTAssertEqual(text("https://good.example/", "Home", shown), .asAddress("good.example", red: false))
        let long = String(repeating: "a", count: 80)
        XCTAssertEqual(
            text("https://good.example/\(long)", "Long", shown),
            .asAddress("good.example/\(String(repeating: "a", count: 59))\u{2026}", red: false)
        )
        XCTAssertEqual(image("https://evil.example/q", shown), .lock)
    }

    func testALinkWhoseTextHidesPartOfItselfGetsItsHost() {
        XCTAssertEqual(
            text("https://paypal.com.evil.example/", "paypal.com.evil.example", holdsElement: true, marks()),
            .red(host: "paypal.com.evil.example")
        )
    }

    func testALinkWithNoTextOrImageGetsItsHost() {
        XCTAssertEqual(marks().mark(href: "https://evil.example/", text: " \n", holdsElement: false, holdsImage: false), .red(host: "evil.example"))
    }

    func testAMailtoLinkIsLeftAlone() {
        XCTAssertEqual(text("mailto:help@evil.example", "Write to us", marks()), .leave)
        XCTAssertEqual(text(" MAILTO:help@evil.example", "Write to us", marks()), .leave)
    }

    func testOnlyAWebLinkIsMarked() {
        XCTAssertEqual(text("ftp://evil.example/a", "Files", marks()), .leave)
        XCTAssertEqual(text("javascript:alert(1)", "Run", marks()), .leave)
        XCTAssertEqual(text("https:", "Nothing", marks()), .leave)
        XCTAssertEqual(text("  HTTP://evil.example/a ", "Click", marks()), .red(host: "evil.example"))
    }

    func testAQRCodesLinkIsMarkedAsItsHostAndKeepsThePageStyleWhenApproved() {
        let href = "https://pay-portal.example/q"
        XCTAssertEqual(text(href, "pay-portal.example", marks()), .red(host: nil))
        XCTAssertEqual(text(href, "pay-portal.example", marks(approving: "pay-portal.example")), .leave)
    }

    func testALinkIsMarkedExactlyWhenItDoesNotOpenAtOnce() {
        let cases: [(String, LinkMarks)] = [
            ("https://evil.example/a", marks()),
            ("https://www.example.org/a", marks(approving: "example.org")),
            ("https://www.example.org/wp-admin/x", marks(approving: "example.org")),
            ("https://evil.example/a", marks(approving: "evil.example", claimed: "PayPal")),
            ("https://docs.google.com/forms/d/x", marks(approving: "docs.google.com")),
        ]
        for (href, marks) in cases {
            let opens = marks.judge(href: href, text: "Open")?.opensAtOnce
            for (holdsImage, written) in [(false, "Open"), (true, ""), (false, "")] {
                let mark = marks.mark(href: href, text: written, holdsElement: false, holdsImage: holdsImage)
                XCTAssertEqual(mark != .leave, opens == false, "\(href) \(written) \(mark)")
            }
        }
    }
}

final class QRLinksTests: XCTestCase {
    func testAQRCodeOfAWebAddressBecomesALink() {
        XCTAssertEqual(qrLinks(["https://pay-portal.example/q"]), ["https://pay-portal.example/q"])
        XCTAssertEqual(qrLinks([" https://pay-portal.example/q\n"]), ["https://pay-portal.example/q"])
    }

    func testACodeHoldingTextOrAPhoneNumberGivesNothing() {
        for text in [
            "Hello from the allotment",
            "tel:+15551234567",
            "+1 555 123 4567",
            "mailto:orders@lindenmoor.example",
            "javascript:alert(1)",
            "file:///etc/passwd",
            "https://",
        ] {
            XCTAssertEqual(qrLinks([text]), [], text)
        }
    }

    func testAQRChipNamesItsHostAndIsRedUnlessItsLinkOpensAtOnce() {
        let marks = LinkMarks(sites: Sites(approved: ["example.org"], vouched: nil), claimed: nil, targets: Targets([]), asAddresses: false)
        XCTAssertEqual(marks.qrChip("https://www.example.org/a"), QRChip(text: "www.example.org", opensAtOnce: true))
        XCTAssertEqual(marks.qrChip("https://www.example.org/wp-admin/x"), QRChip(text: "www.example.org", opensAtOnce: false))
        XCTAssertEqual(marks.qrChip("https://garden.example/"), QRChip(text: "garden.example", opensAtOnce: false))
        XCTAssertNil(marks.qrChip("mailto:a@garden.example"))
    }

    func testEveryWebAddressIsFoundOnceInOrder() {
        XCTAssertEqual(
            qrLinks([
                "https://first.example/a",
                "WIFI:S:garden;T:WPA;P:secret;;",
                "https://second.example/b",
                "https://first.example/a",
            ]),
            ["https://first.example/a", "https://second.example/b"]
        )
    }

    func testAPayloadIsAFoundTwiceOnlyWhenItsBytesRepeat() {
        let composed = "https://caf\u{E9}.example/a"
        let decomposed = "https://cafe\u{301}.example/a"
        XCTAssertEqual(qrLinks([composed, decomposed, composed]).map { Array($0.utf8) }, [Array(composed.utf8), Array(decomposed.utf8)])
    }

    func testMarksAreEqualOnlyWhenEveryInputIs() {
        let base = LinkMarks(
            sites: Sites(approved: ["garden.example"], vouched: "vendor.example"),
            claimed: "Vendor",
            targets: Targets(["vendor.example"]),
            asAddresses: false
        )
        XCTAssertEqual(base, LinkMarks(
            sites: Sites(approved: ["garden.example"], vouched: "vendor.example"),
            claimed: "Vendor",
            targets: Targets(["vendor.example"]),
            asAddresses: false
        ))
        var changed = [LinkMarks](repeating: base, count: 5)
        changed[0].sites.approved.append("shop.example")
        changed[1].sites.vouched = nil
        changed[2].claimed = nil
        changed[3].targets = Targets(["vendor.example", "garden.example"])
        changed[4].asAddresses = true
        for marks in changed {
            XCTAssertNotEqual(marks, base)
        }
    }
}
