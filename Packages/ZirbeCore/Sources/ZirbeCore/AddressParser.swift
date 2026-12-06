// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)
//
// A small, forgiving parser for RFC 5322 address fields. Not a full grammar:
// it handles the shapes real mail uses (`Name <addr>`, quoted names with
// commas, bare addresses, comma-separated lists) and is deliberately lenient
// about the rest, because the cost of a mis-parse here is only a label.

import Foundation

public enum AddressParser {
    /// Parse an address-list header value (`To`, `Cc`) into participants,
    /// splitting on top-level commas so quoted names containing commas stay
    /// intact.
    public static func parseList(_ raw: String?) -> [Participant] {
        guard let raw, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        return splitTopLevel(raw).compactMap(parseOne)
    }

    /// Parse a single address. Returns nil if there is nothing address-like in
    /// the string.
    public static func parseOne(_ raw: String) -> Participant? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }

        // `display-name <addr-spec>` form. Use the last angle pair so a stray
        // `<` inside the name doesn't throw us off.
        if let close = s.lastIndex(of: ">"),
           let open = s[..<close].lastIndex(of: "<") {
            let addr = s[s.index(after: open)..<close].trimmingCharacters(in: .whitespaces)
            let name = unquote(String(s[..<open]).trimmingCharacters(in: .whitespaces))
            if isPlausibleAddress(addr) {
                return Participant(address: addr, claimedName: isEmptyName(name, address: addr) ? nil : name)
            }
        }

        guard isPlausibleAddress(s) else { return nil }
        return Participant(address: s)
    }

    /// Parse the recipients typed in a field: split at commas and semicolons
    /// outside quotes and angle brackets, each a bare address or `Name <addr>`.
    /// Lenient: anything holding an `@` is kept, and the address is checked at send.
    public static func parseField(_ text: String) -> [Participant] {
        fieldPieces(text).compactMap { piece in
            let s = piece.trimmingCharacters(in: .whitespacesAndNewlines)
            if let close = s.lastIndex(of: ">"), let open = s[..<close].lastIndex(of: "<") {
                let address = s[s.index(after: open)..<close].trimmingCharacters(in: .whitespaces)
                let name = unquote(String(s[..<open]).trimmingCharacters(in: .whitespaces))
                guard address.contains("@") else { return nil }
                return Participant(address: address, claimedName: name.isEmpty ? nil : name)
            }
            return s.contains("@") ? Participant(address: s) : nil
        }
    }

    /// The pieces of a recipient field, untrimmed, split at commas and
    /// semicolons outside quotes and angle brackets. The last is the one being
    /// typed.
    public static func fieldPieces(_ text: String) -> [Substring] {
        pieces(of: text, at: [",", ";"])
    }

    /// A participant as typed in a recipient field: the name quoted when it
    /// holds a character that would otherwise end or change it.
    public static func written(_ participant: Participant) -> String {
        guard let name = participant.claimedName, !name.isEmpty else { return participant.address }
        if name.contains(where: { ",;\"<>()@:".contains($0) }) {
            let bare = name.filter { $0 != "\"" && $0 != "\\" }
            return "\"\(bare)\" <\(participant.address)>"
        }
        return "\(name) <\(participant.address)>"
    }

    /// Split on commas that are not inside quotes or angle brackets.
    static func splitTopLevel(_ s: String) -> [String] {
        pieces(of: s, at: [","])
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    private static func pieces(of s: String, at separators: Set<Character>) -> [Substring] {
        var parts: [Substring] = []
        var start = s.startIndex
        var inQuotes = false
        var angleDepth = 0
        for index in s.indices {
            switch s[index] {
            case "\"": inQuotes.toggle()
            case "<" where !inQuotes: angleDepth += 1
            case ">" where !inQuotes: angleDepth = max(0, angleDepth - 1)
            case let ch where separators.contains(ch) && !inQuotes && angleDepth == 0:
                parts.append(s[start..<index])
                start = s.index(after: index)
            default: break
            }
        }
        parts.append(s[start...])
        return parts
    }

    /// Strip surrounding double quotes and unescape `\"` / `\\` inside them.
    /// Whether a display name is empty or only repeats the address, ignoring
    /// ASCII case, as zirbe-desktop reads one.
    static func isEmptyName(_ name: String?, address: String) -> Bool {
        guard let name = name?.trimmingCharacters(in: .whitespaces), !name.isEmpty else { return true }
        let lower = { (byte: UInt8) in (65...90).contains(byte) ? byte + 32 : byte }
        let address = address.trimmingCharacters(in: .whitespaces)
        return name.utf8.count == address.utf8.count && zip(name.utf8, address.utf8).allSatisfy { lower($0) == lower($1) }
    }

    static func unquote(_ s: String) -> String {
        guard s.count >= 2, s.hasPrefix("\""), s.hasSuffix("\"") else { return s }
        let inner = s.dropFirst().dropLast()
        var out = ""
        var escaped = false
        for ch in inner {
            if escaped { out.append(ch); escaped = false }
            else if ch == "\\" { escaped = true }
            else { out.append(ch) }
        }
        return out.trimmingCharacters(in: .whitespaces)
    }

    /// A pragmatic test: one `@`, with non-empty, space-free parts on each side.
    static func isPlausibleAddress(_ s: String) -> Bool {
        let parts = s.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return false }
        let local = parts[0], domain = parts[1]
        return !local.isEmpty && !domain.isEmpty
            && !s.contains(" ") && domain.contains(".")
    }
}
