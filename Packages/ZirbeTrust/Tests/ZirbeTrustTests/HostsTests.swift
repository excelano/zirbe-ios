// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import XCTest
@testable import ZirbeTrust

extension Runners {
    static let hosts: Runner = { testCase, check in
        let host = try testCase.string("host")
        check.equal("registrable", Hosts.registrable(host))
        check.equal("is_public_suffix", Hosts.isPublicSuffix(host))
        check.equal("shown_host", Hosts.shown(host))
        check.equal("host_of", Hosts.hostOf(host))
        check.equal("address_domain", Hosts.addressDomain(host))
        check.equal("unicode", Hosts.unicode(host))
        check.equal("mixed_script", mixedScript(host))
        check.equal("invisible", TrustText.invisible(host))
        check.equal("too_broad_sender", Broad.sender(host)?.key)
        check.equal("too_broad_site", Broad.site(host)?.key)
        switch Broad.approvableSite(host) {
        case .success(let site):
            check.equal("approvable_site", site)
            check.equal("approvable_site_refused", String?.none)
        case .failure(let broad):
            check.equal("approvable_site", String?.none)
            check.equal("approvable_site_refused", broad.key)
        }
        check.equal("is_shared_host", Broad.isSharedHost(host))
        check.equal("is_click_tracker", Broad.isClickTracker(host))
    }

    static let siteMatches: Runner = { testCase, check in
        let matches = Broad.siteMatches(entry: try testCase.string("entry"), host: try testCase.string("host"))
        check.equal("matches", matches)
    }

    static let broadReasons: Runner = { testCase, check in
        let name = try testCase.string("broad")
        guard let broad = Broad.allCases.first(where: { $0.key == name }) else { throw CaseError(description: "\(testCase.name) names no Broad \(name)") }
        check.equal("reason", broad.reason)
    }
}

final class HostsTests: XCTestCase {
    func testASiteWithASharedHostUnderItIsTooBroad() {
        XCTAssertEqual(Broad.site("amazonaws.com"), .sharedPart)
        XCTAssertEqual(Broad.site("AmazonAWS.com."), .sharedPart)
        XCTAssertEqual(Broad.site("google.com"), .sharedPart)
        XCTAssertEqual(Broad.site("github.com"), .sharedPart)
        XCTAssertEqual(Broad.site("s3.amazonaws.com"), .sharedHost)
        XCTAssertEqual(Broad.site("docs.google.com"), .sharedHost)
        XCTAssertNil(Broad.site("example.com"))
        XCTAssertNil(Broad.site("www.google.com"))
        XCTAssertNil(Broad.site("notamazonaws.com"))
    }

    func testAnApprovableSiteIsTheDomainOrTheHostWhenPartOfTheDomainIsShared() {
        XCTAssertEqual(try? Broad.approvableSite("mail.example.com").get(), "example.com")
        XCTAssertEqual(try? Broad.approvableSite("www.google.com").get(), "www.google.com")
        XCTAssertEqual(try? Broad.approvableSite("Maps.Google.com.").get(), "maps.google.com")
        for (host, broad) in [
            ("google.com", Broad.sharedPart),
            ("sites.google.com", .sharedHost),
            ("bucket.s3.amazonaws.com", .sharedHost),
            ("co.uk", .publicSuffix),
        ] {
            guard case .failure(let refused) = Broad.approvableSite(host) else { return XCTFail(host) }
            XCTAssertEqual(refused, broad, host)
        }
    }

    func testAnAddressesDomainIsItsRegistrableDomainOrElseItsHost() {
        XCTAssertEqual(Hosts.addressDomain("Ana@Mail.Example.COM"), "example.com")
        XCTAssertEqual(Hosts.addressDomain("desk@xn--bcher-kva.de"), "xn--bcher-kva.de")
        XCTAssertEqual(Hosts.addressDomain("root@localhost."), "localhost")
    }

