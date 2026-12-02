// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

@propertyWrapper
struct Readable<Value: Codable>: Codable {
    var wrappedValue: Value?

    init(wrappedValue: Value?) {
        self.wrappedValue = wrappedValue
    }

    init(from decoder: any Decoder) throws {
        do {
            wrappedValue = try Value(from: decoder)
        } catch is DecodingError {
            wrappedValue = nil
        }
    }

    func encode(to encoder: any Encoder) throws {
        try wrappedValue.encode(to: encoder)
    }
}

extension KeyedDecodingContainer {
    func decode<Value>(_ type: Readable<Value>.Type, forKey key: Key) throws -> Readable<Value> {
        try decodeIfPresent(type, forKey: key) ?? Readable(wrappedValue: nil)
    }
}

extension KeyedEncodingContainer {
    mutating func encode<Value>(_ value: Readable<Value>, forKey key: Key) throws {
        try encodeIfPresent(value.wrappedValue, forKey: key)
    }
}
