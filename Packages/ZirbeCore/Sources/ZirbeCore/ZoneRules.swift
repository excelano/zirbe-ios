// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)
//
// The time zones an iCalendar file defines itself, in VTIMEZONE components:
// each STANDARD and DAYLIGHT observance with its yearly BYMONTH/BYDAY rule, so a
// TZID that no zone database names ("Custom", "Europe Custom") still resolves.
// Wall-clock times are handled as seconds counted as if the wall were UTC.

import Foundation

struct ZoneRules {
    struct Rule {
        let month: Int
        let ordinal: Int
        let weekday: Int
        let monthDays: [Int]
        let until: Int?

        static func parse(_ value: String) -> Rule? {
            var month: Int?
            var monthDays: [Int] = []
            var byDay: String?
            var until: Int?
            for part in value.split(separator: ";") {
                let pair = part.split(separator: "=", maxSplits: 1).map(String.init)
                guard pair.count == 2 else { continue }
                switch pair[0] {
                case "BYMONTH": month = Int(pair[1])
                case "BYDAY": byDay = pair[1]
                case "BYMONTHDAY": monthDays = pair[1].split(separator: ",").compactMap { Int($0) }
                case "UNTIL":
                    let end = pair[1].hasSuffix("Z") ? String(pair[1].dropLast()) : pair[1]
                    until = ZoneRules.wallSeconds(end) ?? ZoneRules.daySeconds(pair[1]).map { $0 + 86399 }
                default: break
                }
            }
            guard let month, let byDay, byDay.count >= 2,
                  let weekday = ["SU", "MO", "TU", "WE", "TH", "FR", "SA"].firstIndex(of: String(byDay.suffix(2)))
            else { return nil }
            let ordinalText = byDay.dropLast(2)
            let ordinal = ordinalText.isEmpty ? 1 : Int(ordinalText) ?? 0
            guard ordinal != 0 else { return nil }
            return Rule(month: month, ordinal: ordinal, weekday: weekday, monthDays: monthDays, until: until)
        }

        /// The day this rule lands on in `year`, as days since 1970-01-01. With
        /// BYMONTHDAY, the older way to write "the second Sunday", it is the first
        /// of those days that falls on the weekday; counted from the month's end
        /// when negative.
        func day(in year: Int) -> Int? {
            guard (1...12).contains(month) else { return nil }
            let first = ZoneRules.days(year, month, 1)
            let length = ZoneRules.daysInMonth(year, month)
            if !monthDays.isEmpty {
                return monthDays
                    .map { $0 > 0 ? $0 : length + $0 + 1 }
                    .filter { (1...length).contains($0) }
                    .sorted()
                    .map { first + $0 - 1 }
                    .first { ZoneRules.weekday(of: $0) == weekday }
            }
            if ordinal > 0 {
                let ahead = (weekday - ZoneRules.weekday(of: first) + 7) % 7
                let day = first + ahead + 7 * (ordinal - 1)
                return day < first + length ? day : nil
            }
            let last = first + length - 1
            let back = (ZoneRules.weekday(of: last) - weekday + 7) % 7
            return last - back - 7 * (-ordinal - 1)
        }
    }

    private struct Observance {
        var start = Int.min / 2
        var offsetFrom = 0
        var offsetTo = 0
        var rule: Rule?

        func onsets(year: Int) -> [Int] {
            var onsets = [start]
            guard let rule else { return onsets }
            let timeOfDay = ((start % 86400) + 86400) % 86400
            for year in [year - 1, year] {
                guard let day = rule.day(in: year) else { continue }
                let onset = day * 86400 + timeOfDay
                if onset > start, rule.until.map({ onset <= $0 }) ?? true { onsets.append(onset) }
            }
            return onsets
        }
    }

    private let zones: [(tzid: String, observances: [Observance])]

    static func read(_ lines: [InviteParser.ContentLine]) -> ZoneRules {
        var zones: [(tzid: String, observances: [Observance])] = []
        var tzid: String?
        var observances: [Observance] = []
        var current: Observance?
        for line in lines {
            let value = line.value.trimmingCharacters(in: .whitespaces)
            switch (line.name, value.uppercased()) {
            case ("BEGIN", "VTIMEZONE"):
                tzid = nil
                observances = []
            case ("END", "VTIMEZONE"):
                if let name = tzid { zones.append((name, observances)) }
                tzid = nil
                observances = []
            case ("BEGIN", "STANDARD"), ("BEGIN", "DAYLIGHT"):
                current = Observance()
            case ("END", "STANDARD"), ("END", "DAYLIGHT"):
                if let observance = current { observances.append(observance) }
                current = nil
            case ("TZID", _) where current == nil:
                tzid = value
            case ("DTSTART", _):
                if let start = wallSeconds(value) { current?.start = start }
            case ("TZOFFSETFROM", _):
                if let offset = offset(value) { current?.offsetFrom = offset }
            case ("TZOFFSETTO", _):
                if let offset = offset(value) { current?.offsetTo = offset }
            case ("RRULE", _):
                current?.rule = Rule.parse(value.uppercased())
            default: break
            }
        }
        return ZoneRules(zones: zones)
    }

