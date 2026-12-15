// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import XCTest
@testable import ZirbeTrust

enum Runners {
    static let run: [String: Runner] = [
        "addresses": addresses,
        "attachments_by_bytes": attachmentsByBytes,
        "attachments_by_name": attachmentsByName,
        "broad_reasons": broadReasons,
        "design": design,
        "homes": homes,
        "hosts": hosts,
        "link_warning_texts": linkWarningTexts,
        "junk_scores": junkScores,
        "junk_spam_facts": junkSpamFacts,
        "junk_text": junkText,
        "junk_tokens": junkTokens,
        "junk_training": junkTraining,
        "links": links,
        "list_conversations": listConversations,
        "list_titles": listTitles,
        "look_alike": lookAlike,
        "name_warnings": nameWarnings,
        "names_site": namesSite,
        "normalization": normalization,
        "one_edit": oneEdit,
        "receipts": receipts,
        "sender_warnings": senderWarnings,
        "site_matches": siteMatches,
        "sites": sites,
        "subjects": subjects,
        "texts": texts,
        "trackers_by_url": trackersByUrl,
        "trackers_declared": trackersDeclared,
        "url_hosts": urlHosts,
        "warning_texts": warningTexts,
    ]

    static let inputs: [String: Set<String>] = [
        "addresses": ["address"],
        "attachments_by_bytes": ["bytes", "label", "mime", "name"],
        "attachments_by_name": ["mime", "name"],
        "broad_reasons": ["broad"],
        "design": ["html"],
        "homes": ["address", "aliases", "held", "messages"],
        "hosts": ["host"],
        "link_warning_texts": ["host"],
        "junk_scores": ["filter", "key", "tokens"],
        "junk_spam_facts": ["headers"],
        "junk_text": ["html", "input"],
        "junk_tokens": ["attachment_groups", "from", "html", "list", "reply_to", "spam_flag", "spam_score", "subject", "text"],
        "junk_training": ["class", "key", "small", "tokens"],
        "links": ["approved", "claimed", "href", "targets", "text", "vouched"],
        "list_conversations": ["account", "messages", "name", "people"],
        "list_titles": ["deciding", "id", "name", "posted_from"],
        "look_alike": ["domain", "targets"],
        "name_warnings": ["address", "name"],
        "names_site": ["host", "text"],
        "normalization": ["text"],
        "one_edit": ["a", "b"],
        "receipts": ["received"],
        "sender_warnings": ["account", "known", "messages", "mine", "name", "own", "targets", "written_to"],
        "site_matches": ["entry", "host"],
        "sites": ["approved", "host", "vouched"],
        "subjects": ["subject"],
        "texts": ["text"],
        "trackers_by_url": ["addresses", "url"],
        "trackers_declared": ["height", "hidden", "style", "width"],
        "url_hosts": ["url"],
        "warning_texts": ["brand", "domain", "from", "like"],
    ]

    static let checkedLater: [String: Set<String>] = [:]

    static let pending: Set<String> = []
}

final class VectorTests: XCTestCase {
    private let vectors = Vectors.shared

    func testNoFamilyIsPending() {
        XCTAssertTrue(Runners.pending.isEmpty, "pending families: \(Runners.pending.sorted())")
    }

    func testEveryVectorFamilyIsCoveredOrPending() {
        let families = Set(vectors.families.keys)
        let run = Set(Runners.run.keys)
        let uncovered = families.subtracting(run).subtracting(Runners.pending)
        let both = run.intersection(Runners.pending)
        let unknown = run.union(Runners.pending).subtracting(families)
        XCTAssertTrue(uncovered.isEmpty, "families with no runner and not pending: \(uncovered.sorted())")
        XCTAssertTrue(both.isEmpty, "families both run and pending: \(both.sorted())")
        XCTAssertTrue(unknown.isEmpty, "runners or pending families the cases do not have: \(unknown.sorted())")
    }

    func testEveryRunFamilyAgreesWithTheDesktop() {
        for (family, runner) in Runners.run.sorted(by: { $0.key < $1.key }) {
            let cases = vectors.families[family] ?? []
            let failures = Outcome(cases, runner).failures
            guard !failures.isEmpty else { continue }
            let shown = failures.prefix(25).joined(separator: "\n")
            let more = failures.count > 25 ? "\n... and \(failures.count - 25) more" : ""
            XCTFail("\(family): \(failures.count) checks fail across \(cases.count) cases\n\(shown)\(more)")
        }
    }

    func testEveryFieldOfARunFamilyIsCheckedAnInputOrCheckedLater() {
        for (family, runner) in Runners.run.sorted(by: { $0.key < $1.key }) {
            let cases = vectors.families[family] ?? []
            let outcome = Outcome(cases, runner)
            let checked = outcome.checked
            let fields = Set(cases.flatMap(\.fields.keys))
            let inputs = Runners.inputs[family] ?? []
            let later = Runners.checkedLater[family] ?? []
            let unchecked = outcome.unchecked(passing: inputs.union(later))
            XCTAssertTrue(unchecked.isEmpty, "\(family) fields neither checked, input nor checked later: \(unchecked.prefix(25))")
            let stale = checked.intersection(later.union(inputs))
            XCTAssertTrue(stale.isEmpty, "\(family) fields checked and also listed as input or later: \(stale.sorted())")
            let unknown = inputs.union(later).subtracting(fields)
            XCTAssertTrue(unknown.isEmpty, "\(family) lists fields its cases do not have: \(unknown.sorted())")
        }
        let listed = Set(Runners.inputs.keys).union(Runners.checkedLater.keys)
        XCTAssertTrue(listed.isSubset(of: Runners.run.keys), "fields listed for families with no runner: \(listed.subtracting(Runners.run.keys).sorted())")
    }

