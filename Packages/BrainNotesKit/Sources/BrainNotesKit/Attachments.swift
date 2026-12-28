import BrainMerge
import Foundation

/// The binary file types Brain Notes syncs and can show. Extensions are compared case-insensitively.
/// These are ordinary Git blobs in the same repository as the notes; they never take part in text merging.
public enum AttachmentKind: String, Sendable, CaseIterable {
    case image
    case svg
    case pdf

    public static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "tif", "tiff", "bmp", "avif",
    ]
    public static let svgExtensions: Set<String> = ["svg"]
    public static let pdfExtensions: Set<String> = ["pdf"]

    public static func kind(forPath path: String) -> AttachmentKind? {
        guard let ext = attachmentFileExtension(of: path)?.lowercased() else { return nil }
        if imageExtensions.contains(ext) { return .image }
        if svgExtensions.contains(ext) { return .svg }
        if pdfExtensions.contains(ext) { return .pdf }
        return nil
    }

    public static func kind(forExtension ext: String) -> AttachmentKind? {
        let lower = ext.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        if imageExtensions.contains(lower) { return .image }
        if svgExtensions.contains(lower) { return .svg }
        if pdfExtensions.contains(lower) { return .pdf }
        return nil
    }

    public var extensions: Set<String> {
        switch self {
        case .image: Self.imageExtensions
        case .svg: Self.svgExtensions
        case .pdf: Self.pdfExtensions
        }
    }
}

/// The last path segment's extension, without the dot.
public func attachmentFileExtension(of path: String) -> String? {
    let slash = path.utf8.lastIndex(of: 0x2F)
    let segmentStart = slash.map { path.utf8.index(after: $0) } ?? path.utf8.startIndex
    let segment = String(decoding: path.utf8[segmentStart...], as: UTF8.self)
    guard let dot = segment.utf8.lastIndex(of: 0x2E), dot != segment.utf8.startIndex else { return nil }
    let ext = String(decoding: segment.utf8[segment.utf8.index(after: dot)...], as: UTF8.self)
    return ext.isEmpty ? nil : ext
}

public enum AttachmentPolicy {
    /// Matches `FirstSyncLimits.standard.maxEntryBytes`, the largest blob the app's sync ever downloads.
    /// Markdown notes keep their own much smaller `maxNoteBytes` limit.
    public static let maxBytes = 64 * 1024 * 1024
    public static let folder = "attachments"

    public static func isAttachment(_ path: String) -> Bool {
        AttachmentKind.kind(forPath: path) != nil
    }

    /// Portable-path rules plus a supported image/SVG/PDF extension. Size is checked where bytes are available.
    public static func check(path: String, byteCount: Int? = nil) -> PathBlock? {
        if let block = checkPortablePath(path) { return block }
        guard isAttachment(path) else { return .notMd }
        if let byteCount, byteCount > maxBytes { return .tooLarge }
        return nil
    }

    /// A safe attachment file name for the vault: readable in Obsidian wikilinks, NFC, short, and extension-normalized.
    /// `#`, `|`, `[` and `]` become `-` because Obsidian gives them meaning inside `[[...]]` links.
    public static func cleanFileName(_ suggested: String, fallbackExtension: String? = nil) -> String? {
        let segment = suggested.split(separator: "/", omittingEmptySubsequences: false).last.map(String.init) ?? suggested
        let ext = (attachmentFileExtension(of: segment) ?? fallbackExtension)?.lowercased()
        guard let ext, AttachmentKind.kind(forExtension: ext) != nil else { return nil }
        var stem = segment
        if let dot = stem.utf8.lastIndex(of: 0x2E) {
            stem = String(decoding: stem.utf8[..<dot], as: UTF8.self)
        }
        var scalars = String.UnicodeScalarView()
        for scalar in PathPolicy.fileName(fromFirstLine: stem).unicodeScalars {
            switch scalar {
            case "#", "|", "[", "]": scalars.append("-")
            default: scalars.append(scalar)
            }
        }
        var cleaned = String(scalars).trimmingCharacters(in: CharacterSet(charactersIn: ". ").union(.whitespaces))
        if cleaned.isEmpty { cleaned = "Attachment" }
        if cleaned.count > 60 { cleaned = String(cleaned.prefix(60)).trimmingCharacters(in: CharacterSet(charactersIn: ". ").union(.whitespaces)) }
        return nfc(cleaned + "." + ext)
    }
}

