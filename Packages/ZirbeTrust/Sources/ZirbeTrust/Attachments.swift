// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

public enum AttachmentGroup: Int, CaseIterable, Comparable, Sendable {
    case ordinary
    case risky
    case webPage
    case program

    var key: String {
        switch self {
        case .ordinary: "ordinary"
        case .risky: "risky"
        case .webPage: "webPage"
        case .program: "program"
        }
    }

    public static func < (left: AttachmentGroup, right: AttachmentGroup) -> Bool {
        left.rawValue < right.rawValue
    }
}

public enum AttachmentReason: String, CaseIterable, Sendable {
    case windowsProgram
    case linuxProgram
    case macProgram
    case script
    case shortcut
    case launcher
    case installer
    case diskImage
    case profile
    case blocked
    case webPage
    case macros
    case commands
    case archive
    case email
    case unlisted
    case encrypted
    case ordinary

    public var text: String {
        AttachmentTables.reasonTexts[self]!
    }

    public var group: AttachmentGroup {
        AttachmentTables.reasonGroups[self]!
    }
}

public struct AttachmentVerdict: Equatable, Sendable {
    public let group: AttachmentGroup
    public let reason: AttachmentReason
    public let inside: String?

    init(_ reason: AttachmentReason, inside: String? = nil) {
        group = reason.group
        self.reason = reason
        self.inside = inside
    }

    public var text: String {
        guard let inside else { return reason.text }
        return "This archive holds a program: \(Attachments.shownName(inside))."
    }

    func raised(_ other: AttachmentVerdict) -> AttachmentVerdict {
        other.group > group ? other : self
    }
}

public enum Attachments {
    static let longestFileName = 255

    public static func byName(_ name: String, mime: String) -> AttachmentVerdict {
        let byExtension = realExtension(name).map(extensionReason) ?? .ordinary
        let essence = TrustText.trimmed(String(String.UnicodeScalarView(mime.unicodeScalars.prefix { $0 != ";" })))
        let byType = AttachmentTables.typeReasons[Array(TrustText.asciiLowercased(essence).utf8)] ?? .ordinary
        return AttachmentVerdict(byExtension).raised(AttachmentVerdict(byType))
    }

    public static func byBytes(_ name: String, mime: String, bytes: [UInt8]) -> AttachmentVerdict {
        let named = byName(name, mime: mime)
        let found = contents(bytes)
        let verdict = found.group >= named.group ? found : named
        return bytes.starts(with: AttachmentTables.compoundFile) ? verdict.raised(AttachmentVerdict(.macros)) : verdict
    }

    public static func realExtension(_ name: String) -> String? {
        lastDot(Array(diskName(name).unicodeScalars)[...]).map { TrustText.string(folded($0.extension)) }
    }

    public static func diskName(_ name: String) -> String {
        let kept = withoutFormat(name)
        let mapped = withoutTrailing(kept).map { scalar -> Unicode.Scalar in
            isControl(scalar) || reserved.contains(scalar) ? "_" : scalar
        }
        var written = Array(mapped.drop { $0 == "." || TrustText.isWhitespace($0) })
        if written.isEmpty {
            return "attachment"
        }
        while true {
            written = fitted(written)
            if !isDevice(written) {
                return TrustText.string(written)
            }
            written.insert("_", at: 0)
        }
    }

    public static func shownName(_ name: String) -> String {
        let scalars = Array(name.unicodeScalars)
        func loneSpace(_ at: Int) -> Bool {
            scalars[at] == " " && at > 0 && at + 1 < scalars.count
                && !TrustText.isWhitespace(scalars[at + 1]) && !TrustText.isWhitespace(scalars[at - 1])
        }
        var shown = ""
        for (at, scalar) in scalars.enumerated() {
            if TrustText.isFormat(scalar) || (TrustText.isWhitespace(scalar) && !loneSpace(at)) {
                shown += TrustText.writtenOut(String(scalar)) { _ in true }
            } else {
                shown.unicodeScalars.append(scalar)
            }
        }
        return shown
    }

    public static func hiddenType(_ name: String) -> String? {
        guard misleading(name) else { return nil }
        guard let found = realExtension(name) else { return "The name hides its real type." }
        return "The name hides its real type: it ends in .\(shownName(found))."
    }

