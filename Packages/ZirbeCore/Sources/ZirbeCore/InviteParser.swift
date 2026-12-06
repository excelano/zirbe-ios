// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)
//
// This lives in ZirbeCore rather than Klartext on purpose: Klartext admits a
// thing only with two real consumers, and Blick reads meetings as typed Graph
// fields, so today this has one. It moves if a second consumer appears.

import Foundation
import Klartext

public enum InviteParser {
    public static func parse(iCalendar text: String, defaultTimeZone: TimeZone = .current) -> Invite? {
        var methodText: String?
        var zoneLines: [ContentLine] = []
        var events: [[ContentLine]] = []
        var event: [ContentLine]?
        var inZone = false
        var nested = 0
        for raw in unfold(text) {
            guard let line = ContentLine(raw) else { continue }
            switch (line.name, line.value.trimmingCharacters(in: .whitespaces).uppercased()) {
            case ("BEGIN", "VEVENT") where event == nil:
                event = []
            case ("END", "VEVENT") where nested == 0:
                if let event { events.append(event) }
                event = nil
            case ("BEGIN", _) where event != nil:
                nested += 1
            case ("END", _) where event != nil:
                nested = max(nested - 1, 0)
            case _ where nested > 0:
                break
            case ("BEGIN", "VTIMEZONE") where event == nil:
                inZone = true
                zoneLines.append(line)
            case ("END", "VTIMEZONE") where inZone:
                inZone = false
                zoneLines.append(line)
            case _ where inZone:
                zoneLines.append(line)
            case ("METHOD", _) where event == nil:
                methodText = line.value
            default:
                event?.append(line)
            }
        }
        guard let master = events.first(where: { !$0.contains { $0.name == "RECURRENCE-ID" } }) ?? events.first else { return nil }
        let zones = ZoneRules.read(zoneLines)
        let uids = Set(events.map { $0.first { $0.name == "UID" }?.value.trimmingCharacters(in: .whitespaces) ?? "" })
        return read(master, method: Invite.Method(raw: methodText), zones: zones, defaultTimeZone: defaultTimeZone, moreEvents: uids.count - 1, ics: text)
    }

    private static func read(_ event: [ContentLine], method: Invite.Method, zones: ZoneRules, defaultTimeZone: TimeZone, moreEvents: Int, ics: String) -> Invite {
        func first(_ name: String) -> ContentLine? { event.first { $0.name == name } }
        func property(_ name: String) -> String? {
            first(name).map { unescape($0.value) }.flatMap { $0.isEmpty ? nil : $0 }
        }
        func moment(_ line: ContentLine?) -> Moment? {
            guard let line else { return nil }
            let isDate = line.params["VALUE"]?.uppercased() == "DATE" || line.value.trimmingCharacters(in: .whitespaces).count == 8
            return resolve(line.value, tzid: line.params["TZID"], isDate: isDate, zones: zones)
        }

        let start = moment(first("DTSTART"))
        let zoneID = first("DTSTART")?.params["TZID"].flatMap(timeZone(named:))?.identifier
        var end = moment(first("DTEND"))
        if end == nil, let start {
            if let duration = first("DURATION").flatMap({ self.duration($0.value) }) {
                end = shifted(start, by: duration)
            } else if case .day = start {
                end = shifted(start, by: 86_400)
            } else {
                end = start
            }
        }
        var stamp: Date?
        if let line = first("DTSTAMP"), case .at(let date) = resolve(line.value, tzid: nil, isDate: false, zones: zones) {
            stamp = date
        }

        let location = property("LOCATION")
        let description = property("DESCRIPTION")
            ?? first("X-ALT-DESC").map { Klartext.plainText(fromHTML: unescape($0.value)) }
                .flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        var linkSources: [String] = []
        for line in event {
            switch line.name {
            case "URL", "X-MICROSOFT-SKYPETEAMSMEETINGURL", "X-GOOGLE-CONFERENCE": linkSources.insert(unescape(line.value), at: 0)
            case "LOCATION", "DESCRIPTION": linkSources.append(unescape(line.value))
            default: break
            }
        }

        return Invite(
            uid: first("UID")?.value.trimmingCharacters(in: .whitespaces) ?? "",
            recurrenceID: moment(first("RECURRENCE-ID")),
            stamp: stamp,
            sequence: first("SEQUENCE").flatMap { Int($0.value.trimmingCharacters(in: .whitespaces)) } ?? 0,
            method: method,
            summary: property("SUMMARY"),
            start: start,
            end: end,
            timeZoneID: zoneID,
            location: location,
            organizer: first("ORGANIZER").map(person),
            attendees: event.filter { $0.name == "ATTENDEE" }.map(person),
            recurrence: first("RRULE").flatMap { recurrence($0.value, zone: zoneID.flatMap(TimeZone.init(identifier:)) ?? defaultTimeZone) },
            joinURL: joinURL(in: linkSources),
            description: description,
            isCancelled: method == .cancel || first("STATUS")?.value.trimmingCharacters(in: .whitespaces).uppercased() == "CANCELLED",
            moreEvents: moreEvents,
            ics: ics
        )
    }

