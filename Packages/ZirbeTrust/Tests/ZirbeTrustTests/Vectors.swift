// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

import Foundation

enum JSON: Equatable, Sendable, Codable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSON])
    case object([String: JSON])

    static func == (left: JSON, right: JSON) -> Bool {
        switch (left, right) {
        case (.null, .null): true
        case (.bool(let left), .bool(let right)): left == right
        case (.number(let left), .number(let right)): left == right
        case (.string(let left), .string(let right)): left.utf8.elementsEqual(right.utf8)
        case (.array(let left), .array(let right)): left == right
        case (.object(let left), .object(let right)):
            left.count == right.count && left.allSatisfy { key, value in
                right.first { $0.key.utf8.elementsEqual(key.utf8) }?.value == value
            }
        default: false
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSON].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: JSON].self))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .number(let value):
            if value == value.rounded(), abs(value) < 1e15 {
                try container.encode(Int(value))
            } else {
                try container.encode(value)
            }
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }

    var text: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(self) else { return "\(self)" }
        return String(decoding: data, as: UTF8.self)
    }

    var string: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    var bool: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    var int: Int? {
        if case .number(let value) = self, value == value.rounded() { return Int(value) }
        return nil
    }

    var number: Double? {
        if case .number(let value) = self { return value }
        return nil
    }

    var array: [JSON]? {
        if case .array(let value) = self { return value }
        return nil
    }

    var object: [String: JSON]? {
        if case .object(let value) = self { return value }
        return nil
    }

    subscript(key: String) -> JSON {
        object?[key] ?? .null
    }
}

protocol JSONValue {
    var json: JSON { get }
}

extension JSON: JSONValue {
    var json: JSON { self }
}

extension String: JSONValue {
    var json: JSON { .string(self) }
}

extension Bool: JSONValue {
    var json: JSON { .bool(self) }
}

extension Int: JSONValue {
    var json: JSON { .number(Double(self)) }
}

extension Double: JSONValue {
    var json: JSON { .number(self) }
}

extension Optional: JSONValue where Wrapped: JSONValue {
    var json: JSON { map(\.json) ?? .null }
}

extension Array: JSONValue where Element: JSONValue {
    var json: JSON { .array(map(\.json)) }
}

extension Dictionary: JSONValue where Key == String, Value: JSONValue {
    var json: JSON { .object(mapValues(\.json)) }
}

struct Vectors: Sendable {
    let generator: String
    let unicode: String
    let idnaUnicode: String
    let targetSets: [String: [String]]
    let families: [String: [Case]]

    static let shared: Vectors = {
        guard let url = Bundle.module.url(forResource: "vectors", withExtension: "json", subdirectory: "Fixtures") else {
            fatalError("Fixtures/vectors.json is missing from the test bundle")
        }
        do {
            return try Vectors(data: Data(contentsOf: url))
        } catch {
            fatalError("Fixtures/vectors.json does not parse: \(error)")
        }
    }()

    init(data: Data) throws {
        let top = try JSONDecoder().decode([String: JSON].self, from: data)
        generator = top["generator"]?.string ?? ""
        unicode = top["unicode"]?.string ?? ""
        idnaUnicode = top["idna_unicode"]?.string ?? ""
        let sets = (top["target_sets"]?.object ?? [:]).mapValues { $0.array?.compactMap(\.string) ?? [] }
        targetSets = sets
        var families: [String: [Case]] = [:]
        for (name, value) in top {
            guard let cases = value.array else { continue }
            families[name] = cases.enumerated().map { index, fields in
                Case(family: name, index: index, fields: fields.object ?? [:])
            }
        }
        self.families = families
    }
}

struct CaseError: Error, CustomStringConvertible {
    let description: String
}

struct Case: Sendable {
    let family: String
    let index: Int
    let fields: [String: JSON]

    var name: String { "\(family)[\(index)]" }

    func field(_ key: String) throws -> JSON {
        guard let value = fields[key] else { throw CaseError(description: "\(name) has no field \(key)") }
        return value
    }

    func string(_ key: String) throws -> String {
        guard let value = try field(key).string else { throw CaseError(description: "\(name).\(key) is not a string") }
        return value
    }

    func optionalString(_ key: String) throws -> String? {
        try field(key) == .null ? nil : string(key)
    }

    func bool(_ key: String) throws -> Bool {
        guard let value = try field(key).bool else { throw CaseError(description: "\(name).\(key) is not a bool") }
        return value
    }

    func strings(_ key: String) throws -> [String] {
        guard let values = try field(key).array?.map(\.string), !values.contains(nil) else {
            throw CaseError(description: "\(name).\(key) is not an array of strings")
        }
        return values.compactMap { $0 }
    }
}

struct Check {
    let testCase: Case
    private(set) var failures: [String] = []
    private(set) var checked: Set<String> = []

    init(_ testCase: Case) {
        self.testCase = testCase
    }

    mutating func equal(_ key: String, _ actual: some JSONValue) {
        checked.insert(key)
        guard let expected = testCase.fields[key] else {
            failures.append("\(testCase.name) has no field \(key)")
            return
        }
        equal(key, actual, expected: expected)
    }

    mutating func equal(_ label: String, _ actual: some JSONValue, expected: JSON) {
        let actual = actual.json
        guard actual != expected else { return }
        failures.append(
            "\(testCase.name) \(label): expected \(expected.text), got \(actual.text)\n    case: \(JSON.object(testCase.fields).text)"
        )
    }

    mutating func near(_ key: String, _ actual: Double, within tolerance: Double) {
        checked.insert(key)
        guard let expected = testCase.fields[key]?.string.flatMap({ Double($0) }) else {
            failures.append("\(testCase.name) has no number written as text in field \(key)")
            return
        }
        guard abs(actual - expected) > tolerance || actual.isNaN else { return }
        failures.append("\(testCase.name) \(key): expected \(expected) within \(tolerance), got \(actual)\n    case: \(JSON.object(testCase.fields).text)")
    }

    mutating func fail(_ error: Error) {
        failures.append("\(error)\n    case: \(JSON.object(testCase.fields).text)")
    }
}

typealias Runner = @Sendable (Case, inout Check) throws -> Void

struct Outcome {
    var failures: [String] = []
    var checked: Set<String> = []
    private var checkedByCase: [(Case, Set<String>)] = []

    init(_ cases: [Case], _ runner: Runner) {
        for testCase in cases {
            var check = Check(testCase)
            do {
                try runner(testCase, &check)
            } catch {
                check.fail(error)
            }
            failures += check.failures
            checked.formUnion(check.checked)
            checkedByCase.append((testCase, check.checked))
        }
    }

    func unchecked(passing listed: Set<String>) -> [String] {
        checkedByCase.flatMap { testCase, checked in
            Set(testCase.fields.keys).subtracting(checked).subtracting(listed).sorted().map { "\(testCase.name): \($0)" }
        }
    }
}