/// One standalone image/SVG/PDF embed in Markdown. The editor turns only a paragraph made solely of one of these into
/// a visual attachment block; embeds inside running text stay ordinary editable Markdown.
public struct AttachmentEmbed: Sendable, Equatable {
    public var target: String
    public var kind: AttachmentKind
    /// Width from Obsidian's `![[image.png|300]]` form, when it is numeric.
    public var width: Int?
    /// Alternative text of a standard Markdown image.
    public var alt: String?

    public init(target: String, kind: AttachmentKind, width: Int? = nil, alt: String? = nil) {
        self.target = target
        self.kind = kind
        self.width = width
        self.alt = alt
    }
}

public enum AttachmentMarkdown {
    /// Parses `![[image.png]]`, `![[document.pdf|400]]` or `![alt](attachments/image.png)` when it is the whole line
    /// apart from whitespace. Wiki links without the embed bang (`[[file.pdf]]`) are links, not visual embeds.
    public static func standaloneEmbed(_ paragraph: String) -> AttachmentEmbed? {
        let trimmed = paragraph.trimmingCharacters(in: .whitespacesAndNewlines)
        if let embed = wikiEmbed(trimmed) { return embed }
        return markdownImage(trimmed)
    }

    /// The Obsidian embed written for a repository path. The resolver accepts full paths, while a bare filename is
    /// enough when insertion keeps attachment names unique across the vault.
    public static func embedSyntax(target: String, width: Int? = nil) -> String {
        if let width, width > 0 { return "![[\(target)|\(width)]]" }
        return "![[\(target)]]"
    }

    /// Resolves an embed target with the same human-friendly rules as note links: exact vault path first,
    /// then relative Markdown forms (`../image.png`, `./image.png`), then Obsidian's bare-name lookup.
    public static func resolveAttachment(_ target: String, from source: String?, paths: [String]) -> String? {
        let resolver = LinkResolver(paths: paths)
        func valid(_ path: String?) -> String? {
            guard let path, AttachmentPolicy.isAttachment(path), PathPolicy.isLinkable(path) else { return nil }
            return path
        }
        if let exact = valid(resolver.resolve(target, from: source)) { return exact }
        guard let normalized = normalizedRelativeTarget(target, from: source) else { return nil }
        return valid(resolver.resolve(normalized, from: source))
    }

    /// Normalizes the relative forms Obsidian writes in Markdown (`./x.png`, `../x.png`) without ever treating them
    /// as filesystem paths. The result is only a lookup key against the vault's known file list, so a target that
    /// climbs above the vault root simply has no match.
    private static func normalizedRelativeTarget(_ target: String, from source: String?) -> String? {
        let rootless = target.hasPrefix("/") ? String(target.dropFirst()) : target
        let raw = rootless.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard raw.contains("..") || raw.contains(".") else { return nil }
        var parts: [String]
        if target.hasPrefix("/") {
            parts = []
        } else if let source, source.contains("/") {
            parts = source.split(separator: "/").dropLast().map(String.init)
        } else {
            parts = []
        }
        for segment in raw {
            if segment.isEmpty || segment == "." { continue }
            if segment == ".." {
                guard !parts.isEmpty else { return nil }
                parts.removeLast()
            } else {
                parts.append(segment)
            }
        }
        let normalized = parts.joined(separator: "/")
        return normalized.isEmpty ? nil : normalized
    }

