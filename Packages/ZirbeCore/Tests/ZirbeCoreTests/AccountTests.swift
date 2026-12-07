// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import XCTest
@testable import ZirbeCore

final class AccountTests: XCTestCase {
    func testOwnsAgreesWithTheTrustAccount() {
        let account = Account(emailAddress: "ana@example.com", imapHost: "imap.example.com", smtpHost: "smtp.example.com", aliases: ["äna@example.com"])
        for address in [" Ana@Example.COM ", "ana@example.com.", "ÄNA@example.com", "äna@example.com", "bob@example.com"] {
            XCTAssertEqual(account.owns(address), account.trustAccount.owns(address), address)
        }
    }
}