    /// The calendar's own `METHOD`, uppercased; nil when it has none.
    public static func method(iCalendar text: String) -> String? {
        var depth: [String] = []
        for line in unfold(text) {
            guard let parsed = ContentLine(line) else { continue }
            switch parsed.name {
            case "BEGIN": depth.append(parsed.value.uppercased())
            case "END": if !depth.isEmpty { depth.removeLast() }
            case "METHOD" where depth == ["VCALENDAR"]:
                return parsed.value.trimmingCharacters(in: .whitespaces).uppercased()
            default: break
            }
        }
        return nil
    }

    // MARK: Lines

    /// One content line: `NAME;PARAM=VALUE;PARAM="quoted":value`.
    struct ContentLine {
        let name: String
        let params: [String: String]
        let value: String

        init?(_ line: String) {
            // The first ':' outside double quotes ends the name-and-parameters.
            var inQuotes = false
            var colon: String.Index?
            for index in line.indices {
                let ch = line[index]
                if ch == "\"" { inQuotes.toggle() }
                if ch == ":", !inQuotes { colon = index; break }
            }
            guard let colon else { return nil }
            let head = line[..<colon]
            value = String(line[line.index(after: colon)...])
            let pieces = split(head, on: ";")
            guard let rawName = pieces.first, !rawName.isEmpty else { return nil }
            name = rawName.uppercased()
            var params: [String: String] = [:]
            for piece in pieces.dropFirst() {
                let kv = piece.split(separator: "=", maxSplits: 1).map(String.init)
                guard kv.count == 2 else { continue }
                params[kv[0].uppercased()] = kv[1].replacingOccurrences(of: "\"", with: "")
            }
            self.params = params
        }
    }

    /// Split on a separator, ignoring separators inside double quotes.
    private static func split(_ text: Substring, on separator: Character) -> [String] {
        var parts: [String] = []
        var current = ""
        var inQuotes = false
        for ch in text {
            if ch == "\"" { inQuotes.toggle() }
            if ch == separator, !inQuotes {
                parts.append(current)
                current = ""
            } else {
                current.append(ch)
            }
        }
        parts.append(current)
        return parts
    }

    /// Join folded continuation lines (a line starting with a space or tab
    /// continues the previous one) and drop blank lines.
    static func unfold(_ text: String) -> [String] {
        var lines: [String] = []
        for raw in text.components(separatedBy: .newlines) {
            if let firstChar = raw.first, firstChar == " " || firstChar == "\t", !lines.isEmpty {
                lines[lines.count - 1] += raw.dropFirst()
            } else if !raw.isEmpty {
                lines.append(raw)
            }
        }
        return lines
    }

    /// RFC 5545 text unescaping: `\n` and `\N` to a newline, `\,` `\;` `\\` to
    /// the literal character.
    static func unescape(_ value: String) -> String {
        var result = ""
        var iterator = value.makeIterator()
        while let ch = iterator.next() {
            guard ch == "\\" else { result.append(ch); continue }
            switch iterator.next() {
            case "n"?, "N"?: result.append("\n")
            case let next?: result.append(next)
            case nil: break
            }
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Dates

    /// A date property's value as the invitation meant it: UTC as written, a
    /// day for a date value, an instant in a named or file-defined zone, and
    /// otherwise a wall-clock time with no zone. A nonexistent wall time takes
    /// the offset of the day before, an ambiguous one the first offset.
    static func resolve(_ value: String, tzid: String?, isDate: Bool, zones: ZoneRules) -> Moment? {
        let value = value.trimmingCharacters(in: .whitespaces)
        if let last = value.last, last == "Z" || last == "z" {
            guard let wall = ZoneRules.wallComponents(String(value.dropLast())),
                  let seconds = ZoneRules.wallSeconds(wall) else { return nil }
            return .at(Date(timeIntervalSince1970: TimeInterval(seconds)))
        }
        if isDate { return ZoneRules.dayComponents(value).map(Moment.day) }
        guard let wall = ZoneRules.wallComponents(value) else { return nil }
        let name = tzid?.trimmingCharacters(in: .whitespaces) ?? ""
        guard !name.isEmpty else { return .floating(wall) }
        let instant = timeZone(named: name).flatMap { zoneInstant(wall, in: $0) } ?? zones.instant(wall, tzid: name)
        return instant.map(Moment.at) ?? .floating(wall)
    }

    private static func shifted(_ moment: Moment, by seconds: TimeInterval) -> Moment? {
        switch moment {
        case .at(let date):
            return .at(date.addingTimeInterval(seconds))
        case .day(let components):
            return shiftedWall(components, by: seconds).map { Moment.day(DateComponents(year: $0.year, month: $0.month, day: $0.day)) }
        case .floating(let components):
            return shiftedWall(components, by: seconds).map(Moment.floating)
        }
    }

    private static func shiftedWall(_ components: DateComponents, by seconds: TimeInterval) -> DateComponents? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        guard let date = calendar.date(from: components) else { return nil }
        let moved = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date.addingTimeInterval(seconds))
        return DateComponents(year: moved.year, month: moved.month, day: moved.day, hour: moved.hour, minute: moved.minute, second: moved.second)
    }

