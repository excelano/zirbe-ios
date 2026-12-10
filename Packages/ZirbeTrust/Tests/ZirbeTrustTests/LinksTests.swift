// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import XCTest
@testable import ZirbeTrust

final class LinksTests: XCTestCase {
    private func sites(_ approved: [String] = [], vouched: String? = nil) -> Sites {
        Sites(approved: approved, vouched: vouched)
    }

    private func judged(_ href: String, _ text: String = "", sites: Sites = Sites(approved: [], vouched: nil), claimed: String? = nil, targets: Targets = Targets([])) throws -> JudgedLink {
        try XCTUnwrap(judgeLink(href: href, text: text, sites: sites, claimed: claimed, targets: targets), href)
    }

    private func plain(_ href: String, _ text: String) throws -> JudgedLink {
        try judged(href, text)
    }

    private func nested(_ levels: Int, _ wrap: (String) -> String) -> String {
        (0..<levels).reduce("https://evil.example/login") { inner, _ in wrap(inner) }
    }

    private func google(_ inner: String) -> String {
        "https://www.google.com/url?q=" + WebAddress.formEncoded(inner)
    }

    private func safelink(_ inner: String) -> String {
        "https://nam02.safelinks.protection.outlook.com/?url=" + WebAddress.formEncoded(inner) + "&data=x"
    }

    func testALinkWhoseTextIsAnAddressElsewhereOpensTheAddressShown() throws {
        XCTAssertEqual(destination(href: "https://evil.example/x", text: "www.paypal.com")?.serialization, "https://www.paypal.com/")
        XCTAssertEqual(destination(href: "https://www.paypal.com/signin?x=1", text: "paypal.com")?.serialization, "https://www.paypal.com/signin?x=1")
        let link = try plain("https://evil.example/x", "www.paypal.com")
        XCTAssertEqual(link.written, "evil.example")
        XCTAssertEqual(link.host, "www.paypal.com")
    }

    func testLinkTextNamingItsOwnSiteOrNoSiteKeepsTheLink() throws {
        XCTAssertEqual(destination(href: "https://login.example.net/", text: "https://www.mybank.com/login")?.serialization, "https://www.mybank.com/login")
        let sub = try plain("https://click.mybank.com/x", "mybank.com.")
        XCTAssertNil(sub.written)
        XCTAssertEqual(sub.host, "click.mybank.com")
        XCTAssertNil(try plain("https://example.com/", "here.").written)
        XCTAssertNil(try plain("https://example.com/", "Read the story").written)
    }

    func testTextNamesASiteWhenItIsAnAddressOnIt() {
        XCTAssertTrue(namesSite(text: "www.evil.example", host: "evil.example"))
        XCTAssertTrue(namesSite(text: "evil.example", host: "www.evil.example"))
        XCTAssertTrue(namesSite(text: "https://evil.example/a", host: "login.evil.example"))
        XCTAssertFalse(namesSite(text: "login.evil.example", host: "evil.example"))
        XCTAssertFalse(namesSite(text: "Click here", host: "evil.example"))
        XCTAssertFalse(namesSite(text: "paypal.com@evil.example", host: "evil.example"))
    }

    func testLinkTextWithAnotherSchemeIsNotOpened() throws {
        let link = try plain("https://example.com/", "javascript://evil.example/%0Aalert(1)")
        XCTAssertNil(link.written)
        XCTAssertEqual(link.address, "https://example.com/")
    }

    func testALinkWithoutAHostIsNotJudged() {
        XCTAssertNil(destination(href: "javascript:alert(1)", text: ""))
        XCTAssertNil(destination(href: "not a link", text: ""))
        XCTAssertNil(judgeLink(href: "mailto:a@example.com", text: "", sites: sites(), claimed: nil, targets: Targets([])))
    }

    func testAWrappedLinkIsJudgedWhereItLeads() throws {
        let href = "https://nam02.safelinks.protection.outlook.com/?url=https%3A%2F%2Fwww.example.org%2Fa&data=x"
        let link = try judged(href, "Read more", sites: sites(["example.org"]))
        XCTAssertTrue(link.approved)
        XCTAssertEqual(link.address, "https://www.example.org/a")
        let google = try plain("https://www.google.com/url?q=https://xn--pple-43d.com/login", "Sign in")
        XCTAssertEqual(google.host, "xn--pple-43d.com")
        XCTAssertEqual(google.warnings.count, 1)
        guard case .encoded = google.warnings.first else { return XCTFail("\(google.warnings)") }
    }

