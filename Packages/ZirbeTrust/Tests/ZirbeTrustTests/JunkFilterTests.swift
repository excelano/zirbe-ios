// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import XCTest
@testable import ZirbeTrust

extension Runners {
    static let junkText: Runner = { testCase, check in
        check.equal("output", JunkText.filterText(try testCase.string("input"), html: try testCase.bool("html")))
    }

    static let junkTokens: Runner = { testCase, check in
        let facts = JunkFacts(
            from: try testCase.optionalString("from"),
            replyTo: try testCase.optionalString("reply_to"),
            subject: try testCase.string("subject"),
            text: try testCase.string("text"),
            html: try testCase.bool("html"),
            list: try testCase.bool("list"),
            attachmentGroups: try testCase.strings("attachment_groups"),
            spamFlag: try testCase.bool("spam_flag"),
            spamScore: try testCase.field("spam_score").number
        )
        check.equal("tokens", JunkText.tokens(facts))
    }

    static let junkSpamFacts: Runner = { testCase, check in
        let headers = try testCase.field("headers").array?.map { pair -> (String, String) in
            let parts = pair.array?.compactMap(\.string) ?? []
            guard parts.count == 2 else { throw CaseError(description: "\(testCase.name).headers has a pair that is not two strings") }
            return (parts[0], parts[1])
        } ?? []
        let (flag, score) = JunkText.spamFacts(headers)
        check.equal("flag", flag)
        check.equal("score", score)
    }

    static let junkTraining: Runner = { testCase, check in
        var filter = try JunkVectors.filter(upTo: testCase.index, small: false)
        let changed = filter.train(key: try testCase.string("key"), tokens: try testCase.strings("tokens"), class: try JunkVectors.junkClass(testCase))
        check.equal("changed", changed)
        _ = try testCase.bool("small")
    }

    static let junkScores: Runner = { testCase, check in
        let small = try testCase.string("filter") == "small"
        let filter = try JunkVectors.filter(upTo: JunkVectors.training.count, small: small)
        let key = try testCase.string("key")
        let tokens = try testCase.strings("tokens")
        check.near("score", filter.score(tokens), within: 1e-9)
        check.equal("judges_junk", filter.judgesJunk(key: key, tokens: tokens))
    }
}

enum JunkVectors {
    static var training: [Case] { Vectors.shared.families["junk_training"] ?? [] }

    static func junkClass(_ testCase: Case) throws -> JunkClass {
        guard let value = JunkClass(rawValue: try testCase.string("class")) else {
            throw CaseError(description: "\(testCase.name).class is neither junk nor good")
        }
        return value
    }

    static func filter(upTo count: Int, small: Bool) throws -> JunkFilter {
        var filter = JunkFilter()
        for step in training.prefix(count) where try !small || step.bool("small") {
            filter.train(key: try step.string("key"), tokens: try step.strings("tokens"), class: try junkClass(step))
        }
        return filter
    }
}

final class JunkFilterTests: XCTestCase {
    func testTheVectorsExerciseAFilterThatIsReadyAndOneThatIsNot() throws {
        XCTAssertTrue(try JunkVectors.filter(upTo: JunkVectors.training.count, small: false).isReady)
        XCTAssertFalse(try JunkVectors.filter(upTo: JunkVectors.training.count, small: true).isReady)
    }

    func testAVerdictNeedsAReadyFilterAndNeverConvictsAMessageTrainedAsGood() throws {
        var filter = try JunkVectors.filter(upTo: JunkVectors.training.count, small: false)
        let tokens = ["claim", "prize", "subject:prize", "winner"]
        XCTAssertTrue(filter.judgesJunk(key: "id:new-1", tokens: tokens))
        filter.train(key: "id:new-1", tokens: tokens, class: .good)
        XCTAssertFalse(filter.judgesJunk(key: "id:new-1", tokens: tokens))
        XCTAssertFalse(try JunkVectors.filter(upTo: JunkVectors.training.count, small: true).judgesJunk(key: "id:new-1", tokens: tokens))
    }

