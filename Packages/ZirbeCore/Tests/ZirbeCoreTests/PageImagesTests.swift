// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import XCTest
@testable import ZirbeCore

final class PageImagesTests: XCTestCase {
    func testEveryImageSourceIsFoundOnceAsWritten() {
        let html = """
            <p><img src="cid:logo@shop.example" alt=x><IMG width=2 SRC='data:image/png;base64,AAAA'>
            <img data-src="https://lazy.example/a.png" src = " https://remote.example/a.png ">
            <img alt="no source"><img src=cid:bare@shop.example><img src="cid:logo@shop.example">
            <video src="cid:clip@shop.example"></video>
            """
        XCTAssertEqual(PageImages.sources(in: html), [
            "cid:logo@shop.example",
            "data:image/png;base64,AAAA",
            "https://remote.example/a.png",
            "cid:bare@shop.example",
        ])
    }

    func testASourceIsReadWithItsEntitiesDecoded() {
        let html = #"<img src="cid:a&amp;b@shop.example"><img src='cid:c&#38;d&#x26;e@shop.example'><img src="cid:f&lt;g&quot;&apos;h">"#
        XCTAssertEqual(PageImages.sources(in: html), ["cid:a&b@shop.example", "cid:c&d&e@shop.example", "cid:f<g\"'h"])
        let held = [InlineImage(contentID: "<a&b@shop.example>", mimeType: "image/png", data: Data([7]))]
        XCTAssertEqual(PageImages.data(for: PageImages.sources(in: html)[0], inlineImages: held), Data([7]))
    }

    func testAnImageTheMessageHoldsGivesItsBytes() {
        let held = [InlineImage(contentID: "<Logo@Shop.example>", mimeType: "image/png", data: Data([1, 2, 3]))]
        XCTAssertEqual(PageImages.data(for: "cid:logo@shop.example", inlineImages: held), Data([1, 2, 3]))
        XCTAssertEqual(PageImages.data(for: "CID:%3Clogo@shop.example%3E", inlineImages: held), Data([1, 2, 3]))
        XCTAssertNil(PageImages.data(for: "cid:other@shop.example", inlineImages: held))
        XCTAssertEqual(PageImages.data(for: "data:image/png;base64,AQ ID\nBA==", inlineImages: []), Data([1, 2, 3, 4]))
        XCTAssertEqual(PageImages.data(for: "DATA:image/png;BASE64,AQID%42A==", inlineImages: []), Data([1, 2, 3, 4]))
        XCTAssertEqual(PageImages.data(for: "data:image/svg+xml,%3Csvg%3E", inlineImages: []), Data("<svg>".utf8))
        XCTAssertNil(PageImages.data(for: "data:image/png;base64", inlineImages: []))
    }

    func testARemoteImageIsNeverFetched() {
        XCTAssertNil(PageImages.data(for: "https://remote.example/a.png", inlineImages: []))
        XCTAssertNil(PageImages.data(for: "//remote.example/a.png", inlineImages: []))
    }
}