    func testAKnownSendersOwnDomainApprovesItsLinksButSharedHostsNever() {
        let vouched = sites(vouched: "amazon.com")
        XCTAssertTrue(vouched.approves("www.amazon.com"))
        XCTAssertFalse(vouched.approves("amazon.com.evil.example"))
        XCTAssertFalse(sites(["docs.google.com"]).approves("docs.google.com"))
        XCTAssertFalse(sites(vouched: "google.com").approves("docs.google.com"))
        XCTAssertTrue(sites(["example.org"]).approves("Www.Example.org"))
        XCTAssertFalse(sites(["example.org"]).approves("badexample.org"))
        XCTAssertFalse(sites().approves("example.org"))
    }

    func testEachLinkWarningFiresOnItsCase() throws {
        let targets = Targets(["paypal.com"])
        let w = { (href: String, claimed: String?) throws -> [LinkWarning] in
            try self.judged(href, claimed: claimed, targets: targets).warnings
        }
        XCTAssertEqual(try w("http://192.0.2.7/login", nil), [.numeric])
        guard case .encoded = try w("https://xn--pypal-4ve.com/", nil).first else { return XCTFail("not encoded") }
        XCTAssertEqual(try w("https://shop.example/wp-content/uploads/a.html", nil), [.wordPress])
        XCTAssertEqual(try w("https://shop.example/blog/WP-Admin/x", nil), [.wordPress])
        XCTAssertEqual(try w("https://shop.example/wp-contented/a", nil), [])
        XCTAssertEqual(try w("https://paypa1.com/", nil), [.lookAlike(like: "paypal.com")])
        XCTAssertEqual(try w("https://www.paypal.com/", nil), [])
        XCTAssertEqual(try w("https://docs.google.com/forms/d/x", nil), [])
        XCTAssertEqual(try w("https://evil.example/", "Microsoft 365"), [.outsideBrand(brand: "Microsoft", tracking: false)])
        XCTAssertEqual(try w("https://evil.example/", "OneDrive Notice"), [.outsideBrand(brand: "Microsoft", tracking: false)])
        XCTAssertEqual(try w("https://login.microsoftonline.com/", "Microsoft 365"), [])
        XCTAssertEqual(try w("https://evil.example/", "Microsofty"), [])
        XCTAssertEqual(try w("https://u123.ct.sendgrid.net/ls/click?x", "Microsoft 365"), [.outsideBrand(brand: "Microsoft", tracking: true)])
        let tracked = try judged("https://u123.ct.sendgrid.net/ls/click?x", targets: targets)
        XCTAssertTrue(tracked.tracking)
        XCTAssertTrue(tracked.warnings.isEmpty)
    }

    func testASharedHostIsAFactNotAWarning() throws {
        let listed = sites(["docs.google.com"])
        let shared = try judged("https://docs.google.com/forms/d/x", sites: listed)
        XCTAssertTrue(shared.shared)
        XCTAssertTrue(shared.warnings.isEmpty)
        XCTAssertFalse(shared.approved)
        XCTAssertNil(shared.approve)
        XCTAssertFalse(try judged("https://www.example.org/", sites: listed).shared)
    }

    func testApproveSiteIsOfferedOnlyForACleanUnsharedNamedHost() throws {
        let approve = { (href: String) throws -> String? in try self.judged(href).approve }
        XCTAssertEqual(try approve("https://shop.alice.github.io/x"), "alice.github.io")
        XCTAssertEqual(try approve("https://www.example.org/"), "example.org")
        XCTAssertNil(try approve("https://bit.ly/x"))
        XCTAssertNil(try approve("http://192.0.2.7/"))
        XCTAssertNil(try approve("https://xn--pple-43d.com/"))
        XCTAssertNil(try approve("https://shop.example/wp-admin/"))
    }

    func testASiteWithASharedPartOffersItsOwnHost() throws {
        let approve = { (href: String) throws -> String? in try self.judged(href).approve }
        XCTAssertEqual(try approve("https://www.google.com/maps"), "www.google.com")
        XCTAssertEqual(try approve("https://Maps.Google.com/"), "maps.google.com")
        XCTAssertNil(try approve("https://google.com/"))
        XCTAssertNil(try approve("https://sites.google.com/view/x"))
        XCTAssertNil(try approve("https://bucket.s3.amazonaws.com/a.png"))
    }

