// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import XCTest
@testable import ZirbeTrust

private func judged(_ href: String, _ text: String = "", approving site: String? = nil) throws -> JudgedLink {
    let marks = LinkMarks(
        sites: Sites(approved: site.map { [$0] } ?? [], vouched: nil),
        claimed: nil,
        targets: Targets([]),
        asAddresses: false
    )
    return try XCTUnwrap(marks.judge(href: href, text: text))
}

private func labels(_ link: JudgedLink, warned: Bool? = nil) -> [String] {
    LinkPanelButtons(link: link, warned: warned ?? !link.warnings.isEmpty).buttons.map(\.label)
}

private let clean = LinkOrigin.message(warnings: [])

final class LinkPanelButtonsTests: XCTestCase {
    func testAnApprovedLinkOpensWithoutThePanel() throws {
        let link = try judged("https://www.example.org/a", "Read more", approving: "example.org")
        XCTAssertTrue(LinkPanelButtons.opensAtOnce(link, from: clean))
        XCTAssertEqual(link.address, "https://www.example.org/a")
    }

    func testAnUnapprovedLinkOpensThePanel() throws {
        XCTAssertFalse(LinkPanelButtons.opensAtOnce(try judged("https://garden.example/a", approving: "example.org"), from: clean))
        XCTAssertFalse(LinkPanelButtons.opensAtOnce(try judged("https://www.example.org/wp-admin/x", approving: "example.org"), from: clean))
        XCTAssertFalse(LinkPanelButtons.opensAtOnce(try judged("https://www.example.org/a", approving: "example.org"), from: .outside))
    }

    func testAWarnedSendersApprovedLinkStillOpensAtOnce() throws {
        let link = try judged("https://www.example.org/a", approving: "example.org")
        XCTAssertTrue(LinkPanelButtons.opensAtOnce(link, from: .message(warnings: [.fakeReply])))
        XCTAssertTrue(LinkPanelButtons.opensAtOnce(link, from: .message(warnings: nil)))
    }

    func testAWarnedSendersLinkOpensThePanelWarned() throws {
        let link = try judged("https://garden.example/a")
        XCTAssertTrue(link.warnings.isEmpty)
        XCTAssertTrue(LinkPanelButtons(link: link, from: .message(warnings: [.fakeReply])).warned)
        XCTAssertFalse(LinkPanelButtons(link: link, from: clean).warned)
        XCTAssertFalse(LinkPanelButtons(link: link, from: .outside).warned)
    }

    func testASenderNotYetJudgedCountsAsWarned() throws {
        let buttons = LinkPanelButtons(link: try judged("https://garden.example/a"), from: .message(warnings: nil))
        XCTAssertTrue(buttons.warned)
        XCTAssertFalse(buttons.buttons.contains(.approve))
    }

    func testALinkZirbeOffersOutsideThePageAlwaysOpensThePanel() throws {
        let approved = try judged("https://www.example.org/a", approving: "example.org")
        for warnings in [[], [SenderWarning.fakeReply], nil] {
            XCTAssertTrue(LinkPanelButtons.opensAtOnce(approved, from: .message(warnings: warnings)))
            XCTAssertFalse(LinkPanelButtons.opensAtOnce(approved, from: .message(warnings: warnings).offeredOutsidePage))
        }
        XCTAssertFalse(LinkPanelButtons.opensAtOnce(approved, from: LinkOrigin.outside.offeredOutsidePage))
    }

    func testALinkZirbeOffersIsJudgedWithTheMessageThatOffersIt() throws {
        let link = try judged("https://garden.example/a")
        for warnings in [[], [SenderWarning.fakeReply], nil] {
            XCTAssertEqual(
                LinkPanelButtons(link: link, from: .message(warnings: warnings).offeredOutsidePage),
                LinkPanelButtons(link: link, from: .message(warnings: warnings))
            )
        }
        XCTAssertEqual(LinkPanelButtons(link: link, from: LinkOrigin.outside.offeredOutsidePage), LinkPanelButtons(link: link, from: .outside))
    }

    func testALinkWarningMakesThePanelWarned() throws {
        XCTAssertTrue(LinkPanelButtons(link: try judged("http://192.0.2.7/login"), from: .outside).warned)
    }

    func testACleanLinkOffersApproveSiteAndOpenOnce() throws {
        XCTAssertEqual(
            labels(try judged("https://garden.example/seeds")),
            ["Approve Site and Open", "Open Once", "Copy Address", "Cancel"]
        )
    }

    func testApproveSiteIsWithheldWhenAWarningApplies() throws {
        let warned = try judged("https://garden.example/wp-content/order.html")
        XCTAssertFalse(warned.warnings.isEmpty)
        XCTAssertFalse(labels(warned).contains("Approve Site and Open"))
        let shared = try judged("https://docs.google.com/forms/d/e/x/viewform")
        XCTAssertTrue(shared.shared && shared.warnings.isEmpty)
        XCTAssertFalse(labels(shared).contains("Approve Site and Open"))
    }

    func testOpenAnywayReplacesOpenOnceWhenWarned() throws {
        let warned = labels(try judged("http://192.0.2.7/login"))
        XCTAssertFalse(warned.contains("Open Once"))
        XCTAssertEqual(warned.last, "Open Anyway")
        let shared = labels(try judged("https://docs.google.com/forms/d/e/x/viewform"))
        XCTAssertTrue(shared.contains("Open Once"))
        XCTAssertFalse(shared.contains("Open Anyway"))
    }

