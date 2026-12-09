// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import SwiftUI
import ZirbeCore
import ZirbeTrust
import KlartextUI

enum AttachmentText {
    static let programs = "Zirbe doesn't open programs."
    static let desktopOnly = "Opens only in Zirbe for desktop."

    static func lines(_ attachment: MessageAttachment, _ verdict: AttachmentVerdict) -> [String] {
        [verdict.text] + (Attachments.hiddenType(attachment.judgedName).map { [$0] } ?? [])
    }
}

extension AttachmentGroup {
    var mark: String? {
        switch self {
        case .program: "xmark.octagon.fill"
        case .risky: "exclamationmark.triangle.fill"
        case .webPage, .ordinary: nil
        }
    }

    var markColor: Color {
        switch self {
        case .program: .red
        case .risky: .orange
        case .webPage, .ordinary: .secondary
        }
    }
}

struct ProgramPanelRequest: Identifiable {
    let id = UUID()
    let attachment: MessageAttachment
    let verdict: AttachmentVerdict
}

struct AttachmentPanel: View {
    let request: ProgramPanelRequest

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Label {
                        Text(verbatim: Attachments.shownName(request.attachment.filename))
                            .font(.headline)
                    } icon: {
                        Image(systemName: request.verdict.group.mark ?? "doc")
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, request.verdict.group.markColor)
                    }
                    ForEach(AttachmentText.lines(request.attachment, request.verdict), id: \.self) { line in
                        Text(verbatim: line)
                            .foregroundStyle(.red)
                            .accessibilityLabel("Warning: \(line)")
                    }
                    Text(AttachmentText.programs)
                }
                Section {
                    Button("Close") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
            .navigationTitle("Program")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium])
    }
}

struct AttachmentPageRequest: Identifiable {
    let id = UUID()
    let messageID: String
    let index: Int
    let attachment: MessageAttachment
    let html: String
}

extension EnvironmentValues {
    @Entry var openAttachmentPage: ((AttachmentPageRequest) -> Void)?
}

struct AttachmentPageSheet: View {
    let page: AttachmentPageRequest
    let marks: LinkMarks
    let linkRequest: (_ href: String, _ text: String) -> LinkPanelRequest?

    @Environment(\.dismiss) private var dismiss
    @State private var showImages = false
    @State private var pendingLink: LinkPanelRequest?
    @State private var refused = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let hidden = Attachments.hiddenType(page.attachment.judgedName) {
                    Text(verbatim: hidden)
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal)
                        .padding(.vertical, 8)
                    Divider()
                }
                MarkedEmailView(
                    messageID: "\(page.messageID) attachment \(page.index)",
                    email: WebViewBody(html: page.html),
                    marks: marks,
                    showImages: showImages,
                    onLink: { link in pendingLink = linkRequest(link.url.absoluteString, link.text) },
                    onRefused: { refused = true },
                    onPageCodes: { _ in }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .navigationTitle(Text(verbatim: Attachments.shownName(page.attachment.filename)))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button(showImages ? "Hide Images" : "Show Images", systemImage: showImages ? "eye.slash" : "eye") {
                        showImages.toggle()
                    }
                    .labelStyle(.titleAndIcon)
                }
            }
        }
        .sheet(item: $pendingLink) { request in
            LinkPanel(request: request)
        }
        .alert("Not Opened", isPresented: $refused) {
            Button("OK", role: .cancel) { dismiss() }
        } message: {
            Text("Zirbe couldn't read this page well enough to mark its links, so it doesn't open.")
        }
    }
}
