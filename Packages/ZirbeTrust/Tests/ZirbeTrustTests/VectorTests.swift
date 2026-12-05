// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import XCTest
@testable import ZirbeTrust

enum Runners {
    static let run: [String: Runner] = [:]

    static let pending: Set<String> = [
        "addresses",
        "broad_reasons",
        "hosts",
        "link_warning_texts",
        "links",
        "list_conversations",
        "list_titles",
        "look_alike",
        "name_warnings",
        "names_site",
        "one_edit",
        "sender_warnings",
        "site_matches",
        "sites",
        "subjects",
        "texts",
        "warning_texts",
    ]
}

final class VectorTests: XCTestCase {
    private let vectors = Vectors.shared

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
            var failures: [String] = []
            for testCase in cases {
                var check = Check(testCase)
                runner(testCase, &check)
                failures += check.failures
            }
            guard !failures.isEmpty else { continue }
            let shown = failures.prefix(25).joined(separator: "\n")
            let more = failures.count > 25 ? "\n... and \(failures.count - 25) more" : ""
            XCTFail("\(family): \(failures.count) checks fail across \(cases.count) cases\n\(shown)\(more)")
        }
    }

    func testTheCasesAndTheTablesComeFromTheSameUnicode() {
        XCTAssertEqual(vectors.generator, "zirbe-desktop's parity example")
        XCTAssertEqual(vectors.unicode, GeneratedUnicode.version)
    }

    func testEveryFamilyHasCasesAndEveryNamedTargetSetExists() {
        XCTAssertFalse(vectors.families.isEmpty)
        for (family, cases) in vectors.families {
            XCTAssertFalse(cases.isEmpty, "\(family) has no cases")
        }
        XCTAssertEqual(vectors.targetSets["none"], [])
        XCTAssertEqual(vectors.targetSets["paypal"], ["paypal.com"])
        for testCase in vectors.families["look_alike"] ?? [] {
            XCTAssertNotNil(vectors.targetSets[testCase.string("targets")], testCase.name)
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
