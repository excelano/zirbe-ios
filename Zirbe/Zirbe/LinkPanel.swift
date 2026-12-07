// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import SwiftUI
import ZirbeCore
import ZirbeTrust

struct LinkPanelRequest: Identifiable {
    let id = UUID()
    let link: JudgedLink
    let origin: LinkOrigin
    let sender: String?
}

struct LinkPanel: View {
    let request: LinkPanelRequest

    @Environment(TrustListsStore.self) private var lists
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss
    @State private var refusal: Broad?
    @State private var detent: PresentationDetent

    init(request: LinkPanelRequest) {
        self.request = request
        _detent = State(initialValue: LinkPanelButtons(link: request.link, from: request.origin).warned ? .large : .medium)
    }

    var body: some View {
        let link = request.link
        let buttons = LinkPanelButtons(link: link, from: request.origin)
        NavigationStack {
            List {
                if request.sender != nil || unjudged {
                    Section {
                        if let sender = request.sender {
                            Text(verbatim: Hosts.shownAddress(sender))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .accessibilityLabel("From \(Hosts.shownAddress(sender))")
                        }
                        switch request.origin {
                        case .message(let warnings?), .offered(let warnings?):
                            ForEach(warnings, id: \.self) { warning in
                                warningText(warning.text)
                            }
                        case .message(nil), .offered(nil):
                            Text("Zirbe hasn't finished checking this sender.")
                                .foregroundStyle(.secondary)
                        case .outside:
                            EmptyView()
                        }
                    }
                }
                Section {
                    destination(link)
                    Text(verbatim: link.shownAddress)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Address: \(link.shownAddress)")
                    ForEach(link.facts, id: \.self) { fact in
                        Text(verbatim: fact)
                    }
                    ForEach(Array(link.warnings.enumerated()), id: \.offset) { _, warning in
                        warningText(warning.text(host: link.host))
                    }
                }
                Section {
                    ForEach(buttons.together, id: \.self) { button in
                        action(button, prominent: button == .cancel && buttons.warned, apart: false)
                    }
                } footer: {
                    RefusalText(refusal: refusal)
                }
                if !buttons.apart.isEmpty {
                    Section {
                        ForEach(buttons.apart, id: \.self) { button in
                            action(button, prominent: false, apart: true)
                        }
                    }
                }
            }
            .navigationTitle("Open Link")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large], selection: $detent)
    }

    private var unjudged: Bool {
        switch request.origin {
        case .message(nil), .offered(nil): true
        case .message, .offered, .outside: false
        }
    }

    private func destination(_ link: JudgedLink) -> some View {
        let (rest, site) = link.shownHost
        let restText = Text(verbatim: rest).font(.system(size: 15)).foregroundStyle(.secondary)
        let siteText = Text(verbatim: site).font(.title3.weight(.semibold)).foregroundStyle(.primary)
        return Text("\(restText)\(siteText)")
            .accessibilityLabel("Site: \(rest)\(site)")
    }

    private func warningText(_ text: String) -> some View {
        Text(verbatim: text)
            .foregroundStyle(.red)
            .accessibilityLabel("Warning: \(text)")
    }

    private func action(_ button: LinkPanelButton, prominent: Bool, apart: Bool) -> some View {
        Button(button.label, role: button == .cancel ? .cancel : apart ? .destructive : nil) { act(button) }
            .fontWeight(prominent ? .semibold : .regular)
    }

    private func act(_ button: LinkPanelButton) {
        let link = request.link
        switch button {
        case .approve:
            guard let site = link.approve else { return }
            do {
                try lists.lists.approve(site)
            } catch {
                refusal = error
                return
            }
        case .copy:
            UIPasteboard.general.string = link.address
        default:
            break
        }
        if let address = button.opens(link), let url = URL(string: address) {
            openURL(url)
        }
        dismiss()
    }
}