    public static func misleading(_ name: String) -> Bool {
        if name.unicodeScalars.contains(where: TrustText.isFormat) || name.unicodeScalars.last.map(isTrailing) == true {
            return true
        }
        let clean = Array(diskName(name).unicodeScalars)
        guard let (stem, found) = lastDot(clean[...]) else { return false }
        if !found.allSatisfy(\.isASCII) {
            return true
        }
        let padded = stem.reversed().prefix(while: TrustText.isWhitespace).count >= 2
        let secondExtension = lastDot(withoutTrailingWhitespace(stem)).map {
            AttachmentTables.trustedExtensions.contains(Array(TrustText.string(folded($0.extension)).utf8))
        } ?? false
        let program = byName(TrustText.string(clean), mime: "").group == .program
        return padded || (secondExtension && program)
    }

    static func entryVerdict(_ name: String) -> AttachmentVerdict {
        let unzipped = lastDot(withoutTrailing(withoutFormat(name)))
            .map { extensionReason(TrustText.string(folded($0.extension))) } ?? .ordinary
        return byName(name, mime: "").raised(AttachmentVerdict(unzipped))
    }

    private static let reserved: [Unicode.Scalar] = [":", "<", ">", "\"", "|", "?", "*", "/", "\\"]

    private static func isTrailing(_ scalar: Unicode.Scalar) -> Bool {
        scalar == "." || TrustText.isWhitespace(scalar)
    }

    private static func isControl(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value < 0x20 || (0x7F...0x9F).contains(scalar.value)
    }

    private static func withoutFormat(_ name: String) -> ArraySlice<Unicode.Scalar> {
        ArraySlice(name.unicodeScalars.filter { !TrustText.isFormat($0) })
    }

    private static func withoutTrailing(_ scalars: ArraySlice<Unicode.Scalar>) -> ArraySlice<Unicode.Scalar> {
        scalars[..<(scalars.lastIndex { !isTrailing($0) }.map { $0 + 1 } ?? scalars.startIndex)]
    }

    private static func withoutTrailingWhitespace(_ scalars: ArraySlice<Unicode.Scalar>) -> ArraySlice<Unicode.Scalar> {
        scalars[..<(scalars.lastIndex { !TrustText.isWhitespace($0) }.map { $0 + 1 } ?? scalars.startIndex)]
    }

    private static func lastDot(
        _ scalars: ArraySlice<Unicode.Scalar>
    ) -> (stem: ArraySlice<Unicode.Scalar>, extension: ArraySlice<Unicode.Scalar>)? {
        guard let dot = scalars.lastIndex(of: ".") else { return nil }
        return (scalars[..<dot], scalars[(dot + 1)...])
    }

    private static func folded(_ scalars: ArraySlice<Unicode.Scalar>) -> [Unicode.Scalar] {
        var folded: [Unicode.Scalar] = []
        for scalar in scalars {
            for upper in scalar.properties.uppercaseMapping.unicodeScalars {
                folded += UnicodeTables.lowercase[upper] ?? [upper]
            }
        }
        return folded
    }

    private static func extensionReason(_ found: String) -> AttachmentReason {
        AttachmentTables.extensionReasons[Array(found.utf8)] ?? .ordinary
    }