    private static func zoneInstant(_ wall: DateComponents, in zone: TimeZone) -> Date? {
        guard let seconds = ZoneRules.wallSeconds(wall) else { return nil }
        let wallSeconds = TimeInterval(seconds)
        let before = zone.secondsFromGMT(for: Date(timeIntervalSince1970: wallSeconds - 86400))
        let after = zone.secondsFromGMT(for: Date(timeIntervalSince1970: wallSeconds + 86400))
        let holding = Set([before, after]).filter {
            zone.secondsFromGMT(for: Date(timeIntervalSince1970: wallSeconds - TimeInterval($0))) == $0
        }
        let offset = holding.max() ?? before
        return Date(timeIntervalSince1970: wallSeconds - TimeInterval(offset))
    }

    /// Resolve a TZID: an IANA identifier ignoring case, else a Windows name
    /// (with or without `tzone://Microsoft/`) through the CLDR table, else a
    /// vendor-prefixed path ("/mozilla.org/.../Europe/Berlin"), else nil.
    static func timeZone(named tzid: String) -> TimeZone? {
        let trimmed = tzid.trimmingCharacters(in: .whitespaces)
        if let zone = ianaZone(trimmed) { return zone }
        let prefix = "tzone://Microsoft/"
        let windows = trimmed.lowercased().hasPrefix(prefix.lowercased()) ? String(trimmed.dropFirst(prefix.count)) : trimmed
        if let iana = WindowsZones.table[windows.lowercased()], let zone = TimeZone(identifier: iana) { return zone }
        let parts = trimmed.split(separator: "/")
        for start in parts.indices.dropFirst() {
            if let zone = ianaZone(parts[start...].joined(separator: "/")) { return zone }
        }
        return nil
    }

    private static let ianaZones = Dictionary(
        TimeZone.knownTimeZoneIdentifiers.map { ($0.lowercased(), $0) },
        uniquingKeysWith: { first, _ in first }
    )

    private static func ianaZone(_ name: String) -> TimeZone? {
        ianaZones[name.lowercased()].flatMap { TimeZone(identifier: $0) } ?? TimeZone(identifier: name)
    }

    /// An RFC 5545 DURATION (`P1DT2H30M`, `PT45M`, `P2W`) in seconds.
    static func duration(_ value: String) -> TimeInterval? {
        var text = Substring(value.trimmingCharacters(in: .whitespaces).uppercased())
        var sign: Double = 1
        if text.hasPrefix("-") { sign = -1; text = text.dropFirst() } else if text.hasPrefix("+") { text = text.dropFirst() }
        guard text.hasPrefix("P") else { return nil }
        text = text.dropFirst()
        var total: Double = 0
        var number = ""
        var inTime = false
        for ch in text {
            if ch.isNumber { number.append(ch); continue }
            if ch == "T" { inTime = true; continue }
            guard let n = Double(number) else { return nil }
            number = ""
            switch ch {
            case "W": total += n * 7 * 86_400
            case "D": total += n * 86_400
            case "H" where inTime: total += n * 3_600
            case "M" where inTime: total += n * 60
            case "S" where inTime: total += n
            default: return nil
            }
        }
        return number.isEmpty ? sign * total : nil
    }

    // MARK: People

    private static func person(_ line: ContentLine) -> Invite.Attendee {
        let email = line.params["EMAIL"]?.trimmingCharacters(in: .whitespaces) ?? ""
        var address = email.isEmpty ? line.value.trimmingCharacters(in: .whitespaces) : email
        if address.prefix(7).lowercased() == "mailto:" { address = String(address.dropFirst(7)) }
        return Invite.Attendee(
            claimedName: line.params["CN"],
            address: address.trimmingCharacters(in: .whitespaces),
            status: line.params["PARTSTAT"].map(Invite.ParticipationStatus.init(raw:))
        )
    }

    // MARK: Recurrence

