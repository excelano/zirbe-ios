// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import Foundation
import XCTest
@testable import ZirbeTrust

private func name(_ tracker: Tracker?) -> String? {
    switch tracker {
    case .size: "size"
    case .hidden: "hidden"
    case .host: "host"
    case .recipient: "recipient"
    case nil: nil
    }
}

extension Runners {
    static let trackersDeclared: Runner = { testCase, check in
        let tracker = declaredTracker(
            width: try testCase.optionalString("width"),
            height: try testCase.optionalString("height"),
            style: try testCase.optionalString("style"),
            hidden: try testCase.bool("hidden")
        )
        check.equal("tracker", name(tracker))
    }

    static let trackersByUrl: Runner = { testCase, check in
        let recipient = Recipient(try testCase.strings("addresses"))
        check.equal("tracker", name(tracker(url: try testCase.string("url"), recipient: recipient)))
    }
}

final class TrackersTests: XCTestCase {
    private let recipient = Recipient(["someone@example.com"])

    func testTheTrackerTablesAreRead() {
        XCTAssertTrue(trackerHosts.contains("list-manage.com"))
        XCTAssertEqual(trackerSizeProperties, ["width", "height", "max-width", "max-height"])
        XCTAssertEqual(trackerHiddenDeclarations.map(\.property), ["display", "visibility", "opacity"])
    }

    func testAListedHostCoversItsSubdomainsAndNotItsLookAlikes() {
        XCTAssertTrue(isTrackerHost("list-manage.com"))
        XCTAssertTrue(isTrackerHost("List-Manage.com."))
        XCTAssertTrue(isTrackerHost("mcusercontent.list-manage.com"))
        XCTAssertFalse(isTrackerHost("notlist-manage.com"))
        XCTAssertFalse(isTrackerHost("list-manage.com.example.com"))
    }

    func testTheRecipientIsNamedOnlyInAWebAddressAfterItsHost() {
        XCTAssertTrue(recipient.named(in: "https://example.com/o?e=someone@example.com"))
        XCTAssertTrue(recipient.named(in: " https://example.com/o#SOMEONE%40EXAMPLE.COM "))
        XCTAssertFalse(recipient.named(in: "ftp://example.com/o?e=someone@example.com"))
        XCTAssertFalse(recipient.named(in: "mailto:someone@example.com"))
        XCTAssertFalse(recipient.named(in: "https://someone@example.com/x.png"))
        XCTAssertFalse(Recipient([" ", ""]).named(in: "https://example.com/"))
    }

    func testTheRecipientIsNamedInBase64AtEveryAlignmentAndInEitherAlphabet() {
        for prefix in ["", "u", "id"] {
            let standard = Data("\(prefix)someone@example.com|campaign=42".utf8).base64EncodedString()
            let urlSafe = standard.replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            for encoded in [standard, urlSafe, String(urlSafe.prefix { $0 != "=" })] {
                XCTAssertEqual(tracker(url: "https://example.com/t/\(encoded).gif", recipient: recipient), .recipient, encoded)
            }
        }
    }