    private static let numberedDevices: [[UInt8]] = ["COM", "LPT"].flatMap { prefix in
        ["0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "\u{B9}", "\u{B2}", "\u{B3}"].map { Array((prefix + $0).utf8) }
    }

    private static let devices: [[UInt8]] = ["CON", "PRN", "AUX", "NUL", "CONIN$", "CONOUT$"].map { Array($0.utf8) }

    private static func isDevice(_ name: [Unicode.Scalar]) -> Bool {
        let stem = withoutTrailingWhitespace(name.prefix { $0 != "." })
        let device = Array(TrustText.string(Array(stem)).utf8).map { (0x61...0x7A).contains($0) ? $0 - 0x20 : $0 }
        return (numberedDevices + devices).contains(device)
    }

    private static func fitted(_ name: [Unicode.Scalar]) -> [Unicode.Scalar] {
        func units(_ scalars: ArraySlice<Unicode.Scalar>) -> (bytes: Int, wide: Int) {
            scalars.reduce((0, 0)) { ($0.0 + UTF8.width($1), $0.1 + UTF16.width($1)) }
        }
        let whole = units(name[...])
        if whole.bytes <= longestFileName && whole.wide <= longestFileName {
            return name
        }
        var stem = name[...]
        var ending = name[name.endIndex...]
        if let (split, found) = lastDot(name[...]), !split.isEmpty {
            let size = units(found)
            if size.bytes < longestFileName - 4 && size.wide < longestFileName - 2 {
                stem = split
                ending = name[split.endIndex...]
            }
        }
        var (bytes, wide) = units(ending)
        let kept = stem.prefix { scalar in
            bytes += UTF8.width(scalar)
            wide += UTF16.width(scalar)
            return bytes <= longestFileName && wide <= longestFileName
        }
        return ending.isEmpty ? Array(withoutTrailing(kept)) : Array(kept + ending)
    }

    private static func contents(_ bytes: [UInt8]) -> AttachmentVerdict {
        let signed = AttachmentVerdict(signature(bytes))
        let zip = AttachmentTables.zipStarts.contains { bytes.starts(with: $0) } || ZipListing.endRecord(bytes) != nil
        guard zip else { return signed }
        let listed = byListing(bytes)
        return listed.group >= signed.group ? listed : signed
    }

    private static func signature(_ bytes: [UInt8]) -> AttachmentReason {
        if let (_, reason) = AttachmentTables.signatures.first(where: { bytes.starts(with: $0.start) }) {
            return reason
        }
        var text = bytes[...]
        if text.starts(with: AttachmentTables.byteOrderMark) {
            text = text.dropFirst(AttachmentTables.byteOrderMark.count)
        }
        text = text.drop { [0x09, 0x0A, 0x0C, 0x0D, 0x20].contains($0) }
        if text.starts(with: AttachmentTables.desktopEntry) {
            return .launcher
        }
        return AttachmentTables.htmlStarts.contains { startsIgnoringCase(text, $0) } ? .webPage : .ordinary
    }

    private static func byListing(_ bytes: [UInt8]) -> AttachmentVerdict {
        guard let entries = try? ZipListing.entries(bytes) else { return AttachmentVerdict(.unlisted) }
        let names = entries.flatMap(\.names)
        for name in names {
            if let (inside, reason) = programInside(name) {
                return AttachmentVerdict(reason, inside: inside)
            }
        }
        if entries.contains(where: \.encrypted) {
            return AttachmentVerdict(.encrypted)
        }
        func named(_ wanted: [UInt8]) -> Bool {
            entries.contains { equalIgnoringCase(Array($0.name.utf8), wanted) }
        }
        func under(_ folder: [UInt8]) -> Bool {
            names.contains { startsIgnoringCase(Array($0.utf8)[...], folder) }
        }
        let officeMacros = names.contains { name in
            let file = name.unicodeScalars.split(omittingEmptySubsequences: false) { $0 == "/" || $0 == "\\" }.last ?? []
            return equalIgnoringCase(Array(String(String.UnicodeScalarView(file)).utf8), AttachmentTables.vbaProject)
        }
        let kind: AttachmentReason
        if named(AttachmentTables.contentTypes) {
            kind = officeMacros ? .macros : .ordinary
        } else if named(AttachmentTables.mimetype) {
            kind = AttachmentTables.odfMacroFolders.contains(where: under) ? .macros : .ordinary
        } else {
            kind = .archive
        }
        return names.reduce(AttachmentVerdict(kind)) { found, name in
            let inner = entryVerdict(name)
            return inner.group == .risky ? found.raised(inner) : found
        }
    }

    private static func programInside(_ entry: String) -> (String, AttachmentReason)? {
        let scalars = Array(entry.unicodeScalars)
        var start = 0
        for end in 0...scalars.count where end == scalars.count || scalars[end] == "/" || scalars[end] == "\\" {
            let verdict = entryVerdict(TrustText.string(Array(scalars[start..<end])))
            if verdict.group == .program {
                return (TrustText.string(Array(scalars[..<end])), verdict.reason)
            }
            start = end + 1
        }
        return nil
    }

    private static func equalIgnoringCase(_ left: [UInt8], _ right: [UInt8]) -> Bool {
        left.count == right.count && startsIgnoringCase(left[...], right)
    }

    private static func startsIgnoringCase(_ bytes: ArraySlice<UInt8>, _ start: [UInt8]) -> Bool {
        bytes.count >= start.count && zip(bytes, start).allSatisfy { lowered($0) == lowered($1) }
    }

    private static func lowered(_ byte: UInt8) -> UInt8 {
        (0x41...0x5A).contains(byte) ? byte + 0x20 : byte
    }
}

struct ZipEntry {
    let name: String
    let unicodeName: String?
    let encrypted: Bool

