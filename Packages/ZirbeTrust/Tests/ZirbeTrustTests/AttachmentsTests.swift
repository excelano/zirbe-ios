// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import Foundation
import XCTest
@testable import ZirbeTrust

extension Runners {
    static let attachmentsByName: Runner = { testCase, check in
        let name = try testCase.string("name")
        let verdict = Attachments.byName(name, mime: try testCase.string("mime"))
        check.equal("group", verdict.group.key)
        check.equal("reason", verdict.reason.rawValue)
        check.equal("text", verdict.text)
        check.equal("misleading", Attachments.misleading(name))
        check.equal("disk_name", Attachments.diskName(name))
        check.equal("real_extension", Attachments.realExtension(name))
        check.equal("hidden_type", Attachments.hiddenType(name))
        check.equal("shown_name", Attachments.shownName(name))
    }

    static let attachmentsByBytes: Runner = { testCase, check in
        guard let bytes = Data(base64Encoded: try testCase.string("bytes")) else {
            throw CaseError(description: "\(testCase.name).bytes is not base64")
        }
        let verdict = Attachments.byBytes(try testCase.string("name"), mime: try testCase.string("mime"), bytes: Array(bytes))
        check.equal("group", verdict.group.key)
        check.equal("reason", verdict.reason.rawValue)
        check.equal("inside", verdict.inside)
        check.equal("text", verdict.text)
    }
}

final class AttachmentsTests: XCTestCase {
    func testEveryReasonHasATextAndAGroupFromTheTables() {
        for reason in AttachmentReason.allCases {
            XCTAssertFalse(reason.text.isEmpty, reason.rawValue)
        }
        XCTAssertEqual(AttachmentReason.windowsProgram.group, .program)
        XCTAssertEqual(AttachmentReason.encrypted.group, .risky)
        XCTAssertEqual(AttachmentReason.webPage.group, .webPage)
        XCTAssertEqual(AttachmentReason.ordinary.group, .ordinary)
    }

    func testGroupsRankFromOrdinaryToProgram() {
        XCTAssertEqual(AttachmentGroup.allCases.sorted(), [.ordinary, .risky, .webPage, .program])
    }

    func testBytesNeverLowerTheGroupANameGives() {
        XCTAssertEqual(Attachments.byBytes("setup.exe", mime: "", bytes: Array("%PDF-1.7".utf8)).group, .program)
        XCTAssertEqual(Attachments.byBytes("invoice.pdf", mime: "", bytes: [0x4D, 0x5A]).group, .program)
    }
}
