// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

#if canImport(UIKit)

import XCTest
import Network
import SwiftUI
import UIKit
import KlartextUI
@testable import ZirbeTrust

@MainActor
final class ImageTrackersWebKitTests: XCTestCase {
    private var window: UIWindow?

    override func tearDown() async throws {
        window?.isHidden = true
        window = nil
    }

    private final class ImageServer: @unchecked Sendable {
        private let listener: NWListener
        private let lock = NSLock()
        private var paths: [String] = []
        private var redirects: [String: String] = [:]
        private static let gif = Data(base64Encoded: "R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7")!

        init() throws {
            listener = try NWListener(using: .tcp, on: .any)
            listener.newConnectionHandler = { [weak self] connection in self?.serve(connection) }
            listener.start(queue: .global())
        }

        deinit { listener.cancel() }

        var requested: [String] {
            lock.withLock { paths.map { $0.split(separator: "?").first.map(String.init) ?? $0 }.sorted() }
        }

        func redirect(_ path: String, to target: String) {
            lock.withLock { redirects[path] = target }
        }

        func port() async throws -> UInt16 {
            for _ in 0..<100 {
                if let port = listener.port?.rawValue, port != 0 { return port }
                try await Task.sleep(for: .milliseconds(20))
            }
            throw CancellationError()
        }

        private func serve(_ connection: NWConnection) {
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, _, _ in
                let request = String(decoding: data ?? Data(), as: UTF8.self)
                let path = request.split(separator: " ").dropFirst().first.map(String.init) ?? ""
                let target = self?.lock.withLock { () -> String? in
                    self?.paths.append(path)
                    return self?.redirects[path]
                }
                let response: Data
                if let target {
                    response = Data("HTTP/1.1 302 Found\r\nLocation: \(target)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
                } else {
                    response = Data("HTTP/1.1 200 OK\r\nContent-Type: image/gif\r\nContent-Length: \(Self.gif.count)\r\nConnection: close\r\n\r\n".utf8) + Self.gif
                }
                connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
            }
        }
    }

    private func shown(_ html: String, policy: ImagePolicy, blockRules: String?, server: ImageServer) async throws -> Int? {
        var trackers: Int?
        let view = EmailHTMLView(
            content: EmailContent(html: html),
            images: { image in
                switch policy.verdict(tag: image.tag, parts: image.parts.map(\.attributes), sources: image.sources) {
                case .load: .load
                case .leave: .leave
                case .tracker: .tracker
                }
            },
            loadsAll: policy.all,
            blockRules: blockRules,
            onTrackers: { trackers = $0 }
        )
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 430, height: 900))
        window.rootViewController = UIHostingController(rootView: view)
        window.isHidden = false
        self.window = window
        for _ in 0..<300 where trackers == nil || !server.requested.contains("/plain.gif") {
            try await Task.sleep(for: .milliseconds(50))
        }
        try await Task.sleep(for: .seconds(2))
        return trackers
    }

    func testTheTrackerRulesCompileAndARedirectToTheRecipientIsNotFollowed() async throws {
        let server = try ImageServer()
        let port = try await server.port()
        let near = "http://127.0.0.1:\(port)"
        let recipient = Recipient(["sam@mail.example"])
        let html = """
            <p>Hello</p>
            <img src="\(near)/plain.gif" width="40" height="40">
            <img src="\(near)/hop" width="40" height="40">
            <img src="\(near)/coded" width="40" height="40">
            <img src="\(near)/pixel.gif" width="1" height="1">
            <img src="\(near)/named.gif?e=sam@mail.example" width="40" height="40">
            """
        server.redirect("/hop", to: near + "/open.gif?u=sam%40mail.example")
        server.redirect("/coded", to: near + "/seen.gif?b=" + Data("u=sam@mail.example".utf8).base64EncodedString())
        let rules = try XCTUnwrap(trackerBlockRules(recipient))
        let trackers = try await shown(html, policy: ImagePolicy(all: true, sites: [], recipient: recipient), blockRules: rules, server: server)
        XCTAssertEqual(server.requested, ["/coded", "/hop", "/plain.gif"])
        XCTAssertEqual(trackers, 2)
    }

    func testAPictureWithATinyOrHiddenSourceIsOneTrackerAndLoadsNothing() async throws {
        let server = try ImageServer()
        let port = try await server.port()
        let near = "http://127.0.0.1:\(port)"
        let html = """
            <img src="\(near)/plain.gif" width="40" height="40">
            <picture><source srcset="\(near)/o.gif?u=123" width="1" height="1"><img src="\(near)/hero.gif" width="600" height="300"></picture>
            <picture><source srcset="\(near)/h.gif" hidden><img src="\(near)/hero2.gif" width="600" height="300"></picture>
            """
        let trackers = try await shown(html, policy: ImagePolicy(all: true, sites: [], recipient: Recipient([])), blockRules: nil, server: server)
        XCTAssertEqual(server.requested, ["/plain.gif"])
        XCTAssertEqual(trackers, 2)
    }

    func testARedirectFromAnAllowedHostToATrackerHostIsNotFollowed() async throws {
        let server = try ImageServer()
        let port = try await server.port()
        let near = "http://127.0.0.1:\(port)"
        let html = """
            <img src="\(near)/plain.gif" width="40" height="40">
            <img src="\(near)/hop" width="40" height="40">
            <img src="\(near)/stay" width="40" height="40">
            """
        server.redirect("/hop", to: "http://localhost:\(port)/tracked.gif")
        server.redirect("/stay", to: near + "/kept.gif")
        let rules = try XCTUnwrap(trackerBlockRules(from: ["localhost"], recipient: Recipient([])))
        _ = try await shown(html, policy: ImagePolicy(all: true, sites: [], recipient: Recipient([])), blockRules: rules, server: server)
        XCTAssertEqual(server.requested, ["/hop", "/kept.gif", "/plain.gif", "/stay"])
    }
}

#endif
