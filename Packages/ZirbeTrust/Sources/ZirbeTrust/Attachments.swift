// Author: David M. Anderson
// Built with AI assistance (Claude, Anthropic)

public enum AttachmentGroup: Int, CaseIterable, Comparable, Sendable {
    case ordinary
    case risky
    case webPage
    case program

    public var key: String {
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

public enum AttachmentReason: Int, CaseIterable, Sendable {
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

    var key: String {
        switch self {
        case .windowsProgram: "windowsProgram"
        case .linuxProgram: "linuxProgram"
        case .macProgram: "macProgram"
        case .script: "script"
        case .shortcut: "shortcut"
        case .launcher: "launcher"
        case .installer: "installer"
        case .diskImage: "diskImage"
        case .profile: "profile"
        case .blocked: "blocked"
        case .webPage: "webPage"
        case .macros: "macros"
        case .commands: "commands"
        case .archive: "archive"
        case .email: "email"
        case .unlisted: "unlisted"
        case .encrypted: "encrypted"
        case .ordinary: "ordinary"
        }
    }

    init?(key: String) {
        guard let found = Self.allCases.first(where: { TrustText.same($0.key, key) }) else { return nil }
        self = found
    }

    public var text: String {
        AttachmentTables.reasonTexts[rawValue]
    }

    public var group: AttachmentGroup {
        AttachmentTables.reasonGroups[rawValue]
    }

    func raised(_ other: AttachmentReason) -> AttachmentReason {
        other.group > group ? other : self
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
        return AttachmentTables.programInside.filled(Attachments.shownName(inside))
    }

    func raised(_ other: AttachmentVerdict) -> AttachmentVerdict {
        other.group > group ? other : self
    }
}

public enum Attachments {
    typealias Scalars = ArraySlice<Unicode.Scalar>

    public static func byName(_ name: String, mime: String) -> AttachmentVerdict {
        let essence = TrustText.trimmed(String(mime.unicodeScalars.prefix { $0 != ";" }))
        let byType = AttachmentTables.typeReasons[Array(TrustText.asciiLowercased(essence).utf8)] ?? .ordinary
        return AttachmentVerdict(nameReason(scalars(name)).raised(byType))
    }

    public static func byBytes(_ name: String, mime: String, bytes: [UInt8]) -> AttachmentVerdict {
        let named = byName(name, mime: mime)
        let found = contents(bytes)
        let verdict = found.group >= named.group ? found : named
        return bytes.starts(with: AttachmentTables.compoundFile) ? verdict.raised(AttachmentVerdict(.macros)) : verdict
    }

    public static func realExtension(_ name: String) -> String? {
        lastDot(diskScalars(scalars(name))[...]).map { TrustText.string(folded($0.extension)) }
    }

    public static func diskName(_ name: String) -> String {
        TrustText.string(diskScalars(scalars(name)))
    }

    public static func shownName(_ name: String) -> String {
        let scalars = Array(name.unicodeScalars)
        func loneSpace(_ at: Int) -> Bool {
            scalars[at] == " " && at > 0 && at + 1 < scalars.count
                && !isWhitespace(scalars[at + 1]) && !isWhitespace(scalars[at - 1])
        }
        var shown = ""
        for (at, scalar) in scalars.enumerated() {
            if isFormat(scalar) || (isWhitespace(scalar) && !loneSpace(at)) {
                shown += TrustText.writtenOut(String(scalar)) { _ in true }
            } else {
                shown.unicodeScalars.append(scalar)
            }
        }
        return shown
    }

    public static func hiddenType(_ name: String) -> String? {
        guard misleading(name) else { return nil }
        guard let found = realExtension(name) else { return GeneratedTables.attachmentHiddenType }
        return AttachmentTables.hiddenExtension.filled(shownName(found))
    }

    public static func misleading(_ name: String) -> Bool {
        if name.unicodeScalars.contains(where: isFormat) || name.unicodeScalars.last.map(isTrailing) == true {
            return true
        }
        let clean = diskScalars(scalars(name))
        guard let (stem, found) = lastDot(clean[...]) else { return false }
        if !found.allSatisfy(\.isASCII) {
            return true
        }
        let padded = stem.reversed().prefix(while: isWhitespace).count >= 2
        let secondExtension = lastDot(withoutTrailingWhitespace(stem)).map {
            AttachmentTables.trustedExtensions.contains(extensionKey($0.extension))
        } ?? false
        return padded || (secondExtension && nameReason(clean[...]).group == .program)
    }

    static func entryReason(_ name: Scalars) -> AttachmentReason {
        guard name.contains(".") else { return .ordinary }
        let unzipped = lastDot(withoutTrailing(withoutFormat(name))).map { extensionReason($0.extension) } ?? .ordinary
        return nameReason(name).raised(unzipped)
    }

    private static func scalars(_ name: String) -> Scalars {
        Array(name.unicodeScalars)[...]
    }

    private static func nameReason(_ name: Scalars) -> AttachmentReason {
        lastDot(diskScalars(name)[...]).map { extensionReason($0.extension) } ?? .ordinary
    }

    private static func extensionReason(_ found: Scalars) -> AttachmentReason {
        AttachmentTables.extensionReasons[extensionKey(found)] ?? .ordinary
    }

    private static func diskScalars(_ name: Scalars) -> [Unicode.Scalar] {
        let kept = withoutTrailing(withoutFormat(name))
        let mapped: Scalars
        if kept.contains(where: isReplaced) {
            mapped = kept.map { isReplaced($0) ? "_" : $0 }[...]
        } else {
            mapped = kept
        }
        guard let start = mapped.firstIndex(where: { $0 != "." && !isWhitespace($0) }) else {
            return AttachmentTables.emptyName
        }
        var written = Array(mapped[start...])
        while true {
            written = fitted(written)
            if !isDevice(written) {
                return written
            }
            written.insert("_", at: 0)
        }
    }

    private static let asciiWhitespace = (0..<128).map { TrustText.isWhitespace(Unicode.Scalar(UInt8($0))) }
    private static let asciiFormat = (0..<128).map { TrustText.isFormat(Unicode.Scalar(UInt8($0))) }

    private static func isWhitespace(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value < 128 ? asciiWhitespace[Int(scalar.value)] : TrustText.isWhitespace(scalar)
    }

    private static func isFormat(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value < 128 ? asciiFormat[Int(scalar.value)] : TrustText.isFormat(scalar)
    }

    private static func isTrailing(_ scalar: Unicode.Scalar) -> Bool {
        scalar == "." || isWhitespace(scalar)
    }

    private static func isReplaced(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value < 0x20 || (0x7F...0x9F).contains(scalar.value) || AttachmentTables.reserved.contains(scalar)
    }

    private static func withoutFormat(_ name: Scalars) -> Scalars {
        name.contains(where: isFormat) ? name.filter { !isFormat($0) }[...] : name
    }

    private static func withoutTrailing(_ scalars: Scalars) -> Scalars {
        scalars[..<(scalars.lastIndex { !isTrailing($0) }.map { $0 + 1 } ?? scalars.startIndex)]
    }

    private static func withoutTrailingWhitespace(_ scalars: Scalars) -> Scalars {
        scalars[..<(scalars.lastIndex { !isWhitespace($0) }.map { $0 + 1 } ?? scalars.startIndex)]
    }

    private static func lastDot(_ scalars: Scalars) -> (stem: Scalars, extension: Scalars)? {
        guard let dot = scalars.lastIndex(of: ".") else { return nil }
        return (scalars[..<dot], scalars[(dot + 1)...])
    }

    private static func folded(_ scalars: Scalars) -> [Unicode.Scalar] {
        var folded: [Unicode.Scalar] = []
        for scalar in scalars {
            if let mapped = UnicodeTables.extensionFold[scalar] ?? UnicodeTables.lowercase[scalar] {
                folded += mapped
            } else {
                folded.append(scalar)
            }
        }
        return folded
    }

    private static func extensionKey(_ scalars: Scalars) -> [UInt8] {
        guard scalars.allSatisfy(\.isASCII) else { return Array(TrustText.string(folded(scalars)).utf8) }
        return scalars.map { scalar in
            let byte = UInt8(scalar.value)
            return (0x41...0x5A).contains(byte) ? byte + 0x20 : byte
        }
    }

    private static func isDevice(_ name: [Unicode.Scalar]) -> Bool {
        let stem = withoutTrailingWhitespace(name.prefix { $0 != "." })
        guard stem.count <= AttachmentTables.longestDevice else { return false }
        let device = Array(TrustText.string(Array(stem)).utf8).map { (0x61...0x7A).contains($0) ? $0 - 0x20 : $0 }
        return AttachmentTables.devices.contains(device)
    }

    private static func fitted(_ name: [Unicode.Scalar]) -> [Unicode.Scalar] {
        let longest = GeneratedTables.attachmentLongestFileName
        guard name.count * 4 > longest else { return name }
        func units(_ scalars: Scalars) -> (bytes: Int, wide: Int) {
            scalars.reduce((0, 0)) { ($0.0 + UTF8.width($1), $0.1 + UTF16.width($1)) }
        }
        let whole = units(name[...])
        if whole.bytes <= longest && whole.wide <= longest {
            return name
        }
        var stem = name[...]
        var ending = name[name.endIndex...]
        if let (split, found) = lastDot(name[...]), !split.isEmpty {
            let size = units(found)
            if size.bytes < longest - 4 && size.wide < longest - 2 {
                stem = split
                ending = name[split.endIndex...]
            }
        }
        var (bytes, wide) = units(ending)
        let kept = stem.prefix { scalar in
            bytes += UTF8.width(scalar)
            wide += UTF16.width(scalar)
            return bytes <= longest && wide <= longest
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
        let opens = AttachmentTables.htmlStarts.contains { start in
            text.count >= start.count && zip(text, start).allSatisfy { lowered($0) == lowered($1) }
        }
        return opens ? .webPage : .ordinary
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
        func named(_ wanted: [Unicode.Scalar]) -> Bool {
            entries.contains { $0.name.count == wanted.count && startsIgnoringCase($0.name[...], wanted) }
        }
        func under(_ folder: [Unicode.Scalar]) -> Bool {
            names.contains { startsIgnoringCase($0[...], folder) }
        }
        let vbaProject = AttachmentTables.vbaProject
        let officeMacros = names.contains { name in
            let file = name[((name.lastIndex { $0 == "/" || $0 == "\\" } ?? -1) + 1)...]
            return file.count == vbaProject.count && startsIgnoringCase(file, vbaProject)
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
            let inner = entryReason(name[...])
            return inner.group == .risky ? found.raised(AttachmentVerdict(inner)) : found
        }
    }

    private static func programInside(_ entry: [Unicode.Scalar]) -> (String, AttachmentReason)? {
        var start = 0
        for end in 0...entry.count where end == entry.count || entry[end] == "/" || entry[end] == "\\" {
            let reason = entryReason(entry[start..<end])
            if reason.group == .program {
                return (TrustText.string(Array(entry[..<end])), reason)
            }
            start = end + 1
        }
        return nil
    }

    private static func startsIgnoringCase(_ scalars: Scalars, _ start: [Unicode.Scalar]) -> Bool {
        scalars.count >= start.count && zip(scalars, start).allSatisfy { TrustText.asciiLowercased($0) == TrustText.asciiLowercased($1) }
    }

    private static func lowered(_ byte: UInt8) -> UInt8 {
        (0x41...0x5A).contains(byte) ? byte + 0x20 : byte
    }
}

struct ZipEntry {
    let name: [Unicode.Scalar]
    let unicodeName: [Unicode.Scalar]?
    let encrypted: Bool

    var names: [[Unicode.Scalar]] {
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
            let name = flags & utf8NameFlag != 0 ? decoded(raw) : raw.map { Unicode.Scalar($0) }
            let extraStart = nameStart + nameLength
            entries.append(ZipEntry(
                name: name,
                unicodeName: try unicodePath(bytes[extraStart..<(extraStart + extraLength)]),
                encrypted: flags & encryptedFlag != 0
            ))
            at = next
        }
        guard at == end else { throw Unlisted() }
        return entries
    }

    private static func unicodePath(_ extra: ArraySlice<UInt8>) throws -> [Unicode.Scalar]? {
        var at = extra.startIndex
        while at + 4 <= extra.endIndex {
            let id = try number(extra, at, 2)
            let size = try number(extra, at + 2, 2)
            guard at + 4 + size <= extra.endIndex else { break }
            let field = extra[(at + 4)..<(at + 4 + size)]
            if id == unicodePathField && field.count > 5 && field.first == 1 {
                let name = field.dropFirst(5)
                guard name.count <= GeneratedTables.attachmentLongestName else { throw Unlisted() }
                return decoded(name)
            }
            at += 4 + size
        }
        return nil
    }

    private static func decoded(_ bytes: ArraySlice<UInt8>) -> [Unicode.Scalar] {
        Array(String(decoding: bytes, as: UTF8.self).unicodeScalars)
    }

    static func endRecord(_ bytes: [UInt8]) -> Int? {
        guard bytes.count >= endRecordSize else { return nil }
        let last = bytes.count - endRecordSize
        let first = max(0, bytes.count - GeneratedTables.attachmentEndSearch)
        return (first...last).reversed().first { at in
            bytes[at...].starts(with: endSignature)
                && (try? number(bytes[...], at + 20, 2)).map { at + endRecordSize + $0 == bytes.count } == true
        }
    }

    private static func number(_ bytes: [UInt8], _ at: Int, _ width: Int) throws -> Int {
        try number(bytes[...], at, width)
    }

    private static func number(_ bytes: ArraySlice<UInt8>, _ at: Int, _ width: Int) throws -> Int {
        guard at >= bytes.startIndex, at + width <= bytes.endIndex else { throw Unlisted() }
        return bytes[at..<(at + width)].reversed().reduce(0) { $0 << 8 | Int($1) }
    }
}

struct Template: Sendable {
    let before: String
    let after: String

    init(_ text: String, placeholder: String) {
        let scalars = Array(text.unicodeScalars)
        let mark = Array(placeholder.unicodeScalars)
        let at = (0...(scalars.count - mark.count)).first { scalars[$0..<($0 + mark.count)].elementsEqual(mark) }!
        before = TrustText.string(Array(scalars[..<at]))
        after = TrustText.string(Array(scalars[(at + mark.count)...]))
    }

    func filled(_ value: String) -> String {
        before + value + after
    }
}

enum AttachmentTables {
    static let reasonTexts = byReason(GeneratedTables.attachmentReasonTexts) { $0 }
    static let reasonGroups = byReason(GeneratedTables.attachmentReasonGroups) { name in
        AttachmentGroup.allCases.first { TrustText.same($0.key, name) }!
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
        return (hexBytes(fields[0]), AttachmentReason(key: fields[1])!)
    }

    static let zipStarts = lines(GeneratedTables.attachmentZipStarts).map(hexBytes)
    static let compoundFile = hexBytes(GeneratedTables.attachmentCompoundFile)
    static let byteOrderMark = hexBytes(GeneratedTables.attachmentByteOrderMark)
    static let desktopEntry = Array(GeneratedTables.attachmentDesktopEntry.utf8)
    static let htmlStarts = lines(GeneratedTables.attachmentHtmlStarts).map { Array($0.utf8) }
    static let contentTypes = Array(GeneratedTables.attachmentContentTypes.unicodeScalars)
    static let mimetype = Array(GeneratedTables.attachmentMimetype.unicodeScalars)
    static let vbaProject = Array(GeneratedTables.attachmentVbaProject.unicodeScalars)
    static let odfMacroFolders = lines(GeneratedTables.attachmentOdfMacroFolders).map { Array($0.unicodeScalars) }
    static let reserved = Array(GeneratedTables.attachmentReserved.unicodeScalars)
    static let emptyName = Array(GeneratedTables.attachmentEmptyName.unicodeScalars)
    static let programInside = Template(GeneratedTables.attachmentProgramInside, placeholder: "{entry}")
    static let hiddenExtension = Template(GeneratedTables.attachmentHiddenExtension, placeholder: "{extension}")

    static let devices: Set<[UInt8]> = {
        let numbered = lines(GeneratedTables.attachmentNumberedDevices).flatMap { prefix in
            lines(GeneratedTables.attachmentDeviceNumbers).map { Array((prefix + $0).utf8) }
        }
        return Set(lines(GeneratedTables.attachmentDevices).map { Array($0.utf8) } + numbered)
    }()

    static let longestDevice = devices.map { String(decoding: $0, as: UTF8.self).unicodeScalars.count }.max()!

    private static func lines(_ table: String) -> [String] {
        TrustText.split(table, on: "\n")
    }

    private static func byReason<Value>(_ table: String, value: (String) -> Value) -> [Value] {
        var found: [AttachmentReason: Value] = [:]
        for line in lines(table) {
            let fields = TrustText.split(line, on: "|", limit: 1, keepingEmpty: true)
            found[AttachmentReason(key: fields[0])!] = value(fields[1])
        }
        return AttachmentReason.allCases.map { found[$0]! }
    }

    private static func keyed(programs: String, others: [(String, AttachmentReason)]) -> [[UInt8]: AttachmentReason] {
        var found: [[UInt8]: AttachmentReason] = [:]
        for line in lines(programs) {
            let fields = TrustText.split(line, on: "|", keepingEmpty: true)
            found[Array(fields[0].utf8)] = AttachmentReason(key: fields[1])!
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