    func testALocalPartMixingAlphabetsWritesOutTheLettersOutsideItsMainOne() {
        XCTAssertEqual(Hosts.shownAddress("j\u{043E}e@example.com"), "j<U+043E>e@example.com")
        XCTAssertEqual(
            Hosts.shownAddress("\u{0438}v\u{0430}\u{043D}@example.com"),
            "\u{0438}<U+0076>\u{0430}\u{043D}@example.com"
        )
        XCTAssertEqual(
            Hosts.shownAddress("\u{0438}\u{0432}\u{0430}\u{043D}.2@example.com"),
            "\u{0438}\u{0432}\u{0430}\u{043D}.2@example.com"
        )
        XCTAssertEqual(Hosts.shownAddress("joe.smith@example.com"), "joe.smith@example.com")
        XCTAssertEqual(
            Hosts.shownAddress("\u{5C71}\u{7530}\u{305F}\u{308D}\u{3046}jo@example.com"),
            "\u{5C71}\u{7530}\u{305F}\u{308D}\u{3046}<U+006A><U+006F>@example.com"
        )
        XCTAssertEqual(Hosts.shownAddress("\u{5C71}\u{305F}\u{D55C}@example.com"), "\u{5C71}\u{305F}<U+D55C>@example.com")
    }

    func testAHostInOneScriptIsShownReadable() {
        XCTAssertEqual(Hosts.shown("xn--bcher-kva.de"), "bücher.de")
        XCTAssertEqual(Hosts.shown("example.com"), "example.com")
        XCTAssertEqual(Hosts.shown("xn--e1afmkfd.xn--p1ai"), "пример.рф")
    }

    func testAHostThatMixesScriptsIsShownEncoded() {
        XCTAssertEqual(Hosts.shown("xn--pple-43d.com"), "xn--pple-43d.com")
        XCTAssertEqual(Hosts.shownAddress("billing@xn--pple-43d.com"), "billing@xn--pple-43d.com")
        XCTAssertEqual(Hosts.shownAddress("anna@xn--bcher-kva.de"), "anna@bücher.de")
    }

    func testAnAddressMadeOfNumbersHasNoRegistrableDomain() {
        for host in ["192.0.2.7", "192.0.2.7.", "[2001:db8::1]", "2001:db8::1", "::ffff:192.0.2.7", "2001:DB8::ABCD", "::", "1::"] {
            XCTAssertNil(Hosts.registrable(host), host)
        }
        for host in ["01.2.3.4", "256.1.1.1", "1.2.3", "1:2:3:4:5:6:7:8:9", "12345::1", "1:::2", "[1.2.3.4"] {
            XCTAssertFalse(Hosts.isNumeric(host), host)
        }
    }

    func testTheRegistrableDomainRespectsPrivateSuffixes() {
        XCTAssertEqual(Hosts.registrable("mail.example.co.uk"), "example.co.uk")
        XCTAssertEqual(Hosts.registrable("alice.github.io"), "alice.github.io")
        XCTAssertNil(Hosts.registrable("github.io"))
        XCTAssertTrue(Hosts.isPublicSuffix("com"))
        XCTAssertTrue(Hosts.isPublicSuffix("github.io"))
        XCTAssertFalse(Hosts.isPublicSuffix("example.com"))
    }

    func testALookAlikeInUnicodeIsShownEncoded() {
        XCTAssertEqual(Hosts.shown("\u{0430}pple.com"), "xn--pple-43d.com")
        XCTAssertEqual(Hosts.shown("b\u{00FC}cher.\u{0430}pple.de"), "xn--bcher-kva.xn--pple-43d.de")
        XCTAssertEqual(Hosts.shownAddress("x@\u{0430}pple.com"), "x@xn--pple-43d.com")
    }

    func testAnAddressShowsItsHiddenCharacters() {
        XCTAssertEqual(Hosts.shownAddress("d\u{200B}esk@xn--bcher-kva.example"), "d<U+200B>esk@bücher.example")
        XCTAssertEqual(Hosts.shownAddress("news.example"), "news.example")
        XCTAssertEqual(Hosts.shownAddress("xn--bcher-kva.de"), "bücher.de")
    }

    func testAHiddenCharacterInADomainIsShownAndKept() {
        for hidden: Unicode.Scalar in ["\u{00AD}", "\u{200B}", "\u{2060}", "\u{FEFF}", "\u{200E}"] {
            let host = "Pay\(hidden)Pal.com"
            let code = String(hidden.value, radix: 16, uppercase: true)
            let written = "pay<U+\(String(repeating: "0", count: 4 - code.count))\(code)>pal.com"
            XCTAssertEqual(Hosts.shownAddress("x@\(host)"), "x@\(written)")
            let judged = Hosts.registrable(host)
            XCTAssertNotEqual(judged, "paypal.com")
            XCTAssertEqual(judged, "pay\(hidden)pal.com")
            XCTAssertEqual(Hosts.addressDomain("x@mail.\(host)"), "pay\(hidden)pal.com")
        }
    }