    /// A readable rendering of an RRULE: frequency, interval, weekdays, an
    /// ordinal for a monthly weekday, and the end by count or date.
    static func recurrence(_ rule: String, zone: TimeZone) -> String? {
        var fields: [String: String] = [:]
        for pair in rule.split(separator: ";") {
            let kv = pair.split(separator: "=", maxSplits: 1)
            guard kv.count == 2 else { continue }
            fields[kv[0].uppercased()] = String(kv[1]).uppercased()
        }
        guard let freq = fields["FREQ"] else { return nil }
        let interval = fields["INTERVAL"].flatMap(Int.init) ?? 1
        let days = fields["BYDAY"]?.split(separator: ",").map(String.init) ?? []

        var text: String
        switch freq {
        case "DAILY":
            text = interval == 1 ? "Daily" : "Every \(interval) days"
        case "WEEKLY":
            let names = days.compactMap { weekdayName($0.filter(\.isLetter)) }
            if Set(days) == ["MO", "TU", "WE", "TH", "FR"] {
                text = interval == 1 ? "Every weekday" : "Every \(interval) weeks on weekdays"
            } else {
                text = interval == 1 ? "Weekly" : "Every \(interval) weeks"
                if !names.isEmpty { text += " on " + list(names) }
            }
        case "MONTHLY":
            text = interval == 1 ? "Monthly" : "Every \(interval) months"
            if let day = days.first, let name = weekdayName(day.filter(\.isLetter)),
               let ordinal = Int(day.filter { $0.isNumber || $0 == "-" }) {
                text += " on the \(ordinalName(ordinal)) \(name)"
            } else if let monthDay = fields["BYMONTHDAY"].flatMap(Int.init) {
                text += " on day \(monthDay)"
            }
        case "YEARLY":
            text = interval == 1 ? "Yearly" : "Every \(interval) years"
        default:
            return nil
        }

        if let count = fields["COUNT"].flatMap(Int.init) {
            text += count == 1 ? ", once" : ", \(count) times"
        } else if let until = fields["UNTIL"],
                  let date = resolve(until, tzid: nil, isDate: until.count == 8, zones: ZoneRules.read([]))?.resolved(in: calendar(in: zone)) {
            let formatter = DateFormatter()
            formatter.dateStyle = .medium
            formatter.timeStyle = .none
            formatter.timeZone = zone
            text += " until \(formatter.string(from: date))"
        }
        return text
    }

    private static func calendar(in zone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }

    private static func weekdayName(_ code: String) -> String? {
        switch code {
        case "MO": "Monday"
        case "TU": "Tuesday"
        case "WE": "Wednesday"
        case "TH": "Thursday"
        case "FR": "Friday"
        case "SA": "Saturday"
        case "SU": "Sunday"
        default: nil
        }
    }

    private static func ordinalName(_ n: Int) -> String {
        switch n {
        case 1: "first"
        case 2: "second"
        case 3: "third"
        case 4: "fourth"
        case -1: "last"
        default: "\(n)th"
        }
    }

    private static func list(_ items: [String]) -> String {
        switch items.count {
        case 0: ""
        case 1: items[0]
        case 2: "\(items[0]) and \(items[1])"
        default: items.dropLast().joined(separator: ", ") + ", and " + items[items.count - 1]
        }
    }

    // MARK: Join link

    private static let meetingHosts = ["teams.microsoft.com", "teams.live.com", "zoom.us", "meet.google.com", "webex.com", "gotomeeting.com"]

    static func joinURL(in texts: [String]) -> URL? {
        guard let regex = try? NSRegularExpression(pattern: #"https://[^\s<>"']+"#, options: .caseInsensitive) else { return nil }
        for text in texts {
            for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let range = Range(match.range, in: text) else { continue }
                var candidate = String(text[range])
                while let last = candidate.last, ".,;:)]}>".contains(last) { candidate.removeLast() }
                guard let url = URL(string: candidate), let host = url.host?.lowercased(),
                      meetingHosts.contains(where: { host == $0 || host.hasSuffix("." + $0) }) else { continue }
                return url
            }
        }
        return nil
    }
}

extension Invite.Method {
    init(raw: String?) {
        switch raw?.trimmingCharacters(in: .whitespaces).uppercased() {
        case nil, "PUBLISH": self = .publish
        case "CANCEL": self = .cancel
        case "REPLY": self = .reply
        case "COUNTER": self = .counter
        default: self = .request
        }
    }
}

extension Invite.ParticipationStatus {
    init(raw: String) {
        switch raw.trimmingCharacters(in: .whitespaces).uppercased() {
        case "NEEDS-ACTION", "": self = .needsAction
        case "ACCEPTED": self = .accepted
        case "TENTATIVE": self = .tentative
        case "DECLINED": self = .declined
        case "DELEGATED": self = .delegated
        case let other: self = .other(other)
        }
    }
}
