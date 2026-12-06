// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)
//
// The parser against real invites, dumped from a mailbox by scripts/ics-dump.sh
// and redacted (addresses to numbered placeholders, names to "Person N", the
// venue and street changed). Where InviteParserTests pins each rule with a
// hand-shaped fixture, these pin what Outlook and Google actually send.

import XCTest
@testable import ZirbeCore

final class InviteFixtureTests: XCTestCase {
    private let chicago = TimeZone(identifier: "America/Chicago")!

    private func fixture(_ name: String) throws -> Invite {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "ics", subdirectory: "Fixtures/Invites"))
        let text = try String(contentsOf: url, encoding: .utf8)
        return try XCTUnwrap(InviteParser.parse(iCalendar: text, defaultTimeZone: .init(identifier: "UTC")!))
    }

    private func instant(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = chicago
        return calendar.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi))!
    }

    func testOutlookInviteInWindowsCentralTime() throws {
        let invite = try fixture("outlook-request-seq0")
        XCTAssertEqual(invite.method, .request)
        XCTAssertEqual(invite.sequence, 0)
        XCTAssertEqual(invite.summary, "Lunch")
        XCTAssertEqual(invite.location, "TBD")
        XCTAssertEqual(invite.start, .at(instant(2026, 9, 8, 11, 30)), "Central Standard Time resolves to America/Chicago")
        XCTAssertEqual(invite.end, .at(instant(2026, 9, 8, 12, 45)))
        XCTAssertEqual(invite.timeZoneID, "America/Chicago")
        XCTAssertEqual(invite.organizer?.claimedName, "Person 1")
        XCTAssertEqual(invite.attendees.count, 1)
        XCTAssertEqual(invite.attendees.first?.status, .needsAction)
        XCTAssertNil(invite.joinURL, "an empty X-MICROSOFT-SKYPETEAMSMEETINGURL is no link")
    }

    func testOutlookUpdatesShareTheUIDAndRaiseTheSequence() throws {
        let first = try fixture("outlook-request-seq0")
        let second = try fixture("outlook-request-seq1")
        let third = try fixture("outlook-request-seq2")
        XCTAssertEqual(first.uid, second.uid)
        XCTAssertEqual(second.uid, third.uid)
        XCTAssertEqual([first.sequence, second.sequence, third.sequence], [0, 1, 2])
        XCTAssertEqual(second.location?.hasPrefix("Harbor Grill"), true, "the first update added a venue")
        XCTAssertEqual(third.start, .at(instant(2026, 9, 9, 11, 30)), "the second update moved the day")
        XCTAssertEqual(third.end, .at(instant(2026, 9, 9, 13, 15)))
    }

    func testOutlookTeamsInviteCarriesTheJoinLink() throws {
        let invite = try fixture("outlook-teams-request")
        XCTAssertEqual(invite.location, "Microsoft Teams Meeting")
        XCTAssertEqual(invite.joinURL?.host, "teams.microsoft.com")
        XCTAssertEqual(invite.joinURL?.path.hasPrefix("/l/meetup-join/"), true)
        XCTAssertEqual(invite.description?.contains("Microsoft Teams meeting"), true)
    }

    func testGoogleWeeklyInvite() throws {
        let invite = try fixture("google-request-weekly")
        XCTAssertEqual(invite.summary, "test recurring from Google")
        XCTAssertEqual(invite.recurrence, "Weekly on Wednesday")
        XCTAssertEqual(invite.timeZoneID, "America/Chicago", "Google sends an Olson TZID")
        XCTAssertEqual(invite.start, .at(instant(2026, 9, 9, 15, 15)))
        XCTAssertEqual(invite.uid.hasSuffix("@google.com"), true, "Google UIDs look like addresses and must survive redaction")
        XCTAssertEqual(invite.organizer?.address, "user1@gmail.com")
    }
}

extension InviteFixtureTests {
    private func invitation(_ name: String) throws -> Invite {
        let calendar = try XCTUnwrap(FixtureMessage.load(name).body.calendar, "\(name) carries a calendar part")
        return try XCTUnwrap(InviteParser.parse(iCalendar: calendar), name)
    }

    private func check(
        _ name: String, uid: String, method: Invite.Method, sequence: Int, organizer: String?, start: String,
        file: StaticString = #filePath, line: UInt = #line
    ) throws {
        let invite = try invitation(name)
        XCTAssertEqual(invite.uid, uid, name, file: file, line: line)
        XCTAssertEqual(invite.method, method, name, file: file, line: line)
        XCTAssertEqual(invite.sequence, sequence, name, file: file, line: line)
        XCTAssertEqual(invite.organizer?.address, organizer, name, file: file, line: line)
        XCTAssertEqual(invite.start, .at(try XCTUnwrap(ISO8601DateFormatter().date(from: start))), name, file: file, line: line)
    }

    func testCPanelInvitation() throws {
        try check("cpanel-invitation", uid: "x19f18f61f4ae93c6", method: .request, sequence: 1,
                  organizer: "organizer-cpanel@example.com", start: "2026-12-15T17:00:00Z")
    }