    /// The instant of a wall-clock time in the named zone: the offset of the
    /// latest onset it has reached, the earlier zone offset before any.
    func instant(_ wall: DateComponents, tzid: String) -> Date? {
        guard let year = wall.year, let seconds = Self.wallSeconds(wall),
              let observances = zones.first(where: { $0.tzid.caseInsensitiveCompare(tzid) == .orderedSame })?.observances
        else { return nil }
        var applying: (onset: Int, observance: Observance)?
        for observance in observances {
            let gap = max(observance.offsetTo - observance.offsetFrom, 0)
            for onset in observance.onsets(year: year) where seconds >= onset + gap {
                if applying.map({ onset >= $0.onset }) ?? true { applying = (onset, observance) }
            }
        }
        guard let offset = applying?.observance.offsetTo ?? observances.first?.offsetFrom else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(seconds - offset))
    }

    // MARK: Wall-clock arithmetic

    static func wallSeconds(_ components: DateComponents) -> Int? {
        guard let year = components.year, let month = components.month, let day = components.day,
              let hour = components.hour, let minute = components.minute, let second = components.second
        else { return nil }
        return days(year, month, day) * 86400 + hour * 3600 + minute * 60 + second
    }

    /// `yyyyMMddTHHmmss`, nil unless it names a real wall-clock time.
    static func wallComponents(_ text: String) -> DateComponents? {
        let characters = Array(text)
        guard characters.count == 15, characters[8] == "T",
              let day = dayComponents(String(text.prefix(8))),
              let hour = number(characters[9..<11]), let minute = number(characters[11..<13]),
              let second = number(characters[13..<15]),
              hour < 24, minute < 60, second < 60
        else { return nil }
        return DateComponents(year: day.year, month: day.month, day: day.day, hour: hour, minute: minute, second: second)
    }

    /// `yyyyMMdd`, nil unless it names a real day.
    static func dayComponents(_ text: String) -> DateComponents? {
        let characters = Array(text)
        guard characters.count == 8, let year = number(characters[0..<4]),
              let month = number(characters[4..<6]), let day = number(characters[6..<8]),
              (1...12).contains(month), day >= 1, day <= daysInMonth(year, month)
        else { return nil }
        return DateComponents(year: year, month: month, day: day)
    }

    private static func wallSeconds(_ text: String) -> Int? {
        wallComponents(text).flatMap { wallSeconds($0) }
    }

    private static func daySeconds(_ text: String) -> Int? {
        guard let day = dayComponents(text), let year = day.year, let month = day.month, let dayOfMonth = day.day else { return nil }
        return days(year, month, dayOfMonth) * 86400
    }

    private static func number(_ digits: ArraySlice<Character>) -> Int? {
        digits.allSatisfy { $0.isASCII && $0.isNumber } ? Int(String(digits)) : nil
    }

    private static func offset(_ value: String) -> Int? {
        guard let signCharacter = value.first, let sign = ["+": 1, "-": -1][signCharacter] else { return nil }
        let digits = Array(value.dropFirst())
        guard digits.count == 4 || digits.count == 6,
              let hours = number(digits[0..<2]), let minutes = number(digits[2..<4])
        else { return nil }
        let seconds = digits.count == 6 ? number(digits[4..<6]) : 0
        guard let seconds else { return nil }
        return sign * (hours * 3600 + minutes * 60 + seconds)
    }

    private static func days(_ year: Int, _ month: Int, _ day: Int) -> Int {
        let shiftedYear = month <= 2 ? year - 1 : year
        let era = (shiftedYear >= 0 ? shiftedYear : shiftedYear - 399) / 400
        let yearOfEra = shiftedYear - era * 400
        let dayOfYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        return era * 146097 + dayOfEra - 719468
    }

    private static func daysInMonth(_ year: Int, _ month: Int) -> Int {
        let leap = (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
        return [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][month - 1]
    }

    /// 0 for Sunday, from days since 1970-01-01 (a Thursday).
    private static func weekday(of days: Int) -> Int {
        ((days + 4) % 7 + 7) % 7
    }
}