    func testAVouchedDomainAnyoneCanWriteFromApprovesNothing() {
        XCTAssertFalse(sites(vouched: "gmail.com").approves("mail.gmail.com"))
        XCTAssertFalse(sites(vouched: "github.io").approves("alice.github.io"))
        XCTAssertFalse(sites(vouched: "dropbox.com").approves("www.dropbox.com"))
        XCTAssertFalse(sites(["dropbox.com"], vouched: "gmail.com").approves("example.org"))
    }

    func testApprovingANumericAddressCoversThatAddressOnly() throws {
        let approved = sites(["192.0.2.7"])
        let followed = try judged("http://192.0.2.7/x", sites: approved)
        XCTAssertTrue(followed.approved)
        XCTAssertEqual(followed.host, "192.0.2.7")
        XCTAssertFalse(try judged("http://192.0.3.7/x", sites: approved).approved)
        let hex = try judged("http://0xC0000207/", sites: approved)
        XCTAssertEqual(hex.host, "192.0.2.7")
        XCTAssertTrue(hex.approved)
    }

    func testATrailingDotDoesNotHideTheHost() throws {
        let shared = try judged("https://docs.google.com./forms/x")
        XCTAssertEqual(shared.host, "docs.google.com")
        XCTAssertTrue(shared.shared)
        XCTAssertTrue(shared.warnings.isEmpty)
        XCTAssertNil(shared.approve)
        XCTAssertTrue(try judged("https://login.microsoftonline.com./", claimed: "Microsoft 365").warnings.isEmpty)
        XCTAssertTrue(try judged("https://u1.ct.sendgrid.net./ls/click").tracking)
        XCTAssertTrue(sites(["example.org"]).approves("www.example.org."))
    }

    func testLinkTextWithAUserNameDoesNotOverrideTheLink() throws {
        for text in [
            "paypal.com@evil.example",
            "paypal.com%2F@evil.example",
            "paypal.com:443@evil.example",
            "https://paypal.com@evil.example/login",
        ] {
            let link = try plain("https://shop.example/a", text)
            XCTAssertNil(link.written, text)
            XCTAssertEqual(link.host, "shop.example", text)
        }
    }

    func testLinkTextInParenthesesNamesItsHost() throws {
        let link = try plain("https://evil.example/x", "(paypal.com)")
        XCTAssertEqual(link.host, "paypal.com")
        XCTAssertEqual(link.written, "evil.example")
    }

    func testALinkStillWrappedPastTheCapIsNeverApproved() throws {
        for (href, sites) in [
            (nested(6, google), sites(["google.com"])),
            (nested(6, google), sites(vouched: "google.com")),
            (nested(6, safelink), sites(["outlook.com"])),
        ] {
            let link = try judged(href, sites: sites)
            XCTAssertFalse(link.approved, link.host)
            XCTAssertNil(link.approve)
            XCTAssertEqual(link.warnings, [.unfollowed])
        }
        let followed = try judged(nested(5, google), sites: sites(["google.com"]))
        XCTAssertEqual(followed.host, "evil.example")
        XCTAssertFalse(followed.warnings.contains(.unfollowed))
        XCTAssertEqual(
            LinkWarning.unfollowed.text(host: "www.google.com"),
            "This link passes through more redirects than Zirbe follows, so where it ends up isn't known."
        )
    }

    func testARedirectThatCannotBeFollowedIsNeverTheSiteItGoesTo() throws {
        let outlook = sites(["outlook.com"])
        let google = sites(["google.com", "google.co.uk"])
        for (href, sites) in [
            ("https://nam02.safelinks.protection.outlook.com/?url=evil.example%2Flogin&data=x", outlook),
            ("https://nam02.safelinks.protection.outlook.com/?url=%2F%2Fevil.example%2Flogin", outlook),
            ("https://nam02.safelinks.protection.outlook.com/?data=x", outlook),
            ("https://nam02.safelinks.protection.outlook.com/?url=javascript%3Aalert(1)", outlook),
            ("https://www.google.co.uk/url?q=evil.example", google),
            ("https://google.com/url?sa=t", google),
        ] {
            let link = try judged(href, sites: sites)
            XCTAssertFalse(link.approved, href)
            XCTAssertNil(link.approve, href)
            XCTAssertTrue(link.warnings.contains(.unfollowed), href)
        }
    }

