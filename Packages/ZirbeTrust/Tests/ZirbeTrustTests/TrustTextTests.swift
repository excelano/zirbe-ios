// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import XCTest
@testable import ZirbeTrust

extension Runners {
    static let texts: Runner = { testCase, check in
        let text = try testCase.string("text")
        check.equal("lowercase", TrustText.lowercased(text))
        check.equal("skeleton", TrustText.skeleton(text))
        check.equal("single_script", AlphabetSet.isSingleScript(text))
        check.equal("scripts", AlphabetSet(text).names)
        check.equal("invisible", TrustText.invisible(text))
        check.equal("visible", TrustText.visible(text))
        let folded = Folded(text)
        check.equal("folded_by_shape", TrustText.string(folded.byShape))
        check.equal("folded_by_letter", TrustText.string(folded.byLetter))
        check.equal("brand_names_matched", Folded.brandNames.filter { folded.names($0.folded) }.map(\.name))
        check.equal("brand_named", brandNamed(text)?.names.first)
    }

    static let normalization: Runner = { testCase, check in
        let text = try testCase.string("text")
        check.equal("nfd", TrustText.nfd(text))
        check.equal("nfkc", TrustText.nfkc(text))
        check.equal("lowercase", TrustText.lowercased(text))
    }

    static let addresses: Runner = { testCase, check in
        let address = try testCase.string("address")
        let local = beforeLastAt(address)
        check.equal("local_single_script", AlphabetSet.isSingleScript(local ?? ""))
        check.equal("invisible", TrustText.invisible(address))
        check.equal("shown_address", Hosts.shownAddress(address))
        check.equal("address_domain", Hosts.addressDomain(address))
        check.equal("host_of", Hosts.hostOf(address))
        if let local {
            let shown = try testCase.string("shown_address")
            let expected = beforeLastAt(shown).map(JSON.string) ?? .string("no @ in \(shown)")
            check.equal("shown local part", TrustText.shownLocalPart(local), expected: expected)
        }
    }

    private static func beforeLastAt(_ text: String) -> String? {
        let scalars = text.unicodeScalars
        return scalars.lastIndex(of: "@").map { String(scalars[..<$0]) }
    }
}

final class TrustTextTests: XCTestCase {
    func testVisibleSpellsOutEachFormatCharacter() {
        XCTAssertEqual(TrustText.visible("A\u{200B}B"), "A<U+200B>B")
        XCTAssertEqual(TrustText.visible("\u{FEFF}x\u{E0041}"), "<U+FEFF>x<U+E0041>")
        XCTAssertEqual(TrustText.visible("Pay\u{202E}laP \u{2066}x\u{2069}"), "Pay<U+202E>laP <U+2066>x<U+2069>")
        XCTAssertEqual(TrustText.visible("Ana L\u{F3}pez"), "Ana L\u{F3}pez")
        XCTAssertTrue(TrustText.isFormat("\u{00AD}"))
        XCTAssertFalse(TrustText.isFormat("a"))
        XCTAssertTrue(TrustText.invisible("pay\u{2060}pal"))
        XCTAssertFalse(TrustText.invisible("paypal"))
    }

    func testWrittenOutSpellsOnlyTheScalarsItIsGiven() {
        XCTAssertEqual(TrustText.writtenOut("abc", hidden: { $0 == "b" }), "a<U+0062>c")
        XCTAssertEqual(TrustText.writtenOut("e\u{0301}", hidden: { $0 == "\u{0301}" }), "e<U+0301>")
    }

    func testALocalPartMixingAlphabetsWritesOutTheLettersOutsideItsMainOne() {
        XCTAssertEqual(TrustText.shownLocalPart("j\u{043E}e"), "j<U+043E>e")
        XCTAssertEqual(TrustText.shownLocalPart("\u{0438}v\u{0430}\u{043D}"), "\u{0438}<U+0076>\u{0430}\u{043D}")
        XCTAssertEqual(TrustText.shownLocalPart("\u{0438}\u{0432}\u{0430}\u{043D}.2"), "\u{0438}\u{0432}\u{0430}\u{043D}.2")
        XCTAssertEqual(TrustText.shownLocalPart("joe.smith"), "joe.smith")
        XCTAssertEqual(
            TrustText.shownLocalPart("\u{5C71}\u{7530}\u{305F}\u{308D}\u{3046}jo"),
            "\u{5C71}\u{7530}\u{305F}\u{308D}\u{3046}<U+006A><U+006F>"
        )
        XCTAssertEqual(TrustText.shownLocalPart("\u{5C71}\u{305F}\u{D55C}"), "\u{5C71}\u{305F}<U+D55C>")
        XCTAssertEqual(TrustText.shownLocalPart("a\u{200B}na"), "a<U+200B>na")
    }

