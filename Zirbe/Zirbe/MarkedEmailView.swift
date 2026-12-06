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

    @State private var page: String?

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
            } else {
                ProgressView()
            }
        }
        .task(id: marks) {
            let html = email.html
            let marks = marks
            let marked = await Task.detached(priority: .userInitiated) { PageMarks.page(html, marks: marks) }.value
            guard !Task.isCancelled else { return }
            switch marked {
            case .page(let html): page = html
            case .refused: onRefused()
            }
        }
    }
}
