// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import SwiftUI
import UIKit
import WebKit
import ZirbeCore

struct PageCodeReader: UIViewRepresentable {
    let active: Bool
    let onCodes: ([String]) -> Void

    func makeUIView(context: Context) -> Probe {
        Probe()
    }

    func updateUIView(_ probe: Probe, context: Context) {
        probe.onCodes = onCodes
        probe.active = active
    }

    final class Probe: UIView {
        var onCodes: (([String]) -> Void)?
        var active = false {
            didSet {
                guard active != oldValue else { return }
                if active {
                    read()
                } else {
                    reading?.cancel()
                    onCodes?([])
                }
            }
        }

        private weak var webView: WKWebView?
        private var loading: NSKeyValueObservation?
        private var reading: Task<Void, Never>?

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
        }

        required init?(coder: NSCoder) {
            nil
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            attach(tries: 20)
        }

        private func attach(tries: Int) {
            guard webView == nil, window != nil else { return }
            guard let found = nearestWebView() else {
                if tries > 0 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.attach(tries: tries - 1) }
                }
                return
            }
            webView = found
            loading = found.observe(\.isLoading, options: [.new]) { [weak self] _, change in
                guard change.newValue == false else { return }
                DispatchQueue.main.async { self?.read() }
            }
            read()
        }

        private func nearestWebView() -> WKWebView? {
            var ancestor = superview
            while let view = ancestor {
                if let found = Self.webView(in: view) { return found }
                ancestor = view.superview
            }
            return nil
        }

        private static func webView(in view: UIView) -> WKWebView? {
            if let web = view as? WKWebView { return web }
            return view.subviews.lazy.compactMap { webView(in: $0) }.first
        }

        private func read() {
            reading?.cancel()
            guard active, let webView, !webView.isLoading, webView.url != nil else { return }
            reading = Task { @MainActor [weak self, weak webView] in
                guard let webView, let pdf = try? await webView.pdf() else { return }
                let links = await QRReader.links(inPage: pdf)
                guard !Task.isCancelled, let self, self.active else { return }
                self.onCodes?(links)
            }
        }
    }
}
