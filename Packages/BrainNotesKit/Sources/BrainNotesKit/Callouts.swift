import Foundation

/// Canonical Obsidian callout families. Aliases (`caution`, `tldr`, `cite`, `done`, ...) map here while the original
/// type string remains available for the title fallback.
public enum CalloutKind: String, Sendable, Equatable {
    case note
    case abstract
    case info
    case todo
    case tip
    case success
    case question
    case warning
    case failure
    case danger
    case bug
    case example
    case quote

    public static func make(_ raw: String) -> CalloutKind {
        switch raw.lowercased() {
        case "abstract", "summary", "tldr": .abstract
        case "info": .info
        case "todo": .todo
        case "tip", "hint", "important": .tip
        case "success", "check", "done": .success
        case "question", "help", "faq": .question
        case "warning", "caution", "attention": .warning
        case "failure", "fail", "missing": .failure
        case "danger", "error": .danger
        case "bug": .bug
        case "example": .example
        case "quote", "cite": .quote
        default: .note
        }
    }
}

/// A contiguous Obsidian callout quote block. Ranges are document UTF-16 offsets.
public struct CalloutSpan: Sendable, Equatable {
    public enum FoldMarker: String, Sendable, Equatable {
        case expanded = "+"
        case collapsed = "-"
    }

    /// Whole callout including all paragraph terminators.
    public var range: NSRange
    /// First paragraph including its terminator.
    public var firstLineRange: NSRange
    /// Continuation paragraphs, empty when the callout has only its title line.
    public var bodyRange: NSRange
    /// Raw type as written, lowercased (`warning`, `tldr`, ...).
    public var type: String
    public var kind: CalloutKind
    /// Source range from `[` of `[!type]` through the end of the first line's custom title. The editor hides these
    /// bytes presentationally and draws the title instead.
    public var titleSourceRange: NSRange
    public var customTitle: String?
    public var foldMarker: FoldMarker?
    /// A lone `> [!note]` line has no foldable body even when it carries `+`/`-`.
    public var isFoldable: Bool { foldMarker != nil && bodyRange.length > 0 }

    public var displayTitle: String {
        if let customTitle, !customTitle.isEmpty { return customTitle }
        return type.prefix(1).uppercased() + String(type.dropFirst())
    }

    public var startsCollapsed: Bool { foldMarker == .collapsed && isFoldable }

    public init(range: NSRange, firstLineRange: NSRange, bodyRange: NSRange, type: String, titleSourceRange: NSRange,
                customTitle: String?, foldMarker: FoldMarker?) {
        self.range = range
        self.firstLineRange = firstLineRange
        self.bodyRange = bodyRange
        self.type = type
        self.kind = CalloutKind.make(type)
        self.titleSourceRange = titleSourceRange
        self.customTitle = customTitle
        self.foldMarker = foldMarker
    }
}

/// Finds contiguous quote blocks whose first line is `> [!type]`, outside fenced code. Raw Markdown is never altered.
public enum CalloutSections {
    private struct FirstLine {
        var type: String
        /// Relative to paragraph contents start.
        var titleStart: Int
        var titleEnd: Int
        var customTitle: String?
        var foldMarker: CalloutSpan.FoldMarker?
    }

    public static func scan(_ ns: NSString, fences: FencedCode) -> [CalloutSpan] {
        var paragraphs: [(contents: NSRange, enclosing: NSRange)] = []
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: [.byParagraphs, .substringNotRequired]) { _, contents, enclosing, _ in
            if enclosing.length > 0 { paragraphs.append((contents, enclosing)) }
        }
        var out: [CalloutSpan] = []
        var index = 0
        while index < paragraphs.count {
            let first = paragraphs[index]
            guard fences.role(ofParagraphAt: first.contents.location) == .none,
                  let parsed = parseFirstLine(ns.substring(with: first.contents)) else {
                index += 1
                continue
            }
            var end = index
            while end + 1 < paragraphs.count,
                  fences.role(ofParagraphAt: paragraphs[end + 1].contents.location) == .none,
                  isQuoteContinuation(ns.substring(with: paragraphs[end + 1].contents)) {
                end += 1
            }
            let firstStart = first.enclosing.location
            let firstEnd = NSMaxRange(first.enclosing)
            let bodyStart = firstEnd
            let bodyEnd = end == index ? firstEnd : NSMaxRange(paragraphs[end].enclosing)
            let titleStart = first.contents.location + parsed.titleStart
            let titleLength = max(0, first.contents.location + parsed.titleEnd - titleStart)
            out.append(CalloutSpan(
                range: NSRange(location: firstStart, length: bodyEnd - firstStart),
                firstLineRange: first.enclosing,
                bodyRange: NSRange(location: bodyStart, length: bodyEnd - bodyStart),
                type: parsed.type,
                titleSourceRange: NSRange(location: titleStart, length: titleLength),
                customTitle: parsed.customTitle,
                foldMarker: parsed.foldMarker
            ))
            index = end + 1
        }
        return out
    }

    /// First-line parser, exposed as a pure predicate for the styler's caret/typing edge cases.
    public static func isCalloutFirstLine(_ line: String) -> Bool { parseFirstLine(line) != nil }

    private static func parseFirstLine(_ line: String) -> FirstLine? {
        let u = Array(line.utf16)
        var i = 0
        var spaces = 0
        while i < u.count, u[i] == 0x20, spaces < 4 {
            i += 1
            spaces += 1
        }
        guard spaces <= 3, i < u.count, u[i] == 0x3E else { return nil } // >
        i += 1
        if i < u.count, u[i] == 0x20 || i < u.count && u[i] == 0x09 { i += 1 }
        guard i + 2 < u.count, u[i] == 0x5B, u[i + 1] == 0x21 else { return nil } // [!
        var j = i + 2
        while j < u.count {
            let c = u[j]
            let scalar = Unicode.Scalar(c)
            guard scalar?.properties.isAlphabetic == true || (0x30...0x39).contains(c) || c == 0x2D || c == 0x5F || c >= 0xD800 else { break }
            j += 1
        }
        guard j > i + 2, j < u.count, u[j] == 0x5D else { return nil } // ]
        let type = String(decoding: u[(i + 2)..<j], as: UTF16.self).lowercased()
        j += 1
        var marker: CalloutSpan.FoldMarker?
        if j < u.count, u[j] == 0x2B || j < u.count && u[j] == 0x2D {
            marker = u[j] == 0x2B ? .expanded : .collapsed
            j += 1
        }
        while j < u.count, u[j] == 0x20 || j < u.count && u[j] == 0x09 { j += 1 }
        var titleEnd = u.count
        while titleEnd > j, u[titleEnd - 1] == 0x20 || titleEnd > j && u[titleEnd - 1] == 0x09 { titleEnd -= 1 }
        let custom = titleEnd > j ? String(decoding: u[j..<titleEnd], as: UTF16.self) : nil
        return FirstLine(type: type, titleStart: i, titleEnd: u.count, customTitle: custom, foldMarker: marker)
    }

    private static func isQuoteContinuation(_ line: String) -> Bool {
        let u = Array(line.utf16)
        var i = 0
        var spaces = 0
        while i < u.count, u[i] == 0x20, spaces < 4 {
            i += 1
            spaces += 1
        }
        return spaces <= 3 && i < u.count && u[i] == 0x3E
    }
}
