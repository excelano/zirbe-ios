// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import SwiftUI
import ZirbeCore
import ZirbeTrust
import KlartextUI

enum AttachmentText {
    static let programs = "Zirbe doesn't open programs."
    static let desktopOnly = "Opens only in Zirbe for desktop."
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

struct ProgramPanel: View {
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
                        Image(systemName: "xmark.octagon.fill")
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, AttachmentGroup.program.markColor)
                    }
                    ForEach(request.attachment.warning(request.verdict), id: \.self) { line in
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
    let images: (ImagesPressed) -> ImagePolicy
    let offers: (ImagePolicy, [String]) -> [ImageOffer]
    let allow: (ImageOffer) -> Bool
    let linkRequest: (_ href: String, _ text: String) -> LinkPanelRequest?

    @Environment(\.dismiss) private var dismiss
    @State private var pressed = ImagesPressed.neither
    @State private var seen = SeenImages()
    @State private var pendingLink: LinkPanelRequest?
    @State private var refused = false

    var body: some View {
        let policy = images(pressed)
        let allowing = policy.allows(images: seen.images)
        let offered = offers(policy, seen.hosts)
        return NavigationStack {
            VStack(spacing: 0) {
                if let hidden = Attachments.hiddenType(page.attachment.filename) {
                    Text(verbatim: hidden)
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal)
                        .padding(.vertical, 8)
                    Divider()
                }
                if seen.trackers > 0 || seen.blocked {
                    VStack(alignment: .leading, spacing: 4) {
                        TrackersLeftOut(count: seen.trackers)
                        if seen.blocked {
                            ImagesBlocked()
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal)
                    .padding(.vertical, 8)
                    Divider()
                }
                MarkedEmailView(
                    messageID: "\(page.messageID) attachment \(page.index)",
                    email: WebViewBody(html: page.html),
                    marks: marks,
                    images: policy,
                    onLink: { link in pendingLink = linkRequest(link.url.absoluteString, link.text) },
                    onRefused: { refused = true },
                    onPageCodes: { _ in },
                    onImages: { if seen != $0 { seen = $0 } }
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
                    Button(allowing ? "Hide Images" : "Show Images", systemImage: allowing ? "eye.slash" : "eye") {
                        pressed = ImagesPressed.toggled(policy, images: seen.images)
                    }
                    .labelStyle(.titleAndIcon)
                }
                if !offered.isEmpty {
                    ToolbarItem(placement: .bottomBar) {
                        ImageOffersMenu(offers: offered) { offer in
                            if allow(offer) {
                                pressed = pressed.allowed(offer)
                            }
                        }
                    }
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
