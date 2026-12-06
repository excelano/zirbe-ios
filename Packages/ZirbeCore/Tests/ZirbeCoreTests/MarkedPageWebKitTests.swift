// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

#if canImport(UIKit)

import XCTest
import SwiftUI
import UIKit
import WebKit
import KlartextUI
import ZirbeTrust
@testable import ZirbeCore

@MainActor
final class MarkedPageWebKitTests: XCTestCase {
    private let red = "rgb(198, 40, 40)"
    private var window: UIWindow?

    override func tearDown() async throws {
        window?.isHidden = true
        window = nil
    }

    private func marks(asAddresses: Bool = false) -> LinkMarks {
        LinkMarks(
            sites: Sites(approved: ["riverside-library.example", "docs.google.com"], vouched: nil),
            claimed: nil,
            targets: Targets([]),
            asAddresses: asAddresses
        )
    }

    private func shown(_ marks: LinkMarks) async throws -> WKWebView {
        guard case .page(let html) = PageMarks.page(DemoData.markedLinksPage, marks: marks) else {
            throw XCTSkip("the fixture was refused")
        }
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 430, height: 900))
        window.rootViewController = UIHostingController(rootView: EmailHTMLView(content: EmailContent(html: html)))
        window.isHidden = false
        self.window = window
        var found: WKWebView?
        for _ in 0..<200 where found == nil {
            found = webView(in: window)
            if found == nil { try await Task.sleep(for: .milliseconds(25)) }
        }
        let webView = try XCTUnwrap(found, "no web view")
        for _ in 0..<200 {
            let ready = try? await webView.evaluateJavaScript(
                "document.readyState === 'complete' && document.getElementById('end') !== null",
                in: nil, contentWorld: .defaultClient
            ) as? Bool
            if ready == true { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        try await Task.sleep(for: .milliseconds(300))
        return webView
    }

    private func webView(in view: UIView) -> WKWebView? {
        if let web = view as? WKWebView { return web }
        return view.subviews.lazy.compactMap { self.webView(in: $0) }.first
    }

    private func string(_ webView: WKWebView, _ script: String) async throws -> String {
        try await webView.callAsyncJavaScript(Self.helpers + script, contentWorld: .defaultClient) as? String ?? ""
    }

    private static let helpers = """
        const role = (element) => {
          if (!element) return null;
          for (const attribute of element.attributes) {
            if (/^data-klartext-[0-9a-f]{16}$/.test(attribute.name)) return attribute.value;
          }
          return null;
        };
        const byID = (id) => document.getElementById(id);
        const style = (id) => getComputedStyle(byID(id));
        const after = (id) => role(byID(id).nextElementSibling) === 'host' ? byID(id).nextElementSibling : null;
        const roles = (wanted) => [...document.querySelectorAll('*')].filter((element) => role(element) === wanted).length;

        """

    func testEachKindOfLinkIsDrawnAsItsMarkSays() async throws {
        let page = try await shown(marks())

        let approvedColour = try await string(page, "return style('approved').color")
        XCTAssertEqual(approvedColour, "rgb(11, 87, 208)", "an approved link keeps the sender's style")
        let approvedHost = try await string(page, "return String(after('approved') !== null)")
        XCTAssertEqual(approvedHost, "false")
        let approvedLine = try await string(page, "return byID('approved-line').innerText")
        XCTAssertEqual(approvedLine, "Approved site: Renew your card")

        for (id, line) in [
            ("unapproved", "Unapproved site: View your statement (quillmoor.example)"),
            ("named", "Text naming another site: www.cedar-bank.example"),
            ("shared", "Shared host: Request a refund (docs.google.com)"),
            ("hidden", "Text styled to hide: Hidden (quillmoor.example)"),
        ] {
            let colour = try await string(page, "return style('\(id)').color")
            XCTAssertEqual(colour, red, id)
            let fill = try await string(page, "return style('\(id)').webkitTextFillColor")
            XCTAssertEqual(fill, red, id)
            let weight = try await string(page, "return style('\(id)').fontWeight")
            XCTAssertEqual(weight, "700", id)
            let shownLine = try await string(page, "return byID('\(id)-line').innerText")
            XCTAssertEqual(shownLine, line, id)
        }

        let namedHost = try await string(page, "return String(after('named') !== null)")
        XCTAssertEqual(namedHost, "false", "text that is the address it opens needs no host after it")
        let hostColour = try await string(page, "return getComputedStyle(after('hidden')).color")
        XCTAssertEqual(hostColour, red)
        let hostSize = try await string(page, "return getComputedStyle(after('hidden')).fontSize")
        XCTAssertGreaterThanOrEqual(Double(hostSize.replacingOccurrences(of: "px", with: "")) ?? 0, 15, hostSize)

        let locks = try await string(page, "return String(roles('lock'))")
        XCTAssertEqual(locks, "1", "one lock badge, on the image-only link")
        let imageHost = try await string(page, "return String(after('image') !== null)")
        XCTAssertEqual(imageHost, "false", "an image-only link gets the badge in place of its host")
        let badge = try await string(page, """
            const lock = [...document.querySelectorAll('*')].find((element) => role(element) === 'lock');
            const image = byID('picture').getBoundingClientRect();
            const placed = lock.getBoundingClientRect();
            const shown = getComputedStyle(lock);
            return [placed.x - image.x, placed.y - image.y, placed.width, placed.height].map(Math.round).join(',')
              + ' ' + shown.display + ' ' + shown.visibility + ' ' + shown.opacity + ' ' + shown.backgroundColor;
            """)
        XCTAssertEqual(badge, "0,0,20,20 block visible 1 rgb(255, 214, 0)", "the badge sits over the image's top left corner")
    }

    func testLinksShownAsTheirAddressesKeepTheirMarks() async throws {
        let page = try await shown(marks(asAddresses: true))
        let approved = try await string(page, "return byID('approved').innerText")
        XCTAssertEqual(approved, "riverside-library.example/renew")
        let approvedColour = try await string(page, "return style('approved').color")
        XCTAssertEqual(approvedColour, "rgb(11, 87, 208)")
        let unapproved = try await string(page, "return byID('unapproved').innerText")
        XCTAssertEqual(unapproved, "quillmoor.example/statement")
        let unapprovedColour = try await string(page, "return style('unapproved').color")
        XCTAssertEqual(unapprovedColour, red)
        let locks = try await string(page, "return String(roles('lock'))")
        XCTAssertEqual(locks, "1", "an image-only link keeps its image and badge")
    }
}

#endif
