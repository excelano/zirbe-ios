// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

private typealias Scalars = [Unicode.Scalar]

private let layoutWidths = GeneratedTables.designLayoutFirst..<GeneratedTables.designLayoutEnd
private let quoteStarts = TrustText.split(GeneratedTables.designQuoteStarts, on: "\n").map { Array($0.unicodeScalars) }
private let uncolours: [Scalars] = ["#fff", "#ffffff", "white", "transparent", "none", "inherit"].map { Array($0.unicodeScalars) }

public func designed(html: String) -> Bool {
    let html: Scalars = html.unicodeScalars.map(TrustText.asciiLowercased)
    let own = quoteStarts.compactMap { find($0, in: html) }.min() ?? html.count
    var wide = false
    var blocks = 0
    var button = false
    for (name, body) in tags(html[..<own]) {
        switch String(String.UnicodeScalarView(name)) {
        case "img" where isRemote(body) && !isPixel(body):
            return true
        case "table", "td", "div":
            wide = wide || numbers(after: "width", in: body).contains(where: layoutWidths.contains)
            if isColoured(body) {
                blocks += 1
            }
        case "a":
            button = button
                || find(Array("background".unicodeScalars), in: body) != nil
                || numbers(after: "padding", in: body).contains { $0 >= GeneratedTables.designButtonPadding }
        default:
            break
        }
    }
    return [wide, blocks >= 2, button].filter { $0 }.count >= 2
}

private func find(_ part: Scalars, in text: some Collection<Unicode.Scalar>, from start: Int = 0) -> Int? {
    occurrences(of: part, in: text, from: start).first
}

private func occurrences(of part: Scalars, in text: some Collection<Unicode.Scalar>, from start: Int = 0) -> [Int] {
    let text = Array(text)
    guard !part.isEmpty, part.count <= text.count, start <= text.count - part.count else { return [] }
    var found: [Int] = []
    var at = start
    while at <= text.count - part.count {
        if text[at..<(at + part.count)].elementsEqual(part) {
            found.append(at)
            at += part.count
        } else {
            at += 1
        }
    }
    return found
}

private func isSpace(_ scalar: Unicode.Scalar) -> Bool {
    [0x20, 0x09, 0x0A, 0x0C, 0x0D].contains(scalar.value)
}

private func tags(_ html: ArraySlice<Unicode.Scalar>) -> [(name: Scalars, body: Scalars)] {
    html.split(separator: "<", omittingEmptySubsequences: false).dropFirst().compactMap { rest in
        guard let close = rest.firstIndex(of: ">") else { return nil }
        let tag = rest[rest.startIndex..<close]
        let end = tag.firstIndex { isSpace($0) || $0 == "/" } ?? tag.endIndex
        return (Array(tag[..<end]), Array(tag[end...]))
    }
}

private func value(of name: String, in body: Scalars) -> Scalars? {
    let name = Array(name.unicodeScalars)
    for at in occurrences(of: name, in: body) {
        guard at > 0, isSpace(body[at - 1]) else { continue }
        var rest = body[(at + name.count)...].drop(while: TrustText.isWhitespace)
        guard rest.first == "=" else { continue }
        rest = rest.dropFirst().drop(while: TrustText.isWhitespace)
        var quote: Unicode.Scalar?
        if let first = rest.first, first == "\"" || first == "'" {
            quote = first
            rest = rest.dropFirst()
        }
        let end = rest.firstIndex { quote == nil ? isSpace($0) : $0 == quote } ?? rest.endIndex
        return Array(rest[..<end])
    }
    return nil
}

private func isRemote(_ body: Scalars) -> Bool {
    guard let source = value(of: "src", in: body) else { return false }
    return ["http:", "https:"].contains { source.starts(with: $0.unicodeScalars) }
}

private func isPixel(_ body: Scalars) -> Bool {
    ["width", "height"].contains { side in
        guard var size = value(of: side, in: body) else { return false }
        while size.count >= 2, size.suffix(2).elementsEqual("px".unicodeScalars) {
            size.removeLast(2)
        }
        if size.first == "+" {
            size.removeFirst()
        }
        guard !size.isEmpty, size.allSatisfy(isDigit) else { return false }
        return number(size).map { $0 <= 1 } ?? false
    }
}

private func isDigit(_ scalar: Unicode.Scalar) -> Bool {
    (0x30...0x39).contains(scalar.value)
}

private func number(_ digits: Scalars) -> Int? {
    guard !digits.isEmpty else { return nil }
    var total = 0
    for digit in digits {
        total = total * 10 + Int(digit.value - 0x30)
        if total > Int(UInt32.max) {
            return nil
        }
    }
    return total
}

private func afterSeparators(_ body: Scalars, at start: Int) -> ArraySlice<Unicode.Scalar> {
    body[start...].drop { isSpace($0) || ":=\"'".unicodeScalars.contains($0) }
}

private func numbers(after word: String, in body: Scalars) -> [Int] {
    let word = Array(word.unicodeScalars)
    return occurrences(of: word, in: body).compactMap { at in
        let rest = afterSeparators(body, at: at + word.count)
        let digits = rest.prefix(while: isDigit)
        return number(Array(digits))
    }
}

private func isColoured(_ body: Scalars) -> Bool {
    ["bgcolor", "background-color", "background"].contains { word in
        let word = Array(word.unicodeScalars)
        return occurrences(of: word, in: body).contains { at in
            let rest = afterSeparators(body, at: at + word.count)
            let colour = Array(rest.prefix { !(isSpace($0) || ";\"'!".unicodeScalars.contains($0)) })
            return !colour.isEmpty && colour.first != "-" && !uncolours.contains(colour)
        }
    }
}
