// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)
//
// Time resolution by the rules desktop follows: UTC as written, IANA and
// Windows names ignoring case, the file's own VTIMEZONE rules, days, and
// wall-clock times that stay floating.

import XCTest
@testable import ZirbeCore

final class ZoneTests: XCTestCase {
    private func utc(_ text: String) -> Moment {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm"
        return .at(formatter.date(from: text)!)
    }

    private func utcDate(_ year: Int, _ month: Int, _ day: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }

    private func wall(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) -> DateComponents {
        DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: 0)
    }

    private func rules(_ text: String) -> ZoneRules {
        ZoneRules.read(text.split(separator: "\n").compactMap { InviteParser.ContentLine(String($0)) })
    }

    private func zoned(_ value: String, _ tzid: String) -> Moment? {
        InviteParser.resolve(value, tzid: tzid, isDate: false, zones: rules(""))
    }

    func testUTCIsAsWritten() {
        XCTAssertEqual(InviteParser.resolve("20261203T160000Z", tzid: nil, isDate: false, zones: rules("")), utc("2026-12-03T16:00"))
    }

    func testAnIANAZone() {
        XCTAssertEqual(zoned("20261202T130000", "America/Chicago"), utc("2026-12-02T19:00"))
    }

    func testAnIANANameIgnoresCase() {
        XCTAssertEqual(zoned("20261202T130000", "america/chicago"), utc("2026-12-02T19:00"))
    }

    func testADarwinAliasResolves() {
        XCTAssertEqual(zoned("20261202T130000", "US/Pacific"), utc("2026-12-02T21:00"))
    }

    func testAnIANAZoneGapAndOverlap() {
        XCTAssertEqual(zoned("20260308T023000", "America/Chicago"), utc("2026-03-08T08:30"), "a time in the gap takes the offset of the day before")
        XCTAssertEqual(zoned("20261101T013000", "America/Chicago"), utc("2026-11-01T06:30"), "an ambiguous time takes the first offset")
    }

    func testAWindowsZoneWithoutAVTimezone() {
        let cases = [
            ("Central Standard Time", "20261202T130000", "2026-12-02T19:00"),
            ("Central Standard Time", "20260715T090000", "2026-07-15T14:00"),
            ("W. Europe Standard Time", "20260715T090000", "2026-07-15T07:00"),
            ("India Standard Time", "20260225T210000", "2026-02-25T15:30"),
            ("tzone://Microsoft/Utc", "20261214T170000", "2026-12-14T17:00"),
            ("central standard time", "20261202T130000", "2026-12-02T19:00"),
        ]
        for (tzid, value, expected) in cases {
            XCTAssertEqual(zoned(value, tzid), utc(expected), "\(tzid) \(value)")
        }
    }

    func testAVendorPathResolvesToItsZone() {
        XCTAssertEqual(zoned("20261002T100000", "/mozilla.org/20050126_1/Europe/Berlin"), utc("2026-10-02T08:00"))
    }

    func testAnOtherZoneFollowsItsVTimezone() {
        let zones = rules("""
        BEGIN:VTIMEZONE
        TZID:Fixed
        BEGIN:STANDARD
        DTSTART:16010101T000000
        TZOFFSETFROM:+0530
        TZOFFSETTO:+0530
        END:STANDARD
        END:VTIMEZONE
        BEGIN:VTIMEZONE
        TZID:Custom
        BEGIN:STANDARD
        DTSTART:16010101T020000
        TZOFFSETFROM:-0500
        TZOFFSETTO:-0600
        RRULE:FREQ=YEARLY;INTERVAL=1;BYDAY=1SU;BYMONTH=11
        END:STANDARD
        BEGIN:DAYLIGHT
        DTSTART:16010101T020000
        TZOFFSETFROM:-0600
        TZOFFSETTO:-0500
        RRULE:FREQ=YEARLY;INTERVAL=1;BYDAY=2SU;BYMONTH=3
        END:DAYLIGHT
        END:VTIMEZONE
        BEGIN:VTIMEZONE
        TZID:Europe Custom
        BEGIN:STANDARD
        DTSTART:16010101T030000
        TZOFFSETFROM:+0200
        TZOFFSETTO:+0100
        RRULE:FREQ=YEARLY;INTERVAL=1;BYDAY=-1SU;BYMONTH=10
        END:STANDARD
        BEGIN:DAYLIGHT
        DTSTART:16010101T020000
        TZOFFSETFROM:+0100
        TZOFFSETTO:+0200
        RRULE:FREQ=YEARLY;INTERVAL=1;BYDAY=-1SU;BYMONTH=3
        END:DAYLIGHT
        END:VTIMEZONE
        """)
        func at(_ tzid: String, _ value: String) -> Moment? {
            InviteParser.resolve(value, tzid: tzid, isDate: false, zones: zones)
        }
        XCTAssertEqual(at("Fixed", "20261201T120000"), utc("2026-12-01T06:30"))
        XCTAssertEqual(at("Custom", "20260308T120000"), utc("2026-03-08T17:00"))
        XCTAssertEqual(at("Custom", "20260307T120000"), utc("2026-03-07T18:00"))
        XCTAssertEqual(at("Custom", "20261101T013000"), utc("2026-11-01T06:30"), "an ambiguous time takes the first offset")
        XCTAssertEqual(at("Custom", "20261101T120000"), utc("2026-11-01T18:00"))
        XCTAssertEqual(at("Custom", "20260308T023000"), utc("2026-03-08T08:30"), "a time in the gap takes the offset of the day before")
        XCTAssertEqual(at("Europe Custom", "20260329T120000"), utc("2026-03-29T10:00"))
        XCTAssertEqual(at("Europe Custom", "20261025T120000"), utc("2026-10-25T11:00"))
    }

    func testARetiredRuleStopsAtItsUntil() {
        let zones = rules("""
        BEGIN:VTIMEZONE
        TZID:Old US
        BEGIN:STANDARD
        DTSTART:16010101T020000
        TZOFFSETFROM:-0500
        TZOFFSETTO:-0600
        RRULE:FREQ=YEARLY;BYDAY=-1SU;BYMONTH=10;UNTIL=20061029T070000Z
        END:STANDARD
        BEGIN:STANDARD
        DTSTART:20071104T020000
        TZOFFSETFROM:-0500
        TZOFFSETTO:-0600
        RRULE:FREQ=YEARLY;BYDAY=1SU;BYMONTH=11;
        END:STANDARD
        BEGIN:DAYLIGHT
        DTSTART:16010101T020000
        TZOFFSETFROM:-0600
        TZOFFSETTO:-0500
        RRULE:FREQ=YEARLY;BYDAY=1SU;BYMONTH=4;UNTIL=20060402T080000Z
        END:DAYLIGHT
        BEGIN:DAYLIGHT
        DTSTART:20070311T020000
        TZOFFSETFROM:-0600
        TZOFFSETTO:-0500
        RRULE:FREQ=YEARLY;BYDAY=2SU;BYMONTH=3
        END:DAYLIGHT
        END:VTIMEZONE
        """)
        XCTAssertEqual(InviteParser.resolve("20261028T120000", tzid: "Old US", isDate: false, zones: zones), utc("2026-10-28T17:00"))
    }

    func testAnUnknownZoneIsWallClock() {
        XCTAssertEqual(zoned("20261201T120000", "Mars/Olympus_Mons"), .floating(wall(2026, 12, 1, 12, 0)))
    }

    func testNoTZIDIsFloating() {
        XCTAssertEqual(InviteParser.resolve("20261201T120000", tzid: nil, isDate: false, zones: rules("")), .floating(wall(2026, 12, 1, 12, 0)))
    }

    func testAnEmptyTZIDIsFloating() {
        XCTAssertEqual(zoned("20261201T120000", "  "), .floating(wall(2026, 12, 1, 12, 0)))
    }

    func testADateValueIsADay() {
        XCTAssertEqual(
            InviteParser.resolve("20261126", tzid: nil, isDate: true, zones: rules("")),
            .day(DateComponents(year: 2026, month: 11, day: 26))
        )
    }

    func testAMalformedValueIsNil() {
        let zones = rules("")
        XCTAssertNil(InviteParser.resolve("tomorrow", tzid: nil, isDate: false, zones: zones))
        XCTAssertNil(InviteParser.resolve("20261301T000000", tzid: "America/Chicago", isDate: false, zones: zones))
        XCTAssertNil(InviteParser.resolve("2026-11-26", tzid: nil, isDate: true, zones: zones))
    }

    func testARuleWithMonthDaysPicksTheWeekdayAmongThem() throws {
        let second = try XCTUnwrap(ZoneRules.Rule.parse("FREQ=YEARLY;BYMONTH=3;BYDAY=SU;BYMONTHDAY=8,9,10,11,12,13,14"))
        XCTAssertEqual(second.day(in: 2026).map { Date(timeIntervalSince1970: TimeInterval($0 * 86400)) }, utcDate(2026, 3, 8))
        let last = try XCTUnwrap(ZoneRules.Rule.parse("FREQ=YEARLY;BYMONTH=10;BYDAY=SU;BYMONTHDAY=-7,-6,-5,-4,-3,-2,-1"))
        XCTAssertEqual(last.day(in: 2026).map { Date(timeIntervalSince1970: TimeInterval($0 * 86400)) }, utcDate(2026, 10, 25))
    }

    func testAnOrdinalPastTheMonthHasNoDay() throws {
        let february = try XCTUnwrap(ZoneRules.Rule.parse("FREQ=YEARLY;BYMONTH=2;BYDAY=5SU"))
        XCTAssertNil(february.day(in: 2026))
        let november = try XCTUnwrap(ZoneRules.Rule.parse("FREQ=YEARLY;BYMONTH=11;BYDAY=5SU"))
        XCTAssertEqual(november.day(in: 2026).map { Date(timeIntervalSince1970: TimeInterval($0 * 86400)) }, utcDate(2026, 11, 29))
    }

    func testAFloatingTimeReadsTheSameOnTheClockInAnyZone() throws {
        let moment = Moment.floating(wall(2026, 12, 1, 14, 0))
        for identifier in ["America/Chicago", "Asia/Tokyo"] {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = try XCTUnwrap(TimeZone(identifier: identifier))
            let date = try XCTUnwrap(moment.resolved(in: calendar))
            XCTAssertEqual(calendar.component(.hour, from: date), 14, identifier)
            XCTAssertEqual(calendar.component(.day, from: date), 1, identifier)
        }
    }

    func testADayStartsAtMidnightInTheCalendarsZone() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        let date = try XCTUnwrap(Moment.day(DateComponents(year: 2026, month: 11, day: 26)).resolved(in: calendar))
        XCTAssertEqual(calendar.dateComponents([.year, .month, .day, .hour], from: date), DateComponents(year: 2026, month: 11, day: 26, hour: 0))
    }

    func testAnInstantResolvesToItself() {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(Moment.at(date).resolved(in: Calendar(identifier: .gregorian)), date)
    }

    func testAMomentSurvivesEncoding() throws {
        let moments: [Moment] = [.at(Date(timeIntervalSince1970: 1_800_000_000)), .day(DateComponents(year: 2026, month: 11, day: 26)), .floating(wall(2026, 12, 1, 14, 0))]
        for moment in moments {
            let decoded = try JSONDecoder().decode(Moment.self, from: JSONEncoder().encode(moment))
            XCTAssertEqual(decoded, moment)
        }
    }

    func testTheWindowsTableIsGeneratedInLowerCase() {
        XCTAssertEqual(WindowsZones.table["central standard time"], "America/Chicago")
        XCTAssertEqual(WindowsZones.table.count, 139)
        XCTAssertTrue(WindowsZones.table.keys.allSatisfy { $0 == $0.lowercased() })
    }
}