    func testAlphabetsOfHanJoinTheirNeighbours() {
        XCTAssertTrue(AlphabetSet.isSingleScript("\u{5C71}\u{7530}\u{305F}\u{308D}\u{3046}"))
        XCTAssertTrue(AlphabetSet.isSingleScript("\u{97D3}\u{570B}\u{D55C}\u{AD6D}"))
        XCTAssertFalse(AlphabetSet.isSingleScript("\u{5C71}\u{305F}\u{D55C}"))
        XCTAssertFalse(AlphabetSet.isSingleScript("p\u{0430}ypal"))
        XCTAssertTrue(AlphabetSet.isSingleScript(""))
        XCTAssertTrue(AlphabetSet.isSingleScript("123-.@"))
        XCTAssertEqual(AlphabetSet("\u{5C71}\u{305F}").names, ["Jpan"])
        XCTAssertEqual(AlphabetSet("").names, ["All"])
        XCTAssertEqual(AlphabetSet.mainAlphabet("j\u{043E}e").names, ["Latn"])
        XCTAssertEqual(AlphabetSet.mainAlphabet("\u{0438}v\u{0430}\u{043D}").names, ["Cyrl"])
    }

    func testASkeletonFoldsLookAlikeLetters() {
        XCTAssertEqual(TrustText.skeleton("p\u{0430}yp\u{0430}l"), "paypal")
        XCTAssertEqual(TrustText.skeleton("pay\u{200B}pal"), "paypal")
        XCTAssertEqual(TrustText.skeleton("PayPaI"), "PayPal")
    }

    func testNormalizationAndLowercaseFollowTheDesktopsUnicode() {
        XCTAssertEqual(TrustText.nfd("\u{00E9}"), "e\u{0301}")
        XCTAssertEqual(TrustText.nfd("a\u{0301}\u{0328}"), "a\u{0328}\u{0301}")
        XCTAssertEqual(TrustText.nfkc("\u{FB01}"), "fi")
        XCTAssertEqual(TrustText.nfkc("e\u{0301}"), "\u{00E9}")
        XCTAssertEqual(TrustText.nfkc("\u{1100}\u{1161}\u{11A8}"), "\u{AC01}")
        XCTAssertEqual(TrustText.nfd("\u{AC01}"), "\u{1100}\u{1161}\u{11A8}")
        XCTAssertEqual(TrustText.nfkc("\u{0958}"), "\u{0915}\u{093C}")
        XCTAssertEqual(TrustText.nfd("\u{16D68}"), "\u{16D67}\u{16D67}")
        XCTAssertEqual(TrustText.nfkc("\u{16D67}\u{16D67}"), "\u{16D68}")
        XCTAssertEqual(TrustText.lowercased("\u{0130}"), "i\u{0307}")
        XCTAssertEqual(TrustText.lowercased("\u{039F}\u{0394}\u{039F}\u{03A3}"), "\u{03BF}\u{03B4}\u{03BF}\u{03C2}")
        XCTAssertEqual(TrustText.lowercased("\u{03A3}\u{0391}"), "\u{03C3}\u{03B1}")
        XCTAssertEqual(TrustText.lowercased("A\u{03A3}'B"), "a\u{03C3}'b")
    }

    func testRustsLettersAndSpacesComeFromTheTables() {
        XCTAssertTrue(TrustText.isAlphanumeric("a"))
        XCTAssertTrue(TrustText.isAlphanumeric("\u{0660}"))
        XCTAssertFalse(TrustText.isAlphanumeric("-"))
        XCTAssertTrue(TrustText.isWhitespace("\u{3000}"))
        XCTAssertFalse(TrustText.isWhitespace("\u{200B}"))
    }
}
