// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import SwiftUI
import ZirbeCore
import ZirbeTrust
import KlartextUI

struct MarkedEmailView: View {
    let email: WebViewBody
    let marks: LinkMarks
    let showImages: Bool
    let onLink: (EmailLink) -> Void
    let onRefused: () -> Void
    let onPageCodes: ([String]) -> Void

    @State private var page: String?
    @State private var codes: [ImageCodes]?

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
                    onLink: onLink
                )
                .background(PageCodeReader(active: showImages && codes != nil) { links in
                    let chipped = (codes ?? []).flatMap(\.links)
                    onPageCodes(links.filter { !chipped.contains($0) })
                })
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