    var names: [String] {
        [name] + (unicodeName.map { [$0] } ?? [])
    }
}

enum ZipListing {
    struct Unlisted: Error {}

    private static let endRecordSize = 22
    private static let directoryRecordSize = 46
    private static let encryptedFlag = 1
    private static let utf8NameFlag = 1 << 11
    private static let unicodePathField = 0x7075
    private static let endSignature: [UInt8] = [0x50, 0x4B, 0x05, 0x06]
    private static let directorySignature: [UInt8] = [0x50, 0x4B, 0x01, 0x02]

    static func entries(_ bytes: [UInt8]) throws -> [ZipEntry] {
        guard let end = endRecord(bytes) else { throw Unlisted() }
        let thisDisk = try number(bytes, end + 4, 2)
        let directoryDisk = try number(bytes, end + 6, 2)
        let onThisDisk = try number(bytes, end + 8, 2)
        let count = try number(bytes, end + 10, 2)
        let size = try number(bytes, end + 12, 4)
        let offset = try number(bytes, end + 16, 4)
        guard thisDisk == 0, directoryDisk == 0, onThisDisk == count,
              count <= GeneratedTables.attachmentMostEntries, offset + size == end
        else { throw Unlisted() }
        var entries: [ZipEntry] = []
        entries.reserveCapacity(count)
        var at = offset
        for _ in 0..<count {
            guard at + directoryRecordSize <= end, bytes[at...].starts(with: directorySignature) else { throw Unlisted() }
            let flags = try number(bytes, at + 8, 2)
            let nameLength = try number(bytes, at + 28, 2)
            let extraLength = try number(bytes, at + 30, 2)
            let commentLength = try number(bytes, at + 32, 2)
            let nameStart = at + directoryRecordSize
            let next = nameStart + nameLength + extraLength + commentLength
            guard nameLength <= GeneratedTables.attachmentLongestName, next <= end else { throw Unlisted() }
            let raw = bytes[nameStart..<(nameStart + nameLength)]
            let name = flags & utf8NameFlag != 0
                ? String(decoding: raw, as: UTF8.self)
                : TrustText.string(raw.map { Unicode.Scalar($0) })
            let extraStart = nameStart + nameLength
            entries.append(ZipEntry(
                name: name,
                unicodeName: try unicodePath(Array(bytes[extraStart..<(extraStart + extraLength)])),
                encrypted: flags & encryptedFlag != 0
            ))
            at = next
        }
        guard at == end else { throw Unlisted() }
        return entries
    }

    private static func unicodePath(_ extra: [UInt8]) throws -> String? {
        var at = 0
        while at + 4 <= extra.count {
            let id = try number(extra, at, 2)
            let size = try number(extra, at + 2, 2)
            guard at + 4 + size <= extra.count else { break }
            let field = extra[(at + 4)..<(at + 4 + size)]
            if id == unicodePathField && field.count > 5 && field.first == 1 {
                let name = field.dropFirst(5)
                guard name.count <= GeneratedTables.attachmentLongestName else { throw Unlisted() }
                return String(decoding: name, as: UTF8.self)
            }
            at += 4 + size
        }
        return nil
    }

    static func endRecord(_ bytes: [UInt8]) -> Int? {
        guard bytes.count >= endRecordSize else { return nil }
        let last = bytes.count - endRecordSize
        let first = max(0, bytes.count - GeneratedTables.attachmentEndSearch)
        return (first...last).reversed().first { at in
            bytes[at...].starts(with: endSignature)
                && (try? number(bytes, at + 20, 2)).map { at + endRecordSize + $0 == bytes.count } == true
        }
    }