    func testAnAddressSplitsAtItsLastAtSignEvenWhenAMarkFollowsIt() {
        XCTAssertEqual(Hosts.hostOf("a@b@Example.com"), "example.com")
        XCTAssertEqual(Hosts.hostOf("ana@\u{0301}example.com"), "\u{0301}example.com")
        XCTAssertEqual(Hosts.shownAddress("ana@\u{0301}example.com"), "ana@\u{0301}example.com")
    }

    func testAsciiFormsFollowUTS46() {
        XCTAssertEqual(Hosts.ascii("Bücher.DE"), "xn--bcher-kva.de")
        XCTAssertEqual(Hosts.ascii("ｅｘａｍｐｌｅ．ｃｏｍ"), "example.com")
        XCTAssertEqual(Hosts.ascii("faß.de"), "xn--fa-hia.de")
        XCTAssertEqual(Hosts.ascii("Pay\u{200B}Pal.com."), "pay\u{200B}pal.com")
        XCTAssertNil(Hosts.ascii("xn--example-.com"))
        XCTAssertNil(Hosts.ascii(""))
        XCTAssertEqual(Hosts.unicode("xn--bcher-kva.xn--p1ai"), "bücher.рф")
    }

    func testPunycodeEncodesAndDecodesALabel() {
        XCTAssertEqual(Punycode.encode(Array("bücher".unicodeScalars)), "bcher-kva")
        XCTAssertEqual(Punycode.encode(Array("пример".unicodeScalars)), "e1afmkfd")
        XCTAssertEqual(Punycode.decode(Array("bcher-kva".unicodeScalars), fromASCII: true).map(TrustText.string), "bücher")
        XCTAssertEqual(Punycode.decode(Array("Bcher-KVA".unicodeScalars), fromASCII: true).map(TrustText.string), "bücher")
        XCTAssertNil(Punycode.decode(Array("Bcher-KVA".unicodeScalars), fromASCII: false))
        XCTAssertNil(Punycode.decode(Array("-abc".unicodeScalars), fromASCII: true))
    }

    func testAPublicSuffixRuleUnderAWildcardShadowsItAsThePslCrateDoes() {
        XCTAssertEqual(Hosts.registrable("r.cloud.int.apple"), "cloud.int.apple")
        XCTAssertNil(Hosts.registrable("foo.cloud.int.apple"))
        XCTAssertNil(Hosts.registrable("x.r.cloud.int.apple"))
    }

    func testEveryPublicSuffixRuleInUnicodeIsAlsoFoundInAscii() {
        for rule in GeneratedPublicSuffixes.rules.split(separator: "\n") where !rule.allSatisfy(\.isASCII) {
            var name = String(rule)
            if name.hasPrefix("!") || name.hasPrefix("*.") { continue }
            name = Hosts.ascii(name) ?? ""
            XCTAssertTrue(Hosts.isPublicSuffix(name), "\(rule) as \(name)")
        }
    }
}

final class BroadTests: XCTestCase {
    func testADomainEntryCoveringManyUnrelatedSendersIsTooBroad() {
        XCTAssertEqual(Broad.sender("com"), .publicSuffix)
        XCTAssertEqual(Broad.sender("co.uk"), .publicSuffix)
        XCTAssertEqual(Broad.sender("github.io"), .publicSuffix)
        XCTAssertEqual(Broad.sender("gmail.com"), .freeMail)
    }

    func testAConsumerMailboxAtAnInternetProviderIsFreeMail() {
        for provider in ["att.net", "comcast.net", "verizon.net", "sbcglobal.net", "bellsouth.net", "cox.net", "charter.net", "earthlink.net"] {
            XCTAssertEqual(Broad.sender(provider), .freeMail, provider)
        }
    }

    func testAnAddressOrAnOrdinaryDomainIsNotTooBroadAsASender() {
        XCTAssertNil(Broad.sender("ana@gmail.com"))
        XCTAssertNil(Broad.sender("example.com"))
    }

    func testOnlyAPublicSuffixIsTooBroadAsASite() {
        XCTAssertEqual(Broad.site("github.io"), .publicSuffix)
        XCTAssertNil(Broad.site("alice.github.io"))
        XCTAssertNil(Broad.site("gmail.com"))
    }