    func testAMessageWithoutTokensIsNotTrained() throws {
        var filter = try JunkVectors.filter(upTo: JunkVectors.training.count, small: false)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let before = try encoder.encode(filter)
        XCTAssertFalse(filter.train(key: "id:new-1", tokens: [], class: .junk))
        XCTAssertFalse(filter.train(key: "id:junk-3", tokens: [], class: .good))
        XCTAssertNil(filter.trained(key: "id:new-1"))
        XCTAssertEqual(filter.trained(key: "id:junk-3"), .junk)
        XCTAssertEqual(try encoder.encode(filter), before)
    }

    func testAFilterSurvivesBeingEncodedAndDecoded() throws {
        let filter = try JunkVectors.filter(upTo: JunkVectors.training.count, small: false)
        let again = try JSONDecoder().decode(JunkFilter.self, from: JSONEncoder().encode(filter))
        let tokens = ["claim", "lunch", "prize", "thanks"]
        XCTAssertEqual(again.score(tokens), filter.score(tokens))
        XCTAssertEqual(again.isReady, filter.isReady)
        XCTAssertEqual(again.trained(key: "id:junk-3"), .junk)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        XCTAssertEqual(try encoder.encode(again), try encoder.encode(filter))
    }

    func testTokensThatDifferOnlyInCanonicalFormAreDifferentTokens() {
        var filter = JunkFilter()
        filter.train(key: "a", tokens: ["caf\u{E9}"], class: .junk)
        XCTAssertEqual(filter.score(["cafe\u{301}"]), 0.5)
        XCTAssertNotEqual(filter.score(["caf\u{E9}"]), 0.5)
        XCTAssertNil(filter.trained(key: "A"))
    }

    func testAMessageIsKeyedByItsIdOrByAHashOfWhatIdentifiesIt() {
        XCTAssertEqual(JunkFilter.messageKey(messageID: "<a@b>", from: "X", unixSeconds: 1, subject: "s"), "id:<a@b>")
        XCTAssertEqual(
            JunkFilter.messageKey(messageID: nil, from: "Ann@Example.COM", unixSeconds: 1_700_000_000, subject: "Hello"),
            "sha256:1ca1ba711e26df2504834cf0bccfd8c678a06c511f16a062dbb29e5eb03dd6dd"
        )
        XCTAssertEqual(
            JunkFilter.messageKey(messageID: nil, from: nil, unixSeconds: -5, subject: ""),
            "sha256:" + String(decoding: hexOf(Digest.sha256(Array("\n-5\n".utf8))), as: UTF8.self)
        )
        XCTAssertEqual(
            JunkFilter.messageKey(messageID: nil, from: "A", unixSeconds: 0, subject: ""),
            JunkFilter.messageKey(messageID: nil, from: "a", unixSeconds: 0, subject: "")
        )
    }

    func testTheLogarithmAndExponentialMatchKnownValues() {
        let known: [(Double, Double)] = [
            (JunkMath.ln(2), 0.6931471805599453),
            (JunkMath.ln(10), 2.302585092994046),
            (JunkMath.exp(-1), 0.36787944117144233),
            (JunkMath.exp(-700), 9.859676543759770e-305),
        ]
        for (actual, expected) in known {
            XCTAssertLessThanOrEqual(abs(actual - expected) / expected, 1e-14, "\(actual) vs \(expected)")
        }
        XCTAssertEqual(JunkMath.ln(1), 0)
        XCTAssertEqual(JunkMath.exp(0), 1)
        XCTAssertEqual(JunkMath.ln(0), -.infinity)
        XCTAssertTrue(JunkMath.ln(-1).isNaN)
        XCTAssertTrue(JunkMath.ln(.nan).isNaN)
    }

    func testAFilterWithANegativeCountDoesNotDecode() throws {
        let negativeTotal = Data(#"{"junk":-1,"good":0,"counts":[],"trained":[]}"#.utf8)
        let negativeCount = Data(#"{"junk":1,"good":0,"counts":[{"token":"a","junk":-1,"good":0}],"trained":[]}"#.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(JunkFilter.self, from: negativeTotal))
        XCTAssertThrowsError(try JSONDecoder().decode(JunkFilter.self, from: negativeCount))
    }

    private func hexOf(_ bytes: [UInt8]) -> [UInt8] {
        let digits = Array("0123456789abcdef".utf8)
        return bytes.flatMap { [digits[Int($0 >> 4)], digits[Int($0 & 0x0F)]] }
    }
}
