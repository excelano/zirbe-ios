// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)
//
// A calendar invitation as a mail client shows and threads it: the fields read
// off an iCalendar (RFC 5545) body carried as a `text/calendar` part. The same
// value describes the first invite, an update to it (a higher sequence), its
// cancellation, and an attendee's answer; `method` says which. The UID is the
// meeting's identity across all of them, so the conversation threads by it.

import Foundation

public struct Invite: Sendable, Hashable, Codable {
    /// What the message does to the meeting. `.publish` when the VCALENDAR
    /// carries no METHOD (a plain event, not an invitation).
    public enum Method: Sendable, Hashable, Codable {
        case request, cancel, reply, counter, publish
    }

    public enum ParticipationStatus: Sendable, Hashable, Codable {
        case needsAction, accepted, tentative, declined, delegated
        case other(String)
    }

    public struct Attendee: Sendable, Hashable, Codable {
        public var name: String?
        /// Lowercased, with the `mailto:` scheme stripped.
        public var address: String
        public var status: ParticipationStatus?

        public init(name: String? = nil, address: String, status: ParticipationStatus? = nil) {
            self.name = name
            self.address = address.lowercased()
            self.status = status
        }

        /// The name when there is one, else the address.
        public var label: String { name ?? address }
    }

    /// `UID`: the meeting's identity across the invite, its updates, its
    /// cancellation, and every reply.
    public var uid: String
    public var recurrenceID: Moment?
    public var stamp: Date?
    /// `SEQUENCE`, 0 when absent. A higher value supersedes a lower one.
    public var sequence: Int
    public var method: Method
    public var summary: String?
    public var start: Moment?
    public var end: Moment?
    /// The Olson identifier the start was resolved in, when known.
    public var timeZoneID: String?
    public var location: String?
    public var organizer: Attendee?
    public var attendees: [Attendee]
    /// `RRULE` rendered readable ("Weekly on Tuesday"); nil for one occurrence.
    public var recurrence: String?
    public var joinURL: URL?
    /// `DESCRIPTION` unfolded and unescaped, or the HTML alternative reduced to
    /// text when only that is present.
    public var description: String?
    /// `METHOD:CANCEL` or `STATUS:CANCELLED`.
    public var isCancelled: Bool
    public var moreEvents: Int
    public var ics: String

    public init(
        uid: String,
        recurrenceID: Moment? = nil,
        stamp: Date? = nil,
        sequence: Int = 0,
        method: Method = .request,
        summary: String? = nil,
        start: Moment? = nil,
        end: Moment? = nil,
        timeZoneID: String? = nil,
        location: String? = nil,
        organizer: Attendee? = nil,
        attendees: [Attendee] = [],
        recurrence: String? = nil,
        joinURL: URL? = nil,
        description: String? = nil,
        isCancelled: Bool = false,
        moreEvents: Int = 0,
        ics: String = ""
    ) {
        self.uid = uid
        self.recurrenceID = recurrenceID
        self.stamp = stamp
        self.sequence = sequence
        self.method = method
        self.summary = summary
        self.start = start
        self.end = end
        self.timeZoneID = timeZoneID
        self.location = location
        self.organizer = organizer
        self.attendees = attendees
        self.recurrence = recurrence
        self.joinURL = joinURL
        self.description = description
        self.isCancelled = isCancelled
        self.moreEvents = moreEvents
        self.ics = ics
    }

    public var isAllDay: Bool {
        if case .day = start { true } else { false }
    }

    public var isAnswer: Bool { method == .reply || method == .counter }

    public func answer(from sender: String?) -> Attendee? {
        guard isAnswer else { return nil }
        let answering = attendees.filter { $0.status != nil }
        let sender = sender?.trimmingCharacters(in: .whitespaces)
        return answering.first { attendee in
            sender.map { attendee.address.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare($0) == .orderedSame } ?? false
        } ?? answering.first
    }

    /// A one-line reading for the inbox row and a notification: what this
    /// message does to the meeting, then its title.
    public var glance: String {
        let title = summary?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let lead: String
        if let attendee = answer(from: nil) {
            switch attendee.status {
            case .accepted: lead = "\(attendee.label) accepted"
            case .tentative: lead = "\(attendee.label) might attend"
            case .declined: lead = "\(attendee.label) declined"
            default: lead = "\(attendee.label) replied"
            }
        } else if isCancelled {
            lead = "Cancelled"
        } else if sequence > 0 {
            lead = "Updated"
        } else {
            lead = "Invitation"
        }
        return title.isEmpty ? lead : "\(lead): \(title)"
    }

    /// The words search should find this invitation by.
    public var searchText: String {
        [summary, location, organizer?.label, description].compactMap { $0 }.joined(separator: "\n")
    }

    /// The threading key every message about this meeting shares: the invite,
    /// its updates, its cancellation, and each attendee's answer.
    public var threadKey: String { "ical:\(uid)" }
}