    private static func number(_ bytes: [UInt8], _ at: Int, _ width: Int) throws -> Int {
        guard at + width <= bytes.count else { throw Unlisted() }
        return bytes[at..<(at + width)].reversed().reduce(0) { $0 << 8 | Int($1) }
    }
}

enum AttachmentTables {
    static let reasonTexts = byReason(GeneratedTables.attachmentReasonTexts) { $0 }
    static let reasonGroups = byReason(GeneratedTables.attachmentReasonGroups) { name in
        AttachmentGroup.allCases.first { $0.key == name }!
    }

    static let extensionReasons = keyed(
        programs: GeneratedTables.attachmentProgramExtensions,
        others: [
            (GeneratedTables.attachmentWebExtensions, .webPage),
            (GeneratedTables.attachmentMacroExtensions, .macros),
            (GeneratedTables.attachmentCommandExtensions, .commands),
            (GeneratedTables.attachmentArchiveExtensions, .archive),
            (GeneratedTables.attachmentEmailExtensions, .email),
        ]
    )

    static let typeReasons = keyed(
        programs: GeneratedTables.attachmentProgramTypes,
        others: [
            (GeneratedTables.attachmentWebTypes, .webPage),
            (GeneratedTables.attachmentArchiveTypes, .archive),
            (GeneratedTables.attachmentEmailTypes, .email),
        ]
    )

    static let trustedExtensions = Set(lines(GeneratedTables.attachmentTrustedExtensions).map { Array($0.utf8) })
    static let signatures: [(start: [UInt8], reason: AttachmentReason)] = lines(GeneratedTables.attachmentSignatures).map { line in
        let fields = TrustText.split(line, on: "|", keepingEmpty: true)
        return (hexBytes(fields[0]), AttachmentReason(rawValue: fields[1])!)
    }

    static let zipStarts = lines(GeneratedTables.attachmentZipStarts).map(hexBytes)
    static let compoundFile = hexBytes(GeneratedTables.attachmentCompoundFile)
    static let byteOrderMark = hexBytes(GeneratedTables.attachmentByteOrderMark)
    static let desktopEntry = Array(GeneratedTables.attachmentDesktopEntry.utf8)
    static let htmlStarts = lines(GeneratedTables.attachmentHtmlStarts).map { Array($0.utf8) }
    static let contentTypes = Array(GeneratedTables.attachmentContentTypes.utf8)
    static let mimetype = Array(GeneratedTables.attachmentMimetype.utf8)
    static let vbaProject = Array(GeneratedTables.attachmentVbaProject.utf8)
    static let odfMacroFolders = lines(GeneratedTables.attachmentOdfMacroFolders).map { Array($0.utf8) }

    private static func lines(_ table: String) -> [String] {
        TrustText.split(table, on: "\n")
    }

    private static func byReason<Value>(_ table: String, value: (String) -> Value) -> [AttachmentReason: Value] {
        var found: [AttachmentReason: Value] = [:]
        for line in lines(table) {
            let fields = TrustText.split(line, on: "|", limit: 1, keepingEmpty: true)
            found[AttachmentReason(rawValue: fields[0])!] = value(fields[1])
        }
        return found
    }

    private static func keyed(programs: String, others: [(String, AttachmentReason)]) -> [[UInt8]: AttachmentReason] {
        var found: [[UInt8]: AttachmentReason] = [:]
        for line in lines(programs) {
            let fields = TrustText.split(line, on: "|", keepingEmpty: true)
            found[Array(fields[0].utf8)] = AttachmentReason(rawValue: fields[1])!
        }
        for (table, reason) in others {
            for key in lines(table) where found[Array(key.utf8)] == nil {
                found[Array(key.utf8)] = reason
            }
        }
        return found
    }

    private static func hexBytes(_ text: String) -> [UInt8] {
        let digits = Array(text.utf8)
        return stride(from: 0, to: digits.count, by: 2).map { at in
            UInt8(String(decoding: digits[at..<(at + 2)], as: UTF8.self), radix: 16)!
        }
    }
}