    func testGoogleRedirectsOnAnyGoogleDomainAreFollowed() throws {
        let google = sites(["google.com", "google.co.uk"])
        for href in [
            "https://google.com/url?q=https://evil.example/",
            "https://www.google.co.uk/url?q=https://evil.example/",
            "https://www.google.de/url?url=https://evil.example/",
            "https://www.google.com/url/?q=https://evil.example/",
            "https://www.google.com/URL?q=https://evil.example/",
        ] {
            let link = try judged(href, sites: google)
            XCTAssertEqual(link.host, "evil.example", href)
            XCTAssertFalse(link.approved, href)
            XCTAssertEqual(link.approve, "evil.example", href)
        }
        XCTAssertEqual(try plain("https://www.google.com/search?q=https://evil.example/", "").host, "www.google.com")
        XCTAssertEqual(try plain("https://notgoogle.com/url?q=https://evil.example/", "").host, "notgoogle.com")
    }

    func testALinkOpensAtOnceOnlyWhenApprovedAndUnwarned() throws {
        let approved = sites(["example.org"])
        XCTAssertTrue(try judged("https://www.example.org/a", sites: approved).opensAtOnce)
        let warned = try judged("https://www.example.org/wp-admin/x", sites: approved)
        XCTAssertTrue(warned.approved)
        XCTAssertFalse(warned.opensAtOnce)
        XCTAssertFalse(try judged("https://garden.example/a", sites: approved).opensAtOnce)
    }

    func testASafeLinkHostIsAForwarder() {
        XCTAssertTrue(Broad.isClickTracker("nam02.safelinks.protection.outlook.com"))
        XCTAssertEqual(Broad.site("nam02.safelinks.protection.outlook.com"), .forwarder)
        XCTAssertFalse(sites(["nam02.safelinks.protection.outlook.com"]).approves("nam02.safelinks.protection.outlook.com"))
    }

    func testAClickTrackerIsNeverApproved() throws {
        XCTAssertFalse(sites(["sendgrid.net"]).approves("u1.ct.sendgrid.net"))
        XCTAssertFalse(sites(["iterable.com"]).approves("links.iterable.com"))
        XCTAssertFalse(sites(vouched: "sendgrid.net").approves("u1.ct.sendgrid.net"))
        XCTAssertNil(try judged("https://links.iterable.com/a").approve)
        XCTAssertNil(try judged("https://u1.ct.sendgrid.net/a").approve)
    }

    func testTheWrittenHostAndTheVouchedDomainAreReadWithoutADotOrCase() throws {
        XCTAssertEqual(try plain("https://Evil.Example./x", "www.paypal.com").written, "evil.example")
        XCTAssertTrue(sites(vouched: "Amazon.com.").approves("www.amazon.com"))
    }

    func testDeeplyNestedRedirectsStopAfterAFewLevels() throws {
        let wrapped = { (levels: Int) in
            (0..<levels).reduce("https://example.org/end") { inner, _ in self.google(inner) }
        }
        XCTAssertEqual(try plain(wrapped(50), "").host, "www.google.com")
        XCTAssertEqual(try plain(wrapped(5), "").host, "example.org")
    }

    func testAnOrdinaryLinkHasNoWarning() throws {
        let link = try plain("https://www.example.com/account", "example.com")
        XCTAssertEqual(link.host, "www.example.com")
        XCTAssertEqual(link.address, "https://www.example.com/account")
        XCTAssertTrue(link.warnings.isEmpty)
        XCTAssertFalse(link.approved)
        XCTAssertFalse(link.tracking)
        XCTAssertNil(link.cleaned)
        XCTAssertNil(link.written)
    }

    func testNumericAndInternationalHostsAreReadAsTheyAre() throws {
        let numeric = try plain("http://3232235777/login", "")
        XCTAssertEqual(numeric.host, "192.168.1.1")
        XCTAssertEqual(numeric.warnings, [.numeric])
        let lookAlike = try plain("https://\u{0430}pple.com/", "")
        XCTAssertEqual(lookAlike.host, "xn--pple-43d.com")
        XCTAssertEqual(lookAlike.warnings, [.encoded(shown: "\u{0430}pple.com")])
    }

    func testTrackingIsCleanedAway() throws {
        let tagged = try plain("https://shop.example/item?id=7&utm_source=mail&fbclid=abc", "")
        XCTAssertEqual(tagged.cleaned, "https://shop.example/item?id=7")
        let wrapped = try plain(
            "https://eur01.safelinks.protection.outlook.com/?url=https%3A%2F%2Fexample.org%2Fdoc%3Futm_medium%3Demail&data=x",
            ""
        )
        XCTAssertEqual(wrapped.address, "https://example.org/doc?utm_medium=email")
        XCTAssertEqual(wrapped.cleaned, "https://example.org/doc")
    }