    func testAMissingFieldFailsItsCaseAndTheRunGoesOn() throws {
        let data = Data(#"{"generator":"g","unicode":"u","target_sets":{},"sample":[{"text":"a","upper":"A"},{"upper":"B"},{"text":1,"upper":"C"}]}"#.utf8)
        let cases = try XCTUnwrap(Vectors(data: data).families["sample"])
        let runner: Runner = { testCase, check in
            check.equal("upper", try testCase.string("text").uppercased())
        }
        let failures = Outcome(cases, runner).failures
        XCTAssertEqual(failures.count, 2)
        XCTAssertTrue(failures[0].hasPrefix("sample[1] has no field text"), failures[0])
        XCTAssertTrue(failures[1].hasPrefix("sample[2].text is not a string"), failures[1])
        var check = Check(cases[0])
        check.equal("lower", "a")
        XCTAssertEqual(check.failures, ["sample[0] has no field lower"])
    }

    func testAFieldCheckedInSomeCasesOnlyIsUncheckedInTheOthers() throws {
        let data = Data(#"{"generator":"g","unicode":"u","target_sets":{},"sample":[{"text":"a","upper":"A"},{"text":"b","upper":"B"}]}"#.utf8)
        let cases = try XCTUnwrap(Vectors(data: data).families["sample"])
        let runner: Runner = { testCase, check in
            let text = try testCase.string("text")
            if text == "a" { check.equal("upper", text.uppercased()) }
        }
        let outcome = Outcome(cases, runner)
        XCTAssertEqual(outcome.checked, ["upper"])
        XCTAssertEqual(outcome.unchecked(passing: ["text"]), ["sample[1]: upper"])
        XCTAssertEqual(outcome.unchecked(passing: ["text", "upper"]), [])
    }

    func testStringsAreComparedByTheirBytes() throws {
        let data = Data(#"{"generator":"g","unicode":"u","target_sets":{},"sample":[{"text":"caf\u00e9"}]}"#.utf8)
        let sample = try XCTUnwrap(Vectors(data: data).families["sample"]?.first)
        var check = Check(sample)
        check.equal("text", "caf\u{00E9}")
        XCTAssertEqual(check.failures, [])
        check.equal("text", "cafe\u{0301}")
        XCTAssertEqual(check.failures.count, 1)
        XCTAssertNotEqual(JSON.object(["a": .string("\u{00E9}")]), JSON.object(["a": .string("e\u{0301}")]))
        XCTAssertNotEqual(JSON.array([.string("\u{00C5}")]), JSON.array([.string("\u{212B}")]))
    }

    func testTheCasesAndTheTablesComeFromTheSameUnicode() {
        XCTAssertEqual(vectors.generator, "zirbe-desktop's parity example")
        XCTAssertEqual(vectors.unicode, GeneratedUnicode.version)
        XCTAssertEqual(vectors.idnaUnicode, GeneratedIDNA.version)
        print("Unicode data \(GeneratedUnicode.version), IDNA data \(GeneratedIDNA.version)")
    }

    func testEveryFamilyHasCasesAndEveryNamedTargetSetExists() throws {
        XCTAssertFalse(vectors.families.isEmpty)
        for (family, cases) in vectors.families {
            XCTAssertFalse(cases.isEmpty, "\(family) has no cases")
        }
        XCTAssertEqual(vectors.targetSets["none"], [])
        XCTAssertEqual(vectors.targetSets["paypal"], ["paypal.com"])
        for testCase in vectors.families["look_alike"] ?? [] {
            XCTAssertNotNil(vectors.targetSets[try testCase.string("targets")], testCase.name)
        }
    }

    func testACheckReportsOnlyTheFieldsThatDiffer() throws {
        let data = Data(#"{"generator":"g","unicode":"u","target_sets":{"none":[]},"sample":[{"host":"a.example","registrable":"example","shown":null,"flag":true,"count":2}]}"#.utf8)
        let sample = try XCTUnwrap(Vectors(data: data).families["sample"]?.first)
        var check = Check(sample)
        check.equal("registrable", "example")
        check.equal("shown", String?.none)
        check.equal("flag", true)
        check.equal("count", 2)
        XCTAssertEqual(check.failures, [])
        check.equal("registrable", "a.example")
        check.equal("flag", 1)
        XCTAssertEqual(check.failures.count, 2)
        XCTAssertTrue(check.failures[0].hasPrefix(#"sample[0] registrable: expected "example", got "a.example""#), check.failures[0])
    }

    func testTheGeneratedTablesAreReadable() {
        let suffixes = GeneratedPublicSuffixes.rules.split(separator: "\n")
        XCTAssertEqual(suffixes.count, 10_537)
        XCTAssertTrue(suffixes.contains("github.io"))
        XCTAssertTrue(suffixes.contains("*.kawasaki.jp"))
        XCTAssertTrue(suffixes.contains("!city.kawasaki.jp"))
        XCTAssertTrue(GeneratedTables.brands.split(separator: "\n").contains { $0.hasPrefix("PayPal|") })
        XCTAssertTrue(GeneratedUnicode.skeletons.split(separator: "\n").contains("0430 0061"))
    }
}