    func testAHostWhereAnyoneCanPublishIsShared() {
        for host in ["docs.google.com", "drive.google.com", "forms.office.com", "s3.amazonaws.com", "bit.ly", "t.co", "tinyurl.com", "dl.dropboxusercontent.com"] {
            XCTAssertTrue(Broad.isSharedHost(host), host)
            XCTAssertEqual(Broad.site(host), .sharedHost, host)
        }
        XCTAssertTrue(Broad.isSharedHost("Docs.Google.com"))
        XCTAssertTrue(Broad.isSharedHost("bucket.s3.amazonaws.com"))
        XCTAssertTrue(Broad.isSharedHost("docs.google.com."))
        XCTAssertFalse(Broad.isSharedHost("www.google.com"))
        XCTAssertFalse(Broad.isSharedHost("example.com"))
    }

    func testASharedHostThatIsAlsoAPublicSuffixIsRefusedAsShared() {
        XCTAssertEqual(Broad.site("s3.amazonaws.com"), .sharedHost)
    }

    func testAClickTrackerIsRefusedAsAForwarder() {
        XCTAssertEqual(Broad.site("sendgrid.net"), .forwarder)
        XCTAssertEqual(Broad.site("links.iterable.com"), .forwarder)
        XCTAssertEqual(Broad.forwarder.reason, "It forwards to other sites, so approving it would approve them all.")
    }

    func testEachRefusalHasAReasonOfItsOwn() {
        let reasons = Broad.allCases.map(\.reason)
        XCTAssertEqual(Set(reasons).count, Broad.allCases.count)
        XCTAssertFalse(reasons.contains(where: \.isEmpty))
    }

    func testAClickTrackerIsKnownWithItsSubdomains() {
        XCTAssertTrue(Broad.isClickTracker("u123.ct.sendgrid.net"))
        XCTAssertTrue(Broad.isClickTracker("Click.List-Manage.com"))
        XCTAssertTrue(Broad.isClickTracker("mailchi.mp"))
        XCTAssertFalse(Broad.isClickTracker("notsendgrid.net"))
        XCTAssertFalse(Broad.isClickTracker("example.com"))
    }

    func testAnEntryMatchesItselfAndItsSubdomains() {
        XCTAssertTrue(Broad.siteMatches(entry: "example.com", host: "example.com"))
        XCTAssertTrue(Broad.siteMatches(entry: "example.com", host: "www.Example.com"))
        XCTAssertFalse(Broad.siteMatches(entry: "example.com", host: "badexample.com"))
        XCTAssertFalse(Broad.siteMatches(entry: "www.example.com", host: "example.com"))
    }

    func testAnEntryIsComparedScalarByScalar() {
        XCTAssertFalse(Broad.siteMatches(entry: "caf\u{00E9}.de", host: "cafe\u{0301}.de"))
        XCTAssertFalse(Broad.isSharedHost("x.bit.l\u{0079}\u{0301}"))
    }
}

final class BrandsTests: XCTestCase {
    func testAmazonOwnsItsStoresInOtherCountries() throws {
        let amazon = try XCTUnwrap(Brand.all.first { $0.names == ["Amazon"] })
        for store in ["amazon.es", "amazon.com.mx", "amazon.com.be", "amazon.in"] {
            XCTAssertTrue(amazon.domains.contains(store), store)
        }
    }

    func testEachBrandOwnsItsSisterDomains() {
        let owner = { (domain: String) in Brand.all.first { $0.domains.contains(domain) }?.names.first }
        XCTAssertEqual(owner("paypal.co.uk"), "PayPal")
        XCTAssertEqual(owner("paypal.de"), "PayPal")
        XCTAssertEqual(owner("adobesign.com"), "Adobe")
        XCTAssertEqual(owner("echosign.com"), "Adobe")
        XCTAssertEqual(owner("sharepointonline.com"), "Microsoft")
        XCTAssertEqual(owner("dhl.de"), "DHL")
    }

    func testNoBrandClaimsAFreeMailService() {
        for brand in Brand.all {
            for domain in brand.domains {
                XCTAssertFalse(Broad.isFreeMail(domain), domain)
            }
        }
    }

    func testABrandOwnsItsDomainsAndTheirSubdomainsOnly() throws {
        let paypal = try XCTUnwrap(Brand.all.first { $0.names == ["PayPal"] })
        XCTAssertTrue(paypal.owns("paypal.com"))
        XCTAssertTrue(paypal.owns("mail.paypal.co.uk"))
        XCTAssertFalse(paypal.owns("notpaypal.com"))
        XCTAssertFalse(paypal.owns("paypal.com.evil.example"))
        XCTAssertEqual(Brand.all.count, GeneratedTables.brands.split(separator: "\n").count)
        XCTAssertEqual(Brand.all.first { $0.names.contains("iCloud") }?.names, ["Apple", "iCloud"])
    }
}