    func testTheBlockRulesAreAJSONArrayOfImageBlocks() throws {
        let rules = try XCTUnwrap(trackerBlockRules(recipient))
        let parsed = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(rules.utf8)) as? [[String: Any]])
        XCTAssertEqual(parsed.count, trackerHosts.count + 7)
        for rule in parsed {
            let trigger = try XCTUnwrap(rule["trigger"] as? [String: Any])
            XCTAssertEqual(trigger["resource-type"] as? [String], ["image"])
            XCTAssertEqual((rule["action"] as? [String: String])?["type"], "block")
            XCTAssertNotNil(trigger["url-filter"] as? String)
        }
    }

    func testAHostRuleMatchesTheHostAndItsSubdomainsOnly() throws {
        let filter = try XCTUnwrap(urlFilters(trackerBlockRules(Recipient([]))).first { $0.filter.contains("list-manage") }).filter
        XCTAssertEqual(filter, #"^https?://([^/@]*@)?([^/:@]+\.)?list-manage\.com\.*(:[0-9]+)?/"#)
        for url in [
            "https://list-manage.com/o.gif",
            "http://img.list-manage.com/o.gif",
            "https://a.b.list-manage.com:8443/o.gif",
            "https://list-manage.com./o.gif",
            "https://list-manage.com../o.gif",
            "https://user@list-manage.com/o.gif",
        ] {
            XCTAssertTrue(matches(filter, url, caseSensitive: false), url)
        }
        for url in [
            "https://notlist-manage.com/o.gif",
            "https://list-manage.com.example.com/o.gif",
            "https://list-manage.com@example.com/o.gif",
            "https://example.com/list-manage.com/o.gif",
            "https://example.com/?u=https://list-manage.com/o.gif",
        ] {
            XCTAssertFalse(matches(filter, url, caseSensitive: false), url)
        }
    }

    func testARecipientRuleMatchesTheAddressAfterTheHost() throws {
        let rules = urlFilters(trackerBlockRules(Recipient(["some.one+news@example.com"])))
        let plain = try XCTUnwrap(rules.first { $0.filter.hasSuffix("news@example\\.com") })
        XCTAssertEqual(plain.filter, #"^https?://[^/]+/.*some\.one\+news@example\.com"#)
        XCTAssertFalse(plain.caseSensitive)
        XCTAssertTrue(matches(plain.filter, "https://example.org/o?e=Some.One+News@Example.com", caseSensitive: false))
        XCTAssertFalse(matches(plain.filter, "https://example.org/o?e=someXone+news@example.com", caseSensitive: false))
        XCTAssertFalse(matches(plain.filter, "https://some.one+news@example.com/x.png", caseSensitive: false))
        let encoded = try XCTUnwrap(rules.first { $0.filter.hasSuffix("%40example\\.com") })
        XCTAssertEqual(encoded.filter, #"^https?://[^/]+/.*some\.one%2bnews%40example\.com"#)
        XCTAssertTrue(matches(encoded.filter, "https://example.org/o?e=some.one%2Bnews%40example.com", caseSensitive: false))
    }

    func testTheBase64RulesAreCaseSensitiveAndCoverThePercentEncodedAlphabet() throws {
        let address = "someone>x@example.com"
        let rules = urlFilters(trackerBlockRules(Recipient([address])))
        let base64 = rules.filter(\.caseSensitive)
        XCTAssertFalse(base64.isEmpty)
        let shifted = String(Data("x\(address)".utf8).base64EncodedString().dropFirst(2).prefix(27))
        XCTAssertTrue(shifted.contains("+"), shifted)
        for written in [shifted, shifted.replacingOccurrences(of: "+", with: "%2B"), shifted.replacingOccurrences(of: "+", with: "-")] {
            let url = "https://example.com/o?b=\(written)"
            XCTAssertTrue(base64.contains { matches($0.filter, url, caseSensitive: true) }, url)
        }
        let lowered = "https://example.com/o?b=\(shifted.lowercased())"
        XCTAssertFalse(base64.contains { matches($0.filter, lowered, caseSensitive: true) })
    }

    func testTheRulesCatchEveryFormOfTheAddressThePageCheckCatches() throws {
        let address = "someone>x@example.com"
        let rules = urlFilters(trackerBlockRules(from: [], recipient: Recipient([address])))
        var forms = [
            address,
            address.uppercased(),
            "someone%3Ex%40example.com",
            "f6e2c9740cd05eb034d9290727824883",
            "F6E2C9740CD05EB034D9290727824883",
            "5884e06e92f99bbf2d4bda35b51624f2981169fce4378cf07a4c3e9a5e6be2cf",
        ]
        for prefix in ["", "u", "id"] {
            let standard = Data("\(prefix)\(address)".utf8).base64EncodedString()
            let urlSafe = standard.replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            let encoded = standard.replacingOccurrences(of: "+", with: "%2B").replacingOccurrences(of: "/", with: "%2F")
            forms += [standard, urlSafe, encoded]
        }
        XCTAssertTrue(forms.contains { $0.contains("+") })
        for form in forms {
            let url = "https://example.org/o.gif?x=\(form)"
            XCTAssertTrue(rules.contains { matches($0.filter, url, caseSensitive: $0.caseSensitive) }, form)
            XCTAssertEqual(tracker(url: url, recipient: Recipient([address])), .recipient, form)
        }
    }

    func testAnAddressOutsideASCIIGivesOnlyItsEncodedForms() {
        let rules = urlFilters(trackerBlockRules(Recipient(["jürgen@example.com"])))
        XCTAssertTrue(rules.allSatisfy { $0.filter.unicodeScalars.allSatisfy(\.isASCII) })
        XCTAssertTrue(rules.contains { $0.filter.hasSuffix("j%c3%bcrgen%40example\\.com") })
    }

    func testAnAddressIsBlockedAsWebKitWritesItInAWebAddress() throws {
        let unicode = urlFilters(trackerBlockRules(Recipient(["jürgen@example.com"])))
        let encoded = try XCTUnwrap(unicode.first { $0.filter.hasSuffix("j%C3%BCrgen@example\\.com") })
        XCTAssertFalse(encoded.caseSensitive)
        XCTAssertTrue(matches(encoded.filter, "https://example.org/o?e=j%C3%BCrgen@example.com", caseSensitive: false))
        XCTAssertTrue(matches(encoded.filter, "https://example.org/j%C3%BCrgen@example.com/p.gif", caseSensitive: false))
        let quoted = urlFilters(trackerBlockRules(Recipient(["O'Brien@example.com"])))
        let query = try XCTUnwrap(quoted.first { $0.filter.hasSuffix("o%27brien@example\\.com") })
        XCTAssertTrue(matches(query.filter, "https://example.org/o?e=O%27Brien@example.com", caseSensitive: false))
        XCTAssertTrue(quoted.contains { $0.filter.hasSuffix("o'brien@example\\.com") })
        XCTAssertEqual(quoted.filter { $0.filter.hasSuffix("brien@example\\.com") }.count, 2)
    }

    func testTheRulesAreValidJSONWhateverTheAddressHolds() throws {
        let rules = try XCTUnwrap(trackerBlockRules(Recipient([#""quote\back"@example.com"#])))
        XCTAssertNotNil(try JSONSerialization.jsonObject(with: Data(rules.utf8)))
        XCTAssertTrue(urlFilters(rules).contains { $0.filter.hasSuffix(#""quote\\back"@example\.com"#) })
    }

    func testNoRulesGiveNoList() {
        XCTAssertNil(trackerBlockRules(from: [], recipient: Recipient([])))
        XCTAssertNotNil(trackerBlockRules(from: ["list-manage.com"], recipient: Recipient([])))
    }

    private func urlFilters(_ rules: String?) -> [(filter: String, caseSensitive: Bool)] {
        guard let rules, let parsed = try? JSONSerialization.jsonObject(with: Data(rules.utf8)) as? [[String: Any]] else { return [] }
        return parsed.compactMap { rule in
            guard let trigger = rule["trigger"] as? [String: Any], let filter = trigger["url-filter"] as? String else { return nil }
            return (filter, trigger["url-filter-is-case-sensitive"] as? Bool ?? false)
        }
    }

    private func matches(_ filter: String, _ url: String, caseSensitive: Bool) -> Bool {
        let options: NSRegularExpression.Options = caseSensitive ? [] : [.caseInsensitive]
        guard let regex = try? NSRegularExpression(pattern: filter, options: options) else { return false }
        return regex.firstMatch(in: url, range: NSRange(url.startIndex..., in: url)) != nil
    }
}

final class DigestTests: XCTestCase {
    private func hex(_ bytes: [UInt8]) -> String {
        bytes.map { String($0, radix: 16).count == 1 ? "0" + String($0, radix: 16) : String($0, radix: 16) }.joined()
    }

    func testMD5MatchesRFC1321() {
        let vectors = [
            ("", "d41d8cd98f00b204e9800998ecf8427e"),
            ("a", "0cc175b9c0f1b6a831c399e269772661"),
            ("abc", "900150983cd24fb0d6963f7d28e17f72"),
            ("message digest", "f96b697d7cb7938d525a2f31aaf161d0"),
            ("abcdefghijklmnopqrstuvwxyz", "c3fcd3d76192e4007dfb496cca67e13b"),
            ("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789", "d174ab98d277d9f5a5611c2c9f419d9f"),
            (String(repeating: "1234567890", count: 8), "57edf4a22be3c955ac49da2e2107b67a"),
        ]
        for (text, digest) in vectors {
            XCTAssertEqual(hex(Digest.md5(Array(text.utf8))), digest, text)
        }
    }

    func testSHA256MatchesFIPS180() {
        let vectors = [
            ("", "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"),
            ("abc", "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"),
            (
                "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq",
                "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1"
            ),
            (String(repeating: "a", count: 1_000_000), "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0"),
        ]
        for (text, digest) in vectors {
            XCTAssertEqual(hex(Digest.sha256(Array(text.utf8))), digest, String(text.prefix(60)))
        }
    }

    func testMessagesAtThePaddingBoundariesDigestCorrectly() {
        XCTAssertEqual(hex(Digest.md5(Array(String(repeating: "a", count: 55).utf8))), "ef1772b6dff9a122358552954ad0df65")
        XCTAssertEqual(hex(Digest.md5(Array(String(repeating: "a", count: 56).utf8))), "3b0c8ac703f828b04c6c197006d17218")
        XCTAssertEqual(hex(Digest.md5(Array(String(repeating: "a", count: 64).utf8))), "014842d480b571495a4a0363793f7367")
        XCTAssertEqual(
            hex(Digest.sha256(Array(String(repeating: "a", count: 55).utf8))),
            "9f4390f8d30c2dd92ec9f095b65e2b9ae9b0a925a5258e241c9f1e910f734318"
        )
        XCTAssertEqual(
            hex(Digest.sha256(Array(String(repeating: "a", count: 56).utf8))),
            "b35439a4ac6f0948b6d6f9e3c6af0f5f590ce20f1bde7090ef7970686ec6738a"
        )
        XCTAssertEqual(
            hex(Digest.sha256(Array(String(repeating: "a", count: 64).utf8))),
            "ffe054fe7ae0cb6dc65c3af9b61d5209f439851db43d0ba5997337df154668eb"
        )
    }
}