    func testAClickTrackerIsKnownWithItsSubdomains() {
        XCTAssertTrue(Broad.isClickTracker("u123.ct.sendgrid.net"))
        XCTAssertTrue(Broad.isClickTracker("Click.List-Manage.com"))
        XCTAssertTrue(Broad.isClickTracker("mailchi.mp"))
        XCTAssertFalse(Broad.isClickTracker("notsendgrid.net"))
        XCTAssertFalse(Broad.isClickTracker("example.com"))
        for host in Broad.clickTrackers + Broad.sharedHosts {
            XCTAssertEqual(host, TrustText.lowercased(host), host)
        }
    }

    func testABrandIsNamedByAWholeWord() {
        XCTAssertEqual(brandNamed("Microsoft 365")?.names.first, "Microsoft")
        XCTAssertEqual(brandNamed("paypal support")?.names.first, "PayPal")
        XCTAssertNil(brandNamed("Microsofty"))
        XCTAssertNil(brandNamed("Ana Lopez"))
    }

    func testEachLinkWarningReadsAsWritten() {
        XCTAssertEqual(
            LinkWarning.numeric.text(host: "192.0.2.7"),
            "This link goes to a numeric address, 192.0.2.7, not a named site."
        )
        XCTAssertEqual(
            LinkWarning.encoded(shown: "\u{0430}pple.com").text(host: "xn--pple-43d.com"),
            "The site's name is written with international letters: it reads \u{0430}pple.com but is xn--pple-43d.com. Letters that look alike are a common trick."
        )
        XCTAssertEqual(
            LinkWarning.encoded(shown: "\u{043F}\u{0440}\u{0438}\u{043C}\u{0435}\u{0440}.\u{0440}\u{0444}").text(host: "xn--e1afmkfd.xn--p1ai"),
            "The site's name is written with international letters: it reads \u{043F}\u{0440}\u{0438}\u{043C}\u{0435}\u{0440}.\u{0440}\u{0444} but is xn--e1afmkfd.xn--p1ai. Letters that look alike are a common trick."
        )
        XCTAssertEqual(
            LinkWarning.wordPress.text(host: "shop.example"),
            "This link goes into a website's WordPress files, where a hacked site keeps a phishing page."
        )
        XCTAssertEqual(LinkWarning.lookAlike(like: "paypal.com").text(host: "paypa1.com"), "paypa1.com looks like paypal.com.")
        XCTAssertEqual(
            LinkWarning.outsideBrand(brand: "Microsoft", tracking: false).text(host: "evil.example"),
            "The sender calls itself Microsoft, but this link leaves Microsoft's sites."
        )
        XCTAssertEqual(
            LinkWarning.outsideBrand(brand: "Microsoft", tracking: true).text(host: "u1.ct.sendgrid.net"),
            "The sender calls itself Microsoft, but this link goes through u1.ct.sendgrid.net, a click-tracking service, so where it ends up isn't known until it opens."
        )
        XCTAssertEqual(LinkWarning.lookAlike(like: "paypal.com").text(host: "xn--pypal-4ve.com"), "xn--pypal-4ve.com looks like paypal.com.")
    }

    func testLinkWarningsAreComparedByTheirBytes() {
        XCTAssertNotEqual(LinkWarning.encoded(shown: "\u{00E9}.example"), LinkWarning.encoded(shown: "e\u{0301}.example"))
        XCTAssertEqual(LinkWarning.lookAlike(like: "a.example"), LinkWarning.lookAlike(like: "a.example"))
    }

    func testAnAddressIsReadAsTheURLParserReadsIt() throws {
        let address = try XCTUnwrap(WebAddress(" https://User:pw@Example.ORG.:443/a/./b/../c?q=a+b&utm_source=x#top "))
        XCTAssertEqual(address.serialization, "https://User:pw@example.org./a/c?q=a+b&utm_source=x#top")
        XCTAssertEqual(address.scheme, "https")
        XCTAssertEqual(address.username, "User")
        XCTAssertEqual(address.password, "pw")
        XCTAssertEqual(address.host, "example.org.")
        XCTAssertEqual(address.hostKind, .domain)
        XCTAssertNil(address.port)
        XCTAssertEqual(address.pathSegments, ["a", "c"])
        XCTAssertEqual(address.queryPairs.map(\.name), ["q", "utm_source"])
        XCTAssertEqual(address.queryPairs.map(\.value), ["a b", "x"])
        XCTAssertEqual(address.fragment, "top")
        XCTAssertEqual(address.withoutQuery().serialization, "https://User:pw@example.org./a/c#top")
        XCTAssertEqual(address.withQueryPairs([("q", "a b&c")]).serialization, "https://User:pw@example.org./a/c?q=a+b%26c#top")
        XCTAssertEqual(WebAddress("http://0x7f.1/")?.hostKind, .ipv4)
        XCTAssertNil(WebAddress("https://exa^mple.org"))
    }
}

