// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import SwiftUI
import Synchronization
import ZirbeCore
import ZirbeTrust
import KlartextUI

struct MarkedEmailView: View {
    let messageID: String
    let email: WebViewBody
    let marks: LinkMarks
    let images: ImagePolicy
    let onLink: (EmailLink) -> Void
    let onRefused: () -> Void
    let onPageCodes: ([String]) -> Void
    let onImages: (SeenImages) -> Void

    @Environment(TrustCenter.self) private var trust
    @State private var page: String?
    @State private var codes: [ImageCodes]?
    @State private var loaded: EmailPage?
    @State private var loads = 0
    @State private var hosts = ImageHosts()
    @State private var seenImages: [[String]] = []
    @State private var trackers = 0
    @State private var imagesBlocked = false

    private struct PageRead: Equatable {
        let active: Bool
        let load: Int
    }

    var body: some View {
        ZStack {
            Color.white
            if let page {
                EmailHTMLView(
                    content: EmailContent(
                        html: page,
                        parts: email.inlineImages.map {
                            EmailPart(mimeType: $0.mimeType, contentID: $0.contentID, disposition: .inline, data: $0.data)
                        }
                    ),
                    images: decide,
                    loadsAll: images.all,
                    blockRules: trust.trackerBlockRules(for: images.recipient),
                    identity: messageID,
                    allowsTextSelection: false,
                    onLink: onLink,
                    onLoad: { page in
                        loaded = page
                        loads += 1
                    },
                    onText: onRefused,
                    onTrackers: { count in
                        seenImages = hosts.seen
                        trackers = count
                        onImages(SeenImages(images: seenImages, trackers: count, blocked: imagesBlocked))
                    },
                    onBlockRulesFailed: {
                        imagesBlocked = true
                        onImages(SeenImages(images: seenImages, trackers: trackers, blocked: true))
                    }
                )
            } else {
                ProgressView()
            }
        }
        .task(id: marks) {
            guard await show(codes ?? []), codes == nil else { return }
            let found = await QRReader.codes(in: email)
            guard !Task.isCancelled else { return }
            codes = found
            if !found.isEmpty {
                await show(found)
            }
        }
        .task(id: PageRead(active: allowing && codes != nil, load: loads)) {
            await readPageCodes()
        }
    }

    private func readPageCodes() async {
        guard allowing, let codes else {
            onPageCodes([])
            return
        }
        guard let pdf = try? await loaded?.pdf() else { return }
        let links = await QRReader.links(inPage: pdf)
        guard !Task.isCancelled else { return }
        let chipped = codes.flatMap(\.links)
        onPageCodes(links.filter { !chipped.contains($0) })
    }

    private var allowing: Bool {
        images.allows(images: seenImages)
    }

    private var decide: @Sendable (ImageElement) -> ImageDecision {
        let policy = images
        let hosts = hosts
        return { image in
            let verdict = policy.verdict(tag: image.tag, parts: image.parts.map(\.attributes), sources: image.sources)
            if verdict != .tracker, image.tag != "image" {
                hosts.record(image.sources)
            }
            return switch verdict {
            case .load: .load
            case .leave: .leave
            case .tracker: .tracker
            }
        }
    }

    @discardableResult
    private func show(_ codes: [ImageCodes]) async -> Bool {
        let html = email.html
        let marks = marks
        let marked = await Task.detached(priority: .userInitiated) { PageMarks.page(html, marks: marks, codes: codes) }.value
        guard !Task.isCancelled else { return false }
        switch marked {
        case .page(let html):
            page = html
            return true
        case .refused:
            onRefused()
            return false
        }
    }
}

struct SeenImages: Equatable {
    var images: [[String]] = []
    var trackers = 0
    var blocked = false

    var hosts: [String] {
        images.joined().reduce(into: []) { hosts, host in
            if !hosts.contains(host) {
                hosts.append(host)
            }
        }
    }
}

nonisolated final class ImageHosts: Sendable {
    private let images = Mutex<[[String]]>([])

    var seen: [[String]] {
        images.withLock { $0 }
    }

    func record(_ sources: [String]) {
        guard let hosts = ImagePolicy.webHosts(sources), !hosts.isEmpty else { return }
        images.withLock { images in
            if !images.contains(hosts) {
                images.append(hosts)
            }
        }
    }
}

struct TrackersLeftOut: View {
    let count: Int

    @State private var explaining = false

    var body: some View {
        if let text = trackersText(count) {
            Text(text)
                .font(.caption)
                .italic()
                .foregroundStyle(.secondary)
                .onTapGesture { explaining = true }
                .accessibilityAddTraits(.isButton)
                .accessibilityHint(trackersExplained)
                .popover(isPresented: $explaining) {
                    Text(trackersExplained)
                        .font(.footnote)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(width: 260)
                        .padding()
                        .presentationCompactAdaptation(.popover)
                }
        }
    }
}

struct ImagesBlocked: View {
    var body: some View {
        Text("Images can't load in this message.")
            .font(.caption)
            .italic()
            .foregroundStyle(.secondary)
    }
}

struct ImageOffersMenu: View {
    let offers: [ImageOffer]
    let onChoose: (ImageOffer) -> Void

    var body: some View {
        Menu {
            ForEach(offers, id: \.self) { offer in
                Button(offer.label) { onChoose(offer) }
            }
        } label: {
            Label("Always", systemImage: "eye.circle")
                .font(.subheadline)
                .frame(maxWidth: .infinity)
        }
        .accessibilityLabel("Always Show Images")
    }
}
