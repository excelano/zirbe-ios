// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import SwiftUI
import ZirbeCore
import ZirbeTrust

struct InviteCard: View {
    let invite: Invite
    let card: MeetingCard
    let relayedBy: String?
    let mainAddress: String
    let isOwn: Bool
    let details: Binding<Bool>?
    let onJoin: (URL) -> Void
    let onAddToCalendar: () -> Void

    @Environment(TrustCenter.self) private var trust
    @State private var openingFile = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let (text, style) = heading {
                Text(text)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(style)
            }
            Text(title)
                .font(.headline)
                .foregroundStyle(primary)
                .strikethrough(cancelling)
            if live && invite.method == .publish && invite.moreEvents > 0 {
                Text("and \(invite.moreEvents) more")
                    .font(.caption)
                    .foregroundStyle(muted)
            }
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: cancelling ? "calendar.badge.minus" : "calendar")
                    .foregroundStyle(cancelling ? AnyShapeStyle(.red) : accent)
                Text(InviteCard.timeRange(for: invite))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(muted)
                    .strikethrough(cancelling)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let location = invite.location, !location.isEmpty {
                Label(location, systemImage: "mappin.and.ellipse")
                    .font(.caption)
                    .foregroundStyle(muted)
                    .lineLimit(2)
            }
            if let recurrence = invite.recurrence {
                Label(recurrence, systemImage: "repeat")
                    .font(.caption)
                    .foregroundStyle(muted)
            }
            if let organizer = invite.organizer {
                let name = organizer.shown(in: trust)
                Text(relayedBy.map { "From \(name) via \($0)" } ?? "From \(name)")
                    .font(.subheadline)
                    .foregroundStyle(muted)
            }
            if let alias = card.invitedAs {
                Text("To \(alias)")
                    .font(.subheadline)
                    .foregroundStyle(muted)
            }
            if let answer, live, !cancelling {
                Text(answer)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(primary)
            }
            if live { actions.padding(.top, 4) }
            if let details {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) { details.wrappedValue.toggle() }
                } label: {
                    Text(details.wrappedValue ? "Hide details" : "Details")
                        .font(.caption)
                        .foregroundStyle(muted)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isOwn ? Color.white.opacity(0.14) : Color(.secondarySystemBackground))
        )
    }

    private var actions: some View {
        VStack(spacing: 8) {
            if !cancelling {
                if let url = invite.joinURL {
                    Button { onJoin(url) } label: {
                        Label("Join", systemImage: "video.fill")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .background(Capsule().fill(Color.accentColor))
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                }
                Button(action: onAddToCalendar) {
                    actionLabel("Add to Calendar", systemImage: "calendar.badge.plus")
                }
                .buttonStyle(.plain)
            }
            if !invite.ics.isEmpty {
                Button { openingFile = true } label: {
                    actionLabel("Open in\u{2026}", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.plain)
                .background(CalendarFileSheet(ics: invite.ics, isPresented: $openingFile))
            }
        }
    }

    private func actionLabel(_ text: String, systemImage: String) -> some View {
        Label(text, systemImage: systemImage)
            .font(.subheadline.weight(.medium))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7)
            .background(Capsule().fill(isOwn ? Color.white.opacity(0.22) : Color(.tertiarySystemFill)))
            .foregroundStyle(primary)
    }

    private var title: String { InviteCard.title(of: card) }

    static func title(of card: MeetingCard) -> String {
        card.title.isEmpty ? "Meeting" : card.title
    }

    private var live: Bool { card.state == .live }

    private var cancelling: Bool {
        card.state == .cancelled || (live && (invite.isCancelled || invite.method == .cancel))
    }

    private var heading: (String, AnyShapeStyle)? {
        switch card.state {
        case .replaced: ("Replaced by a later update", muted)
        case .cancelled: ("Cancelled", AnyShapeStyle(.red))
        case .live where cancelling: ("Cancelled", AnyShapeStyle(.red))
        case .live where invite.method == .publish: ("Event", muted)
        case .live where card.updated: ("Updated", accent)
        case .live: nil
        }
    }

    private var answer: String? {
        guard let mine = card.mine else { return nil }
        let said: String
        switch mine.status {
        case .accepted: said = "You accepted"
        case .declined: said = "You declined"
        case .tentative: said = "You said maybe"
        case .delegated: said = "You delegated it"
        default: return nil
        }
        let main = mainAddress.trimmingCharacters(in: .whitespaces)
        return mine.address.caseInsensitiveCompare(main) == .orderedSame ? said : "\(said) as \(Hosts.shownAddress(mine.address))"
    }

    private var accent: AnyShapeStyle { isOwn ? AnyShapeStyle(.white) : AnyShapeStyle(Color.accentColor) }
    private var muted: AnyShapeStyle { isOwn ? AnyShapeStyle(Color.white.opacity(0.8)) : AnyShapeStyle(.secondary) }
    private var primary: AnyShapeStyle { isOwn ? AnyShapeStyle(.white) : AnyShapeStyle(.primary) }

    /// The meeting's time range in the reader's own zone: "Tue, Sep 15 · 11:30 AM
    /// to 12:45 PM", "Tue, Sep 15 (all day)", or a two-day span. A meeting with
    /// no time reads as such rather than as a blank.
    static func timeRange(for invite: Invite, now: Date = .now, calendar: Calendar = .current) -> String {
        guard let start = invite.start?.resolved(in: calendar) else { return "No time set" }
        let end = invite.end?.resolved(in: calendar) ?? start
        let sameYear = calendar.component(.year, from: start) == calendar.component(.year, from: now)
        let day: Date.FormatStyle = sameYear
            ? .dateTime.weekday(.abbreviated).month(.abbreviated).day()
            : .dateTime.weekday(.abbreviated).month(.abbreviated).day().year()
        if invite.isAllDay {
            // An all-day end is exclusive: the day after the last day.
            let lastDay = calendar.date(byAdding: .day, value: -1, to: end) ?? start
            if calendar.isDate(start, inSameDayAs: lastDay) || lastDay < start {
                return "\(start.formatted(day)) (all day)"
            }
            return "\(start.formatted(day)) to \(lastDay.formatted(day))"
        }
        let time: Date.FormatStyle = .dateTime.hour().minute()
        if calendar.isDate(start, inSameDayAs: end) {
            if start == end { return "\(start.formatted(day)) · \(start.formatted(time))" }
            return "\(start.formatted(day)) · \(start.formatted(time)) to \(end.formatted(time))"
        }
        return "\(start.formatted(day)) \(start.formatted(time)) to \(end.formatted(day)) \(end.formatted(time))"
    }
}

struct InviteResponseLine: View {
    let response: InviteResponse
    let details: String?

    @State private var showsDetails = false

    var body: some View {
        VStack(spacing: 4) {
            Text(response.text)
                .font(.caption2)
                .foregroundStyle(.secondary)
            if let details {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) { showsDetails.toggle() }
                } label: {
                    Text(showsDetails ? "Hide details" : "Details")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                if showsDetails {
                    Text(details)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Color.zirbeReceived, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 2)
    }
}