    func testAWarnedSendersCleanLinkOffersNoApprovalAndOpensOnlyAnyway() throws {
        let clean = try judged("https://garden.example/seeds?utm_source=mail")
        XCTAssertTrue(clean.warnings.isEmpty && clean.approve != nil)
        XCTAssertEqual(
            labels(clean, warned: true),
            ["Copy Address", "Cancel", "Open Without Tracking", "Open Anyway"]
        )
    }

    func testOpeningWithoutTrackingIsOfferedWhenTheAddressHasTracking() throws {
        let tagged = labels(try judged("https://garden.example/seeds?utm_source=mail"))
        XCTAssertTrue(tagged.contains("Open Without Tracking"))
        let warned = labels(try judged("http://192.0.2.7/login?utm_source=mail"))
        XCTAssertEqual(Array(warned.suffix(2)), ["Open Without Tracking", "Open Anyway"])
        XCTAssertFalse(labels(try judged("https://garden.example/seeds")).contains("Open Without Tracking"))
    }

    func testOneGapSetsTheOpeningButtonsApartAfterCancel() throws {
        let warned = LinkPanelButtons(link: try judged("http://192.0.2.7/login?utm_source=mail"), warned: true)
        XCTAssertEqual(warned.together, [.copy, .cancel])
        XCTAssertEqual(warned.apart, [.withoutTracking, .openAnyway])
        let clean = LinkPanelButtons(link: try judged("https://garden.example/seeds?utm_source=mail"), warned: false)
        XCTAssertEqual(clean.together, clean.buttons)
        XCTAssertTrue(clean.apart.isEmpty)
    }

    func testEachButtonOpensWhatTheDesktopOpens() throws {
        let link = try judged("https://garden.example/seeds?id=7&utm_source=mail")
        XCTAssertEqual(LinkPanelButton.approve.opens(link), "https://garden.example/seeds?id=7&utm_source=mail")
        XCTAssertEqual(LinkPanelButton.openOnce.opens(link), link.address)
        XCTAssertEqual(LinkPanelButton.openAnyway.opens(link), link.address)
        XCTAssertEqual(LinkPanelButton.withoutTracking.opens(link), "https://garden.example/seeds?id=7")
        XCTAssertNil(LinkPanelButton.copy.opens(link))
        XCTAssertNil(LinkPanelButton.cancel.opens(link))
    }

    func testAClickTrackerUnwrappedFromASafeLinkOpensWithoutTrackingAtItsDestination() throws {
        let link = try judged("https://eur01.safelinks.protection.outlook.com/?url=https%3A%2F%2Fexample.org%2Fdoc%3Futm_medium%3Demail&data=x")
        XCTAssertEqual(link.address, "https://example.org/doc?utm_medium=email")
        XCTAssertEqual(LinkPanelButton.withoutTracking.opens(link), "https://example.org/doc")
    }
}

final class LinkPanelTextTests: XCTestCase {
    func testTheRegistrableDomainIsSplitFromTheRestOfTheHost() throws {
        let link = try judged("https://mail.shop.garden.example/a")
        XCTAssertEqual(link.shownHost.rest, "mail.shop.")
        XCTAssertEqual(link.shownHost.site, "garden.example")
    }

    func testAHostThatIsItsOwnSiteHasNoRest() throws {
        let link = try judged("https://garden.example/a")
        XCTAssertEqual(link.shownHost.rest, "")
        XCTAssertEqual(link.shownHost.site, "garden.example")
    }

    func testANumericAddressIsShownAsOnePiece() throws {
        for href in ["http://192.0.2.7/login", "http://0xC0000207/"] {
            let numeric = try judged(href)
            XCTAssertEqual(numeric.shownHost.rest, "", href)
            XCTAssertEqual(numeric.shownHost.site, "192.0.2.7", href)
        }
    }

    func testAnEncodedHostIsShownAsItReads() throws {
        let link = try judged("https://www.xn--mnchen-3ya.de/")
        XCTAssertEqual(link.shownHost.rest, "www.")
        XCTAssertEqual(link.shownHost.site, "münchen.de")
    }

    func testTheShownAddressIsCutAt300Scalars() throws {
        let long = "https://garden.example/" + String(repeating: "a", count: 400)
        let link = try judged(long)
        XCTAssertEqual(link.shownAddress.unicodeScalars.count, 300)
        XCTAssertTrue(link.address.unicodeScalars.count > 300)
        XCTAssertTrue(long.hasPrefix(link.shownAddress))
        XCTAssertEqual(try judged("https://garden.example/a").shownAddress, "https://garden.example/a")
    }

    func testTheFactsFollowTheDesktopsWording() throws {
        XCTAssertEqual(
            try judged("https://evil.example/a", "garden.example").facts,
            ["The message linked this to evil.example; Zirbe opens the address it shows."]
        )
        XCTAssertEqual(
            try judged("https://u1.ct.sendgrid.net/ls/click?x").facts,
            ["u1.ct.sendgrid.net is a click-tracking service: it records the click and sends you on to another site."]
        )
        XCTAssertEqual(
            try judged("https://docs.google.com/forms/d/e/x/viewform").facts,
            ["Anyone can publish on docs.google.com, so who wrote this page is unknown."]
        )
        XCTAssertEqual(try judged("https://garden.example/a").facts, [])
    }
}