    func testCPanelWeekly() throws {
        try check("cpanel-weekly", uid: "xfaa61dd569d7603c", method: .request, sequence: 1,
                  organizer: "organizer-cpanel@example.com", start: "2026-12-16T16:00:00Z")
    }

    func testExchangeCancelledOccurrence() throws {
        try check("exchange-cancelled-occurrence", uid: "xa7c452e683bdf4bf", method: .cancel, sequence: 2,
                  organizer: "exchange-user@example.com", start: "2026-12-18T16:00:00Z")
        let invite = try invitation("exchange-cancelled-occurrence")
        XCTAssertEqual(invite.recurrenceID, .at(try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-18T16:00:00Z"))))
        XCTAssertTrue(invite.isCancelled)
    }

    func testExchangeInvitation() throws {
        try check("exchange-invitation", uid: "xa9c003ae6ce2eee1", method: .request, sequence: 1,
                  organizer: "exchange-user@example.com", start: "2026-12-11T16:00:00Z")
    }

    func testExchangeReply() throws {
        try check("exchange-reply", uid: "x214d61b5a8aa866e", method: .reply, sequence: 0,
                  organizer: nil, start: "2026-12-03T15:00:00Z")
        let invite = try invitation("exchange-reply")
        XCTAssertEqual(invite.answer(from: "exchange-user@example.com")?.status, .accepted)
    }

    func testExchangeWeekly() throws {
        try check("exchange-weekly", uid: "xa7c452e683bdf4bf", method: .request, sequence: 1,
                  organizer: "exchange-user@example.com", start: "2026-12-11T16:00:00Z")
    }

    func testGoogleInvitation() throws {
        try check("google-invitation", uid: "c44ef37cgme1gh6c0jrm05cab0@example.com", method: .request, sequence: 0,
                  organizer: "calendar-google@example.com", start: "2026-12-20T15:00:00Z")
    }

    func testGoogleMovedCancellation() throws {
        try check("google-moved-cancellation", uid: "c44ef37cgme1gh6c0jrm05cab0@example.com", method: .cancel, sequence: 1,
                  organizer: "other-calendar-google@example.com", start: "2026-12-20T15:00:00Z")
    }

    func testGoogleMovedUpdate() throws {
        try check("google-moved-update", uid: "c44ef37cgme1gh6c0jrm05cab0@example.com", method: .request, sequence: 0,
                  organizer: "other-calendar-google@example.com", start: "2026-12-20T15:00:00Z")
    }

    func testGoogleWebInvitation() throws {
        try check("google-web-invitation", uid: "14co4d4hinj27q39d3uaaf85ft@example.com", method: .request, sequence: 0,
                  organizer: "organizer-google-web@example.com", start: "2026-12-01T18:00:00Z")
    }

    func testICloudCancellation() throws {
        try check("icloud-cancellation", uid: "xb5502233190ae957", method: .cancel, sequence: 1,
                  organizer: "organizer-icloud@example.com", start: "2026-12-17T16:00:00Z")
    }

    func testICloudInvitation() throws {
        try check("icloud-invitation", uid: "xb5502233190ae957", method: .request, sequence: 0,
                  organizer: "organizer-icloud@example.com", start: "2026-12-17T16:00:00Z")
    }

    func testOutlookInvitation() throws {
        try check("outlook-invitation", uid: "xec4d31499df0a0b0", method: .request, sequence: 1,
                  organizer: "organizer-outlook@example.com", start: "2026-12-01T17:00:00Z")
    }

    func testOutlookSentAnswer() throws {
        try check("outlook-sent-answer", uid: "xec4d31499df0a0b0", method: .reply, sequence: 1,
                  organizer: "organizer-outlook@example.com", start: "2026-12-01T17:00:00Z")
        let (envelope, _) = try FixtureMessage.load("outlook-sent-answer")
        XCTAssertEqual(envelope.messageID, "<answer-outlook-invitation@example.org>")
        XCTAssertEqual(envelope.from, "Me Example <me@example.org>")
    }

    func testProtonInvitation() throws {
        try check("proton-invitation", uid: "l--eCmjLrgJl24cMy7CDwquzkoGP@example.com", method: .request, sequence: 0,
                  organizer: "organizer-proton@example.com", start: "2026-12-01T20:00:00Z")
    }

    func testPublishSignup() throws {
        try check("publish-signup", uid: "signup-slot-4821@example.com", method: .publish, sequence: 0,
                  organizer: nil, start: "2027-01-09T13:30:00Z")
    }

    func testAFixtureEnvelopeCarriesItsHeaders() throws {
        let (envelope, body) = try FixtureMessage.load("exchange-invitation")
        XCTAssertEqual(envelope.subject, "Unitempo M11 from Microsoft")
        XCTAssertEqual(envelope.to, ["\"me@example.org\" <me@example.org>"])
        XCTAssertEqual(envelope.date, ISO8601DateFormatter().date(from: "2026-11-23T19:42:25Z"))
        XCTAssertEqual(envelope.messageID, "<x02483b783cd3abb0@example.com>")
        XCTAssertEqual(envelope.parts.first?.calendar, body.calendar)
    }
}