    private static func wikiEmbed(_ text: String) -> AttachmentEmbed? {
        guard text.hasPrefix("![["), text.hasSuffix("]]"), text.utf16.count >= 6 else { return nil }
        let inner = String(text.dropFirst(3).dropLast(2))
        guard !inner.isEmpty, !inner.contains("[") , !inner.contains("]") else { return nil }
        let parts = inner.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
        var target = String(parts[0]).trimmingCharacters(in: .whitespaces)
        // A hash starts a heading/block in Obsidian. Attachment names written by the app never contain one; for files
        // imported through Obsidian, keep the same interpretation rather than inventing a different file name.
        if let hash = target.firstIndex(of: "#") { target = String(target[..<hash]) }
        guard !target.isEmpty, let kind = AttachmentKind.kind(forPath: target) else { return nil }
        var width: Int?
        if parts.count == 2 {
            width = obsidianWidth(String(parts[1]))
        }
        return AttachmentEmbed(target: target, kind: kind, width: width)
    }

    private static func markdownImage(_ text: String) -> AttachmentEmbed? {
        guard text.hasPrefix("!["), let closeAlt = text.firstIndex(of: "]") else { return nil }
        let afterAlt = text.index(after: closeAlt)
        guard afterAlt < text.endIndex, text[afterAlt] == "(", text.hasSuffix(")") else { return nil }
        let alt = String(text[text.index(text.startIndex, offsetBy: 2)..<closeAlt])
        var destination = String(text[text.index(after: afterAlt)..<text.index(before: text.endIndex)])
            .trimmingCharacters(in: .whitespaces)
        if destination.hasPrefix("<"), destination.hasSuffix(">"), destination.count >= 2 {
            destination = String(destination.dropFirst().dropLast())
        } else if let space = destination.firstIndex(where: { $0 == " " || $0 == "\t" }) {
            // A title may follow the destination in Markdown. The destination itself is percent-encoded when it has spaces.
            destination = String(destination[..<space])
        }
        guard !destination.isEmpty, !destination.contains("\\") else { return nil }
        let prefix = destination.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
        guard !prefix.contains(":") else { return nil }
        let decoded = percentDecodeUTF8(destination)
        guard let kind = AttachmentKind.kind(forPath: decoded) else { return nil }
        var displayAlt = alt
        var width: Int?
        if let pipe = alt.lastIndex(of: "|"), let parsed = obsidianWidth(String(alt[alt.index(after: pipe)...])) {
            width = parsed
            displayAlt = String(alt[..<pipe]).trimmingCharacters(in: .whitespaces)
        } else if let parsed = obsidianWidth(alt) {
            width = parsed
            displayAlt = ""
        }
        return AttachmentEmbed(target: decoded, kind: kind, width: width, alt: displayAlt)
    }

    /// Obsidian's image size suffix: `300` or the width part of `300x200`.
    private static func obsidianWidth(_ text: String) -> Int? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        func positive(_ value: Int?) -> Int? {
            guard let value, value > 0 else { return nil }
            return value
        }
        if let width = positive(Int(trimmed)) { return width }
        guard let x = trimmed.firstIndex(of: "x") else { return nil }
        return positive(Int(trimmed[..<x]))
    }

    /// UTF-8 percent decoding that never drops bytes: malformed input stays usable as a literal file name.
    public static func percentDecodeUTF8(_ s: String) -> String {
        let bytes = Array(s.utf8)
        var out: [UInt8] = []
        var i = 0
        func hex(_ b: UInt8) -> UInt8? {
            if (0x30...0x39).contains(b) { return b - 0x30 }
            if (0x41...0x46).contains(b) { return b - 0x41 + 10 }
            if (0x61...0x66).contains(b) { return b - 0x61 + 10 }
            return nil
        }
        while i < bytes.count {
            if bytes[i] == 0x25, i + 2 < bytes.count, let hi = hex(bytes[i + 1]), let lo = hex(bytes[i + 2]) {
                out.append((hi << 4) | lo)
                i += 3
            } else {
                out.append(bytes[i])
                i += 1
            }
        }
        return String(decoding: out, as: UTF8.self)
    }
}
