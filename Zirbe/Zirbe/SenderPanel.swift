// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import SwiftUI
import ZirbeCore
import ZirbeTrust

struct SenderPanelRequest: Identifiable {
    let messageID: String
    let accountID: String
    let from: Participant
    let own: Bool
    let answeredIn: String?

    var id: String { messageID }
}

struct SenderPanel: View {
    let request: SenderPanelRequest

    @Environment(TrustCenter.self) private var trust
    @Environment(TrustListsStore.self) private var lists
    @Environment(\.dismiss) private var dismiss
    @State private var confirming = DemoMode.senderPanel == .confirming
    @State private var refusal: Broad?

    var body: some View {
        let address = request.from.address
        let warnings = request.answeredIn.map { trust.postWarnings(threadID: $0, accountID: request.accountID) }
            ?? trust.warnings(messageID: request.messageID, accountID: request.accountID)
        let offers = SenderPanelOffers(
            claimed: request.from.claimedName,
            address: address,
            warnings: warnings,
            own: request.own,
            clears: trust.warningsFor(entry: address),
            trust: trust.trust
        )
        let asking = confirming && offers.asksFirst
        NavigationStack {
            List {
                Section {
                    Text(verbatim: Hosts.shownAddress(address))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    claimedName(offers.name)
                    if let name = offers.name {
                        ForEach(trust.trust.namedElsewhere(name: name, address: address), id: \.self) { other in
                            Text(verbatim: "You know \(TrustText.visible(name)) at \(Hosts.shownAddress(other))")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                if let warnings {
                    let listed = asking ? offers.clears : warnings
                    if !listed.isEmpty {
                        Section {
                            ForEach(listed, id: \.self) { warning in
                                Text(verbatim: warning.text)
                                    .foregroundStyle(.red)
                                    .accessibilityLabel("Warning: \(warning.text)")
                            }
                        } header: {
                            if asking {
                                Text("This clears:")
                                    .textCase(nil)
                            }
                        }
                    }
                    actions(offers, asking: asking)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    @ViewBuilder
    private func claimedName(_ name: String?) -> some View {
        if let name {
            let written = TrustText.visible(name)
            Text(verbatim: written)
                .font(.headline)
                .accessibilityLabel("Name given: \(written)")
        } else {
            Text("No name given")
                .italic()
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func actions(_ offers: SenderPanelOffers, asking: Bool) -> some View {
        if asking {
            Section {
                Button("Cancel", role: .cancel) { confirming = false }
                Button("Confirm") { know() }
            }
        } else if offers.acceptsName || offers.addsToKnown {
            Section {
                if offers.acceptsName, let name = offers.name {
                    Button("Accept Name") { accept(name) }
                }
                if offers.addsToKnown {
                    Button("Add to Known senders") {
                        if offers.asksFirst {
                            confirming = true
                        } else {
                            know()
                        }
                    }
                }
            } footer: {
                RefusalText(refusal: refusal)
            }
        }
    }

    private func accept(_ name: String) {
        var accepted = lists.lists
        do {
            try accepted.know(request.from.address)
            accepted.acceptName(address: request.from.address, name: name)
            lists.lists = accepted
            dismiss()
        } catch {
            refusal = error
        }
    }

    private func know() {
        do {
            try lists.lists.know(request.from.address)
            dismiss()
        } catch {
            confirming = false
            refusal = error
        }
    }
}
