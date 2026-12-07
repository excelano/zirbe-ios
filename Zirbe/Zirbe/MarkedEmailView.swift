// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import SwiftUI
import ZirbeCore
import ZirbeTrust
import KlartextUI

struct MarkedEmailView: View {
    let messageID: String
    let email: WebViewBody
    let marks: LinkMarks
    let showImages: Bool
    let onLink: (EmailLink) -> Void
    let onRefused: () -> Void
    let onPageCodes: ([String]) -> Void

    @State private var page: String?
    @State private var codes: [ImageCodes]?
    @State private var loaded: EmailPage?
    @State private var loads = 0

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
                    allowRemoteContent: showImages,
                    identity: messageID,
                    allowsTextSelection: false,
                    onLink: onLink,
                    onLoad: { page in
                        loaded = page
                        loads += 1
                    },
                    onText: onRefused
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
        .task(id: PageRead(active: showImages && codes != nil, load: loads)) {
            await readPageCodes()
        }
    }

    private func readPageCodes() async {
        guard showImages, let codes else {
            onPageCodes([])
            return
        }
        guard let pdf = try? await loaded?.pdf() else { return }
        let links = await QRReader.links(inPage: pdf)
        guard !Task.isCancelled else { return }
        let chipped = codes.flatMap(\.links)
        onPageCodes(links.filter { !chipped.contains($0) })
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