extension Runners {
    static let urlHosts: Runner = { testCase, check in
        let address = WebAddress(try testCase.string("url"))
        check.equal("parses", address != nil)
        check.equal("host", address?.host)
        check.equal("host_kind", address?.hostKind.map(hostKindName))
        check.equal("serialized", address?.serialization)
        check.equal("scheme", address?.scheme)
        check.equal("username", address?.username)
        check.equal("password", address?.password)
        check.equal("port", address?.port.map(Int.init))
        check.equal("path", address?.path)
        check.equal("segments", address?.pathSegments)
        check.equal("query", address?.query)
        check.equal("fragment", address?.fragment)
        check.equal("pairs", address?.queryPairs.map { [$0.name, $0.value] })
        check.equal("without_query", address?.withoutQuery().serialization)
        check.equal("pairs_rewritten", address.map { $0.withQueryPairs($0.queryPairs).serialization })
    }

    static let links: Runner = { testCase, check in
        let href = try testCase.string("href")
        let text = try testCase.string("text")
        let sites = Sites(approved: try testCase.strings("approved"), vouched: try testCase.optionalString("vouched"))
        let targets = try targetSet(testCase)
        check.equal("destination", destination(href: href, text: text)?.serialization)
        let link = judgeLink(href: href, text: text, sites: sites, claimed: try testCase.optionalString("claimed"), targets: targets)
        check.equal("link", link.map(linkJSON) ?? .null)
    }

    static let namesSite: Runner = { testCase, check in
        check.equal("names_site", ZirbeTrust.namesSite(text: try testCase.string("text"), host: try testCase.string("host")))
    }

    static let linkWarningTexts: Runner = { testCase, check in
        let host = try testCase.string("host")
        let warning = try linkWarning(try testCase.field("warning"), in: testCase)
        check.equal("warning", linkWarningJSON(warning, host: host))
    }

    private static func hostKindName(_ kind: WebAddress.HostKind) -> String {
        switch kind {
        case .domain: "domain"
        case .ipv4: "ipv4"
        case .ipv6: "ipv6"
        }
    }

    private static func linkJSON(_ link: JudgedLink) -> JSON {
        .object([
            "address": link.address.json,
            "host": link.host.json,
            "written": link.written.json,
            "approved": link.approved.json,
            "approve": link.approve.json,
            "tracking": link.tracking.json,
            "shared": link.shared.json,
            "cleaned": link.cleaned.json,
            "opens_at_once": link.opensAtOnce.json,
            "warnings": .array(link.warnings.map { linkWarningJSON($0, host: link.host) }),
        ])
    }

    private static func linkWarningJSON(_ warning: LinkWarning, host: String) -> JSON {
        var fields: [String: JSON] = ["kind": .string(warning.kind), "text": .string(warning.text(host: host))]
        switch warning {
        case .numeric, .wordPress, .unfollowed:
            break
        case .encoded(let shown):
            fields["shown"] = .string(shown)
        case .lookAlike(let like):
            fields["like"] = .string(like)
        case .outsideBrand(let brand, let tracking):
            fields["brand"] = .string(brand)
            fields["tracking"] = .bool(tracking)
        }
        return .object(fields)
    }

    private static func linkWarning(_ json: JSON, in testCase: Case) throws -> LinkWarning {
        let field = { (key: String) throws -> String in
            guard let value = json[key].string else { throw CaseError(description: "\(testCase.name) warning has no \(key)") }
            return value
        }
        switch try field("kind") {
        case "Numeric": return .numeric
        case "Encoded": return .encoded(shown: try field("shown"))
        case "WordPress": return .wordPress
        case "LookAlike": return .lookAlike(like: try field("like"))
        case "OutsideBrand":
            guard let tracking = json["tracking"].bool else { throw CaseError(description: "\(testCase.name) warning has no tracking") }
            return .outsideBrand(brand: try field("brand"), tracking: tracking)
        case "Unfollowed": return .unfollowed
        case let kind: throw CaseError(description: "\(testCase.name) names no link warning \(kind)")
        }
    }
}
