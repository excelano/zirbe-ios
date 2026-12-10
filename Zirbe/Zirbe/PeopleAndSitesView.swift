// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import SwiftUI
import ZirbeCore
import ZirbeTrust

struct PeopleAndSitesView: View {
    let session: AppSession

    @State private var newSender = ""
    @State private var newFavorite = ""
    @State private var newSite = ""
    @State private var newImageSender = ""
    @State private var newImageSite = ""
    @State private var senderNote: String?
    @State private var favoriteNote: String?
    @State private var siteNote: String?
    @State private var imageSenderNote: String?
    @State private var imageSiteNote: String?

    private var trustLists: TrustListsStore { session.trustLists }

    var body: some View {
        ScrollViewReader { proxy in
            Form {
                knownSenders
                favorites
                approvedSites
                imageSenders
                imageSites
                blockedSenders
            }
            .scrollContentBackground(.hidden)
            .background(Color.zirbeCanvas)
            .navigationTitle("People and Sites")
            .navigationBarTitleDisplayMode(.inline)
            .task {
                await session.loadBlockedSenders()
                #if DEBUG
                if let section = DemoMode.peopleSection {
                    try? await Task.sleep(for: .milliseconds(300))
                    proxy.scrollTo(section, anchor: .top)
                }
                #endif
            }
        }
    }

    private var knownSenders: some View {
        Section {
            ForEach(trustLists.lists.knownSenders, id: \.entry) { known in
                KnownSenderRow(known: known) { name in
                    if trustLists.lists.isKnownEntry(known.entry) {
                        trustLists.lists.acceptName(address: known.entry, name: name)
                    }
                }
                .swipeActions {
                    Button("Remove", role: .destructive) { trustLists.lists.forget(known.entry) }
                }
            }
            AddField(prompt: "Address or domain", keyboard: .emailAddress, text: $newSender, note: $senderNote) {
                add(&newSender, to: .knownSenders, note: &senderNote)
            }
        } header: {
            Text("Known senders")
        } footer: {
            Text("Senders you know. Only you add them; replying or reading never does.")
        }
        .id("known")
    }

    private var favorites: some View {
        Section {
            ForEach(trustLists.lists.favorites, id: \.self) { favorite in
                EntryRow(text: Hosts.shownAddress(favorite), refusal: Broad.sender(favorite))
                    .swipeActions {
                        Button("Remove", role: .destructive) { trustLists.lists.unfavor(favorite) }
                    }
            }
            AddField(prompt: "Address or domain", keyboard: .emailAddress, text: $newFavorite, note: $favoriteNote) {
                add(&newFavorite, to: .favorites, note: &favoriteNote)
            }
        } header: {
            Text("Favorites")
        } footer: {
            Text("Senders whose mail can notify you when a kind is set to Favorites. A domain also covers its subdomains.")
        }
        .id("favorites")
    }

    private var approvedSites: some View {
        Section {
            ForEach(trustLists.lists.approvedSites, id: \.self) { site in
                EntryRow(text: Hosts.shown(site), refusal: Broad.site(site))
                    .swipeActions {
                        Button("Remove", role: .destructive) { trustLists.lists.disapprove(site) }
                    }
            }
            AddField(prompt: "Site, such as example.com", keyboard: .URL, text: $newSite, note: $siteNote) {
                add(&newSite, to: .approvedSites, note: &siteNote)
            }
        } header: {
            Text("Approved sites")
        } footer: {
            Text("Sites you trust links to.")
        }
        .id("sites")
    }

    private var imageSenders: some View {
        Section {
            ForEach(trustLists.lists.imageSenders, id: \.self) { sender in
                EntryRow(text: Hosts.shownAddress(sender), refusal: Broad.sender(sender))
                    .swipeActions {
                        Button("Remove", role: .destructive) { trustLists.lists.stopImages(from: sender) }
                    }
            }
            AddField(prompt: "Address or domain", keyboard: .emailAddress, text: $newImageSender, note: $imageSenderNote) {
                add(&newImageSender, to: .imageSenders, note: &imageSenderNote)
            }
        } header: {
            Text("Image senders")
        } footer: {
            Text("Senders whose images load without asking. A domain also covers its subdomains.")
        }
        .id("image-senders")
    }

    private var imageSites: some View {
        Section {
            ForEach(trustLists.lists.imageSites, id: \.self) { site in
                EntryRow(text: Hosts.shown(site), refusal: Broad.site(site))
                    .swipeActions {
                        Button("Remove", role: .destructive) { trustLists.lists.stopImages(fromSite: site) }
                    }
            }
            AddField(prompt: "Site, such as example.com", keyboard: .URL, text: $newImageSite, note: $imageSiteNote) {
                add(&newImageSite, to: .imageSites, note: &imageSiteNote)
            }
        } header: {
            Text("Image sites")
        } footer: {
            Text("Sites whose images load in any message. A site covers its subdomains.")
        }
        .id("image-sites")
    }

    private var blockedSenders: some View {
        Section {
            ForEach(session.blockedSenders, id: \.self) { line in
                VStack(alignment: .leading, spacing: 2) {
                    Text(Hosts.shownAddress(line.address))
                    Text(line.account)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .swipeActions {
                    Button("Unblock") { Task { await session.unblock(line) } }
                        .tint(.accentColor)
                }
            }
        } header: {
            Text("Blocked senders")
        } footer: {
            Text("Mail from these addresses moves to Junk.")
        }
        .id("blocked")
    }

    private func add(_ entry: inout String, to list: TrustListKind, note: inout String?) {
        let outcome = trustLists.add(entry, to: list)
        note = outcome.note(for: list)
        if outcome == .added {
            entry = ""
        }
    }
}

private struct KnownSenderRow: View {
    let known: KnownSender
    let onName: (String) -> Void

    @State private var name = ""
    @FocusState private var naming: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(Hosts.shownAddress(known.entry))
            if known.entry.unicodeScalars.contains("@") {
                TextField("Name", text: $name)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .focused($naming)
                    .onSubmit(commit)
            }
            RefusalText(refusal: Broad.sender(known.entry))
        }
        .onAppear { name = known.name ?? "" }
        .onChange(of: known.name) { if !naming { name = known.name ?? "" } }
        .onChange(of: naming) { if !naming { commit() } }
        .onDisappear(perform: commit)
    }

    private func commit() {
        if name != (known.name ?? "") {
            onName(name)
        }
    }
}

private struct EntryRow: View {
    let text: String
    let refusal: Broad?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(text)
            RefusalText(refusal: refusal)
        }
    }
}

private struct AddField: View {
    let prompt: String
    let keyboard: UIKeyboardType
    @Binding var text: String
    @Binding var note: String?
    let onAdd: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                TextField(prompt, text: $text)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(keyboard)
                    .submitLabel(.done)
                    .onSubmit(add)
                Button("Add", action: add)
                    .disabled(isBlank)
            }
            if let note {
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
        .onChange(of: text) { note = nil }
    }

    private var isBlank: Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func add() {
        if !isBlank {
            onAdd()
        }
    }
}

struct RefusalText: View {
    let refusal: Broad?

    var body: some View {
        if let refusal {
            Text(refusal.reason)
                .font(.footnote)
                .foregroundStyle(.red)
        }
    }
}
