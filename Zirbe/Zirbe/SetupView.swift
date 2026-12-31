// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import SwiftUI
import ZirbeCore
import ZirbeTrust

struct SetupView: View {
    let session: AppSession

    @State private var step = SetupStep.intro
    @State private var review = SetupReview()
    @State private var isReviewing = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(title)
                        .font(.title.bold())
                        .accessibilityAddTraits(.isHeader)
                    Text(introduction)
                        .foregroundStyle(.secondary)
                }
                content
            }
            .padding(24)
            .frame(maxWidth: 620, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .id(step)
        .safeAreaInset(edge: .bottom) { buttons }
        .background(Color.zirbeCanvas.ignoresSafeArea())
        .task(id: isReviewing) {
            guard isReviewing else { return }
            let found = await session.setupReview()
            guard !Task.isCancelled else { return }
            review = found
            isReviewing = false
            step = SetupStep.permission.next(in: review)
        }
        #if DEBUG
        .task {
            guard let wanted = DemoMode.setupStep.flatMap(SetupStep.init(rawValue:)) else { return }
            review = await session.setupReview()
            step = wanted
        }
        #endif
    }

    private var title: String {
        switch step {
        case .intro: "How Zirbe shows your mail"
        case .permission: "Let Zirbe suggest who you know?"
        case .people: "People you have written to"
        case .organizations: "Organizations that write often"
        case .spam: "Likely spam"
        case .finish: "Ready to finish"
        }
    }

    private var introduction: String {
        switch step {
        case .intro:
            "Zirbe shows the address mail comes from and the site a link leads to, so fakes are easier to spot."
        case .permission:
            "Zirbe can go through the recent mail on this device and suggest people you know, organizations that write to you often, and likely spam."
        case .people:
            "Checked people become known senders, so their mail is listed under Known. The names are the ones your sent mail used."
        case .organizations:
            "Checking one adds its whole domain, so mail from any of its addresses is listed under Known. An organization starts checked if you have opened several of its messages and none has a warning."
        case .spam:
            "Checked conversations move to your junk folder and their senders are blocked. Zirbe's junk filter also learns from them. None start out checked."
        case .finish:
            if review.isEmpty {
                "Zirbe found nothing to suggest yet. You can add people as they write to you."
            } else if review.choices.isEmpty {
                "You haven't chosen anything, so nothing will change."
            } else {
                "Nothing has changed yet. Finish makes these changes."
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch step {
        case .intro: explanations
        case .permission: permission
        case .people:
            selection(review.people.count(where: \.isOn), of: review.people.count) { isOn in
                for index in review.people.indices { review.people[index].isOn = isOn }
            }
            rows(review.people.indices) { index in
                let person = review.people[index]
                SetupRow(isOn: $review.people[index].isOn) {
                    Text(verbatim: person.name ?? "No name")
                        .foregroundStyle(person.name == nil ? .secondary : .primary)
                    detail(Hosts.shownAddress(person.address))
                }
            }
        case .organizations:
            selection(review.organizations.count(where: \.isOn), of: review.organizations.count) { isOn in
                for index in review.organizations.indices { review.organizations[index].isOn = isOn }
            }
            rows(review.organizations.indices) { index in
                let organization = review.organizations[index]
                SetupRow(isOn: $review.organizations[index].isOn) {
                    Text(verbatim: Hosts.shown(organization.domain))
                    detail("\(counted(organization.messages, "message", "messages")) from \(counted(organization.addresses, "address", "addresses"))")
                    if let note = organization.note { detail(note) }
                }
            }
        case .spam:
            selection(review.spam.count(where: \.isOn), of: review.spam.count) { isOn in
                for index in review.spam.indices { review.spam[index].isOn = isOn }
            }
            rows(review.spam.indices) { index in
                let spam = review.spam[index]
                SetupRow(isOn: $review.spam[index].isOn) {
                    Text(verbatim: spam.title)
                    if let sender = spam.sender { detail(Hosts.shownAddress(sender)) }
                    ForEach(spam.reasons, id: \.self) { reason in
                        Text(verbatim: reason)
                            .font(.footnote)
                            .foregroundStyle(Color.zirbeWarning)
                    }
                    if !spam.blocks { detail("Its address is yours or one you know, so it won't be blocked.") }
                }
            }
        case .finish:
            let lines = review.choices.summary
            if !lines.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(lines, id: \.self) { Text(verbatim: $0) }
                }
                .setupCard()
            }
            Text("You can change your choices later in People and Sites. To see these screens again, choose Run Setup Again in Settings.")
                .foregroundStyle(.secondary)
        }
    }

    private func detail(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.footnote)
            .foregroundStyle(.secondary)
    }

    private func selection(_ chosen: Int, of all: Int, choose: @escaping (Bool) -> Void) -> some View {
        HStack(spacing: 16) {
            Text("\(chosen) of \(all) selected")
                .foregroundStyle(.secondary)
            Spacer()
            Button("Select All") { choose(true) }
            Button("Select None") { choose(false) }
        }
        .font(.subheadline)
    }

    private func rows(_ indices: Range<Int>, @ViewBuilder row: @escaping (Int) -> some View) -> some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(indices, id: \.self) { index in
                if index > indices.lowerBound { Divider() }
                row(index)
            }
        }
        .setupCard(vertical: 4)
    }

    private var explanations: some View {
        VStack(alignment: .leading, spacing: 20) {
            explanation(
                "Senders by address",
                "Anyone can put any name on an email. Zirbe shows the address until you accept a name for it."
            ) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: "ana@example.org")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("Are we still on for Saturday?")
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Color.zirbeReceived, in: RoundedRectangle(cornerRadius: 18))
                }
            }
            explanation(
                "Strangers in Unknown",
                "The list opens on people you know and conversations you have written in. Everyone else is under Unknown. Nothing moves on your mail server."
            ) {
                HStack(spacing: 8) {
                    Text("Known")
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .background(Color.accentColor.opacity(0.2), in: Capsule())
                    Text("Unknown (3)")
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .background(Color(.secondarySystemBackground), in: Capsule())
                }
                .font(.subheadline)
            }
            explanation(
                "Links by where they lead",
                "A link shows its site in red until you approve that site. After that, its links open at once."
            ) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Track your parcel")
                    Text(verbatim: "parcels.example.net")
                        .font(.footnote)
                        .underline()
                        .foregroundStyle(.red)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }

    private func explanation(_ title: LocalizedStringKey, _ text: LocalizedStringKey, @ViewBuilder picture: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider()
            picture()
                .accessibilityHidden(true)
            Text(title)
                .font(.headline)
            Text(text)
                .foregroundStyle(.secondary)
        }
    }

    private var permission: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 10) {
                Text("What happens to your mail")
                    .font(.headline)
                Text("The review runs on this device. Nothing about your mail is sent anywhere.")
                Text("Zirbe only makes suggestions. You choose from each list, and nothing changes until you tap Finish on the last screen.")
                Text("If you skip the review, Zirbe works the same way, and you can add people as they write to you.")
            }
            .setupCard()
            if isReviewing {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Reading your mail. This can take a moment.")
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var buttons: some View {
        HStack(spacing: 12) {
            if step == .intro {
                Button("Skip Setup") { finish(.init()) }
            } else {
                Button("Back") {
                    isReviewing = false
                    step = step.previous(in: review)
                }
            }
            Spacer()
            switch step {
            case .permission:
                Button("Skip the Review") { finish(.init()) }
                Button("Review My Mail") { isReviewing = true }
                    .buttonStyle(.borderedProminent)
                    .disabled(isReviewing)
            case .finish:
                Button("Finish") { finish(review.choices) }
                    .buttonStyle(.borderedProminent)
            default:
                Button("Continue") { step = step.next(in: review) }
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
        .frame(maxWidth: 620)
        .frame(maxWidth: .infinity)
        .background(Color.zirbeCanvas)
    }

    private func finish(_ choices: SetupReview.Choices) {
        Task { await session.finishSetup(choices) }
    }
}

private struct SetupRow<Label: View>: View {
    @Binding var isOn: Bool
    @ViewBuilder let label: Label

    var body: some View {
        Button {
            isOn.toggle()
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isOn ? Color.accentColor : .secondary)
                VStack(alignment: .leading, spacing: 2) { label }
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 10)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

extension View {
    fileprivate func setupCard(vertical: CGFloat = 14) -> some View {
        padding(.horizontal, 16)
            .padding(.vertical, vertical)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
    }
}
