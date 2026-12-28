import Foundation

/// One paragraph of Markdown source, taken apart: what kind of block it is and which ranges are syntax and which are
/// text. Pure, and it never changes a byte: the editor uses it to decide what each stretch of the file looks like.
/// Positions are UTF-16 offsets from the paragraph's start, the text views' own unit. Works line by line, so emphasis
/// does not run across a line break. Follows CommonMark's rules for which marks pair up, in a small form.
public enum HighlightColor: String, CaseIterable, Sendable, Equatable, Hashable {
    case mint
    case purple
    case pink
    case orange
    case amber

    public var label: String {
        switch self {
        case .mint: "Mint"
        case .purple: "Purple"
        case .pink: "Pink"
        case .orange: "Orange"
        case .amber: "Amber"
        }
    }
}

public enum MarkdownInline {
    public struct Span: Sendable, Equatable {
        public enum Kind: Sendable, Equatable {
            case bold, italic, strikethrough, underline, code
            case highlight(HighlightColor)
            case wikiLink(target: String)
            case link(url: String)
            /// An Obsidian inline tag. `name` is normalized without its leading `#`; the content range still includes it.
            case tag(name: String)
            /// TeX-style math. Delimiters are hidden by the editor; the source bytes stay untouched.
            case math(display: Bool)
            /// `[^id]` in prose.
            case footnoteReference(id: String)
            /// `[^id]:` at the start of a paragraph. The close range includes the colon.
            case footnoteDefinition(id: String)
            /// No marks, so nothing to hide.
            case bareURL
        }

        public var kind: Kind
        public var open: NSRange
        public var content: NSRange
        public var close: NSRange

        /// The marks and the text together.
        public var whole: NSRange { NSRange(location: open.location, length: NSMaxRange(close) - open.location) }
    }

    public enum Block: Sendable, Equatable {
        case plain
        case heading(Int)
        case bullet(level: Int)
        /// `box`: the offset of the one character between the brackets.
        case task(done: Bool, level: Int, box: Int)
        /// `marker`: the number and what follows it, which stay on screen.
        case numbered(marker: NSRange, level: Int)
        case quote
        case rule
        /// A ``` or ~~~ line.
        case fence
        /// A line between fences. Nothing in it is Markdown.
        case code
    }

    public struct Line: Sendable, Equatable {
        public var block: Block
        /// The block's own syntax, with any indent: `# `, `  - [ ] `, `> `. Shown as a glyph or a look instead. Of a numbered
        /// line, only its indent: the number stays.
        public var marker: NSRange?
        public var spans: [Span]
        /// Backslashes that make the next character plain.
        public var escapes: [NSRange]
        /// Empty paired inline delimiters (`****`, `~~~~`, `====`, `<u></u>`, `<mark></mark>`) hidden in Live Preview.
        public var emptyMarks: [NSRange] = []
        /// Where the text begins: behind the marker and any direction mark.
        public var textStart = 0
        /// The direction mark at this line's start, if it has one. Invisible, and no syntax: never among `marks`.
        public var directionMark: Int?
        /// A heading inside a list item or a quote, as in `- [ ] # a`: its marker, behind the block's own, and its level.
        public var innerHeadingMarker: NSRange?
        public var innerHeadingLevel: Int?
        /// True when a bullet item uses `+ ` (Apple Notes–style dashed list `–`).
        public var isDashedBullet: Bool = false
        /// Indentation level (`width / 2`) of an indented plain body paragraph (`  text`).
        public var plainIndentLevel: Int = 0

        /// A marker in front of the text, which what is typed must stay behind.
        public var hasBlockMarker: Bool {
            if case .numbered = block { return true }
            return marker != nil
        }

        /// The heading level this line's text reads at. 0 is body text.
        public var headingLevel: Int {
            if case let .heading(level) = block { return level }
            return innerHeadingLevel ?? 0
        }

        /// Everything that is syntax and not text, guaranteed sorted and pairwise disjoint.
        public var marks: [NSRange] {
            var raw: [NSRange] = []
            if let marker, marker.length > 0 { raw.append(marker) }
            if let innerHeadingMarker, innerHeadingMarker.length > 0 { raw.append(innerHeadingMarker) }
            for span in spans {
                if span.open.length > 0 { raw.append(span.open) }
                if span.close.length > 0 { raw.append(span.close) }
            }
            for esc in escapes where esc.length > 0 { raw.append(esc) }
            for em in emptyMarks where em.length > 0 { raw.append(em) }
            raw.sort { $0.location == $1.location ? $0.length < $1.length : $0.location < $1.location }
            var merged: [NSRange] = []
            merged.reserveCapacity(raw.count)
            for r in raw {
                if let last = merged.last, r.location < NSMaxRange(last) {
                    let end = max(NSMaxRange(last), NSMaxRange(r))
                    merged[merged.count - 1] = NSRange(location: last.location, length: end - last.location)
                } else {
                    merged.append(r)
                }
            }
            return merged
        }
    }

    public static func line(_ paragraph: String, fence: FencedCode.Role = .none, monostyled: Bool = false) -> Line {
        line(units: Array(paragraph.utf16), fence: fence, monostyled: monostyled)
    }

    public static func line(units u: [UInt16], fence: FencedCode.Role = .none, monostyled: Bool = false) -> Line {
        switch fence {
        case .opening, .closing:
            return Line(block: .fence, marker: NSRange(location: 0, length: u.count), spans: [], escapes: [], textStart: u.count)
        case .inside:
            guard monostyled else {
                return Line(block: .code, marker: nil, spans: [], escapes: [])
            }
            var idx = 0
            while idx < u.count, u[idx] == 0x20 || u[idx] == 0x09 { idx += 1 }
            var dirMark: Int?
            var scanStart = 0
            if idx < u.count, u[idx] == MarkdownLine.rightToLeftMark || u[idx] == MarkdownLine.leftToRightMark {
                dirMark = idx
                scanStart = idx + 1
            }
            var scanner = SpanScanner(u, from: scanStart)
            scanner.run()
            return Line(
                block: .code,
                marker: nil,
                spans: scanner.spans.sorted { $0.whole.location < $1.whole.location },
                escapes: scanner.escapes,
                emptyMarks: scanner.emptyMarks,
                textStart: dirMark.map { $0 + 1 } ?? 0,
                directionMark: dirMark
            )
        case .none:
            break
        }
        if isRule(u) { return Line(block: .rule, marker: NSRange(location: 0, length: u.count), spans: [], escapes: [], textStart: u.count) }

        let parsed = MarkdownLine(u)
        var block = Block.plain
        var marker: NSRange?
        var isDashed = false
        var plainIndentLevel = 0
        if let found = parsed.marker {
            let upTo = NSRange(location: 0, length: found.range.upperBound)
            let width = MarkdownLine.width(u, upTo: parsed.indentEnd)
            let level = width / 2
            switch found.kind {
            case let .heading(n):
                block = .heading(n)
                marker = upTo
            case .bullet:
                block = .bullet(level: level)
                marker = upTo
                isDashed = u[found.range.lowerBound] == 0x2B // '+'
            case let .task(done, box):
                block = .task(done: done, level: level, box: box)
                marker = upTo
            case .quote:
                block = .quote
                marker = upTo
            case .numbered:
                // The number is what a reader needs to see, so it stays. Nested, they are 3 apart: as far as `1. ` goes.
                block = .numbered(marker: NSRange(location: found.range.lowerBound, length: found.range.count), level: (width + 2) / 3)
                if parsed.indentEnd > 0 { marker = NSRange(location: 0, length: parsed.indentEnd) }
            }
        } else if parsed.indentEnd < u.count {
            let width = MarkdownLine.width(u, upTo: parsed.indentEnd)
            if width >= 2 {
                plainIndentLevel = width / 2
                marker = NSRange(location: 0, length: parsed.indentEnd)
            }
        }
        var scanner = SpanScanner(u, from: parsed.contentStart)
        scanner.run()
        return Line(block: block, marker: marker, spans: scanner.spans.sorted { $0.whole.location < $1.whole.location }, escapes: scanner.escapes,
                    emptyMarks: scanner.emptyMarks,
                    textStart: parsed.contentStart, directionMark: parsed.mark,
                    innerHeadingMarker: parsed.innerHeading.map { NSRange(location: $0.range.lowerBound, length: $0.range.count) },
                    innerHeadingLevel: parsed.innerHeading?.level,
                    isDashedBullet: isDashed,
                    plainIndentLevel: plainIndentLevel)
    }

    /// A table cell's text: inline marks and nothing else. A cell can't hold a heading or a list, so `# a` and `- a` in
    /// one say just that.
    public static func inline(units u: [UInt16]) -> Line {
        var scanner = SpanScanner(u, from: 0)
        scanner.run()
        return Line(block: .plain, marker: nil, spans: scanner.spans.sorted { $0.whole.location < $1.whole.location }, escapes: scanner.escapes, emptyMarks: scanner.emptyMarks)
    }

    /// The text of one line with its syntax gone: what a reader sees. For naming a note from its first line.
    public static func plainText(_ paragraph: String) -> String {
        let units = Array(paragraph.utf16)
        var keep = [Bool](repeating: true, count: units.count)
        for mark in line(units: units).marks {
            for i in mark.location..<NSMaxRange(mark) { keep[i] = false }
        }
        return String(decoding: units.indices.filter { keep[$0] }.map { units[$0] }, as: UTF16.self)
    }

    private static func isRule(_ u: [UInt16]) -> Bool {
        var i = 0
        while i < u.count, i < 3, u[i] == 0x20 { i += 1 }
        guard u.count == i + 3, let c = u.last, c == 0x2D || c == 0x2A || c == 0x5F else { return false } // - * _
        return u[i] == c && u[i + 1] == c
    }

}

// MARK: - one line's block syntax

/// `<indent><mark?><block marker?><mark?><heading marker?><mark?><text>`, in offsets from the paragraph's start. Shared by
/// the styling and the edit actions, so that what the bar writes and what the editor sees as a marker can't disagree.
struct MarkdownLine {
    enum Kind: Equatable {
        case task(done: Bool, box: Int)
        case bullet
        case heading(Int)
        case quote
        case numbered

        var isHeading: Bool {
            if case .heading = self { return true }
            return false
        }
    }

    static let rightToLeftMark: UInt16 = 0x200F
    static let leftToRightMark: UInt16 = 0x200E

    var indentEnd = 0
    /// A mark in front of the block marker. This app doesn't write that form, but a note can have it.
    var leadingMark: Int?
    var marker: (range: Range<Int>, kind: Kind)?
    var trailingMark: Int?
    /// A heading inside a list item or a quote: `- [ ] # a`.
    var innerHeading: (range: Range<Int>, level: Int)?
    var contentStart = 0

    var mark: Int? { leadingMark ?? trailingMark }

    /// Columns of indent. A tab counts for a level.
    static func width(_ u: [UInt16], upTo end: Int) -> Int {
        var width = 0
        for i in 0..<end { width += u[i] == 0x09 ? 2 : 1 }
        return width
    }

    init(_ u: [UInt16]) {
        func isMark(_ i: Int) -> Bool {
            i < u.count && (u[i] == Self.rightToLeftMark || u[i] == Self.leftToRightMark)
        }
        var i = 0
        while i < u.count, u[i] == 0x20 || u[i] == 0x09 { i += 1 }
        indentEnd = i
        if isMark(i) {
            leadingMark = i
            i += 1
        }
        if let found = Self.marker(in: u, at: i) {
            marker = found
            i = found.range.upperBound
        }
        if isMark(i) {
            trailingMark = i
            i += 1
        }
        if let marker, !marker.kind.isHeading, let inner = Self.heading(in: u, at: i) {
            innerHeading = inner
            i = inner.range.upperBound
            if trailingMark == nil, isMark(i) {
                trailingMark = i
                i += 1
            }
        }
        contentStart = i
    }

    private static func heading(in u: [UInt16], at i: Int) -> (range: Range<Int>, level: Int)? {
        var level = 0
        while i + level < u.count, u[i + level] == 0x23 { level += 1 } // #
        guard (1...6).contains(level), i + level < u.count, u[i + level] == 0x20 || u[i + level] == 0x09 else { return nil }
        return (i..<(i + level + 1), level)
    }

    private static func marker(in u: [UInt16], at i: Int) -> (range: Range<Int>, kind: Kind)? {
        func at(_ offset: Int) -> UInt16? { i + offset < u.count ? u[i + offset] : nil }
        let space: UInt16 = 0x20
        switch at(0) {
        case 0x2D?, 0x2A?, 0x2B?: // - * +
            guard at(1) == space else { return nil }
            let tick = at(3)
            if at(2) == 0x5B, tick == space || tick == 0x78 || tick == 0x58, at(4) == 0x5D, at(5) == space { // [ ], [x], [X]
                return (i..<(i + 6), .task(done: tick != space, box: i + 3))
            }
            return (i..<(i + 2), .bullet)
        case 0x23?: // #
            return heading(in: u, at: i).map { ($0.range, .heading($0.level)) }
        case 0x3E?: // >
            return at(1) == space ? (i..<(i + 2), .quote) : nil
        default:
            var digits = 0
            while let d = at(digits), (0x30...0x39).contains(d) { digits += 1 }
            guard (1...9).contains(digits), at(digits) == 0x2E || at(digits) == 0x29, at(digits + 1) == space else { return nil } // . )
            return (i..<(i + digits + 2), .numbered)
        }
    }
}

// MARK: - inline syntax

private struct SpanScanner {
    let u: [UInt16]
    let start: Int
    var spans: [MarkdownInline.Span] = []
    var escapes: [NSRange] = []
    var emptyMarks: [NSRange] = []
    private var delimiters: [Delimiter] = []
    /// The `](url)` ahead of a link whose text is being scanned.
    private var jumps: [Int: Int] = [:]
    /// Negative-lookup caches so unclosed inline delimiters and link parens stay strictly O(N).
    private var noClosingEquals = false
    private var noClosingUTag = false
    private var noClosingMarkTag = false
    private var unclosedBacktickRuns: Set<Int> = []
    private var parenPairs: [Int: Int]?

    private static let tagOpenU: [UInt16] = Array("<u>".utf16)
    private static let tagCloseU: [UInt16] = Array("</u>".utf16)
    private static let tagOpenMark: [UInt16] = Array("<mark>".utf16)
    private static let tagCloseMark: [UInt16] = Array("</mark>".utf16)
    private static let tagForbidMark: [UInt16] = Array("<mark".utf16)
    private static let tagMarkAttrPrefix: [UInt16] = Array("<mark data-color=\"".utf16)
    private static let schemeHTTP: [UInt16] = Array("http://".utf16)
    private static let schemeHTTPS: [UInt16] = Array("https://".utf16)

    private struct Delimiter {
        let char: UInt16
        var location: Int
        var count: Int
        let originalCount: Int
        let canOpen: Bool
        let canClose: Bool
    }

    init(_ units: [UInt16], from start: Int) {
        u = units
        self.start = start
    }

    mutating func run() {
        var i = start
        while i < u.count {
            if let next = jumps[i] {
                i = next
                continue
            }
            switch u[i] {
            case 0x5C: // \
                if i + 1 < u.count, isASCIIPunctuation(u[i + 1]) {
                    escapes.append(NSRange(location: i, length: 1))
                    i += 2
                } else {
                    i += 1
                }
            case 0x60: // `
                i = codeSpan(at: i)
            case 0x5B: // [
                if i + 1 < u.count, u[i + 1] == 0x5B {
                    i = wikiLink(at: i)
                } else if i + 1 < u.count, u[i + 1] == 0x5E {
                    i = footnote(at: i)
                } else {
                    i = link(at: i)
                }
            case 0x23: // #
                i = hashtag(at: i)
            case 0x24: // $
                i = math(at: i)
            case 0x21: // !
                i = image(at: i)
            case 0x68, 0x48: // h H
                i = bareURL(at: i)
            case 0x3D: // =
                i = equalHighlight(at: i)
            case 0x3C: // <
                i = inlineTag(at: i)
            case 0x2A, 0x5F, 0x7E: // * _ ~
                i = delimiterRun(at: i)
            default:
                i += 1
            }
        }
        pairDelimiters()
    }

    // MARK: code

    private mutating func codeSpan(at i: Int) -> Int {
        let size = run(of: 0x60, at: i)
        guard !unclosedBacktickRuns.contains(size) else { return i + size }
        var j = i + size
        while j < u.count {
            guard u[j] == 0x60 else {
                j += 1
                continue
            }
            let closing = run(of: 0x60, at: j)
            if closing == size, j > i + size {
                spans.append(.init(kind: .code,
                                   open: NSRange(location: i, length: size),
                                   content: NSRange(location: i + size, length: j - i - size),
                                   close: NSRange(location: j, length: size)))
                return j + size
            }
            j += closing
        }
        unclosedBacktickRuns.insert(size)
        return i + size
    }

    private func run(of char: UInt16, at i: Int) -> Int {
        var n = 0
        while i + n < u.count, u[i + n] == char { n += 1 }
        return n
    }

    // MARK: tags, math and footnotes

    /// `#tag` / `#nested/tag`, Obsidian style. Headings never reach this scanner (their `# ` prefix is already the
    /// block marker); bare URLs are consumed before their fragment; inline code is consumed as one opaque span.
    private mutating func hashtag(at i: Int) -> Int {
        // A tag does not start in the middle of a word or inside a second `#`.
        if i > start {
            let previous = u[i - 1]
            if isWordCharacter(previous) || previous == 0x5F || previous == 0x2D || previous == 0x23 { return i + 1 }
            // Schemeless URL fragments (`example.com/page#frag`) are not tags. Walk back only inside the same
            // whitespace-delimited token; punctuation such as `(#tag)` still leaves an empty token prefix.
            var back = i
            while back > start, !isWhiteSpace(u[back - 1]) { back -= 1 }
            if back < i {
                let prefix = u[back..<i]
                if prefix.contains(0x2E) || prefix.contains(0x2F) || prefix.contains(0x3A) { return i + 1 } // . / :
            }
        }
        var j = i + 1
        var sawLetter = false
        var sawDigitOnlyCandidate = false
        var previousWasSlash = false
        while j < u.count {
            let c = u[j]
            let scalar = Unicode.Scalar(c)
            let asciiDigit = (0x30...0x39).contains(c)
            let letter = scalar?.properties.isAlphabetic == true || c >= 0xD800
            let digit = asciiDigit || scalar?.properties.numericType != nil
            let separator = c == 0x5F || c == 0x2D // _ -
            let slash = c == 0x2F // /
            guard letter || digit || separator || slash else { break }
            if slash, previousWasSlash || j == i + 1 { break }
            if letter { sawLetter = true }
            if digit { sawDigitOnlyCandidate = true }
            previousWasSlash = slash
            j += 1
        }
        // A trailing slash is the start of another component that never arrived.
        while j > i + 1, u[j - 1] == 0x2F { j -= 1 }
        guard j > i + 1, sawLetter else { return i + 1 }
        _ = sawDigitOnlyCandidate
        let name = String(decoding: u[(i + 1)..<j], as: UTF16.self)
        spans.append(.init(kind: .tag(name: MarkdownTags.normalized(name) ?? name.lowercased()),
                           open: NSRange(location: i, length: 0),
                           content: NSRange(location: i, length: j - i),
                           close: NSRange(location: j, length: 0)))
        return j
    }

    /// `$x$` or `$$x$$` on one line, using Obsidian's currency guard: the opening dollar is not followed by
    /// whitespace; the closing dollar is not preceded by whitespace and is not followed by a digit.
    private mutating func math(at i: Int) -> Int {
        let dollars = run(of: 0x24, at: i)
        guard dollars == 1 || dollars == 2 else { return i + dollars }
        let display = dollars == 2
        let contentStart = i + dollars
        guard contentStart < u.count, !isWhiteSpace(u[contentStart]) else { return i + dollars }
        var j = contentStart
        while j < u.count {
            if u[j] == 0x5C { // \
                j += 2
                continue
            }
            guard u[j] == 0x24 else {
                j += 1
                continue
            }
            let closeRun = run(of: 0x24, at: j)
            if closeRun == dollars, j > contentStart, !isWhiteSpace(u[j - 1]) {
                let after = j + dollars
                let followedByDigit = after < u.count && (0x30...0x39).contains(u[after])
                if !followedByDigit {
                    spans.append(.init(kind: .math(display: display),
                                       open: NSRange(location: i, length: dollars),
                                       content: NSRange(location: contentStart, length: j - contentStart),
                                       close: NSRange(location: j, length: dollars)))
                    return after
                }
            }
            j += max(1, closeRun)
        }
        return i + dollars
    }

    /// `[^id]` and, at a paragraph's start, `[^id]:`. IDs are deliberately conservative ASCII-ish labels;
    /// anything else remains ordinary bracket text.
    private mutating func footnote(at i: Int) -> Int {
        var j = i + 2
        while j < u.count {
            let c = u[j]
            let scalar = Unicode.Scalar(c)
            let valid = scalar?.properties.isAlphabetic == true || (0x30...0x39).contains(c) || c == 0x5F || c == 0x2D || c == 0x2E || c >= 0xD800
            guard valid else { break }
            j += 1
        }
        guard j > i + 2, j < u.count, u[j] == 0x5D else { return i + 1 } // ]
        let isDefinition = i == start && j + 1 < u.count && u[j + 1] == 0x3A // :
        let id = String(decoding: u[(i + 2)..<j], as: UTF16.self)
        let closeLength = isDefinition ? 2 : 1
        spans.append(.init(kind: isDefinition ? .footnoteDefinition(id: id) : .footnoteReference(id: id),
                           open: NSRange(location: i, length: 2),
                           content: NSRange(location: i + 2, length: j - i - 2),
                           close: NSRange(location: j, length: closeLength)))
        return j + closeLength
    }

    // MARK: links

    private mutating func wikiLink(at i: Int) -> Int {
        var j = i + 2
        var pipe: Int?
        while j + 1 < u.count {
            let c = u[j]
            if c == 0x5D, u[j + 1] == 0x5D { break }
            if c == 0x5B || c == 0x5D { return i + 1 }
            if c == 0x7C, pipe == nil { pipe = j } // |
            j += 1
        }
        guard j + 1 < u.count, j > i + 2 else { return i + 1 }
        let targetEnd = pipe ?? j
        let contentStart = pipe.map { $0 + 1 } ?? i + 2
        guard targetEnd > i + 2, j > contentStart else { return i + 1 }
        let target = String(decoding: u[(i + 2)..<targetEnd], as: UTF16.self)
        spans.append(.init(kind: .wikiLink(target: target),
                           open: NSRange(location: i, length: contentStart - i),
                           content: NSRange(location: contentStart, length: j - contentStart),
                           close: NSRange(location: j, length: 2)))
        return j + 2
    }

    /// `[text](url)`. The text is scanned on from here, since it can hold emphasis.
    private mutating func link(at i: Int) -> Int {
        guard let (close, end, url) = linkTail(from: i) else { return i + 1 }
        spans.append(.init(kind: .link(url: url),
                           open: NSRange(location: i, length: 1),
                           content: NSRange(location: i + 1, length: close - i - 1),
                           close: NSRange(location: close, length: end - close)))
        jumps[close] = end
        return i + 1
    }

    /// An image isn't drawn here, so it stays as written.
    private mutating func image(at i: Int) -> Int {
        guard i + 1 < u.count, u[i + 1] == 0x5B, let (_, end, _) = linkTail(from: i + 1) else { return i + 1 }
        return end
    }

    /// From the `[`: the `]`, the end of `(...)` and the destination. No nested brackets in the text.
    private mutating func linkTail(from i: Int) -> (close: Int, end: Int, url: String)? {
        var j = i + 1
        while j < u.count, u[j] != 0x5D {
            if u[j] == 0x5B { return nil }
            if u[j] == 0x5C { j += 1 }
            j += 1
        }
        guard j > i + 1, j + 1 < u.count, u[j + 1] == 0x28 else { return nil }
        guard let k = matchingCloseParen(for: j + 1) else { return nil }
        let urlEnd = u[(j + 2)..<k].firstIndex(of: 0x20) ?? k
        return (j, k + 1, String(decoding: u[(j + 2)..<urlEnd], as: UTF16.self))
    }

    private mutating func matchingCloseParen(for openIndex: Int) -> Int? {
        if parenPairs == nil {
            var pairs: [Int: Int] = [:]
            var stack: [Int] = []
            for idx in start..<u.count {
                if u[idx] == 0x28 {
                    stack.append(idx)
                } else if u[idx] == 0x29, let open = stack.popLast() {
                    pairs[open] = idx
                }
            }
            parenPairs = pairs
        }
        return parenPairs?[openIndex]
    }

    private mutating func bareURL(at i: Int) -> Int {
        if i > start, isWordCharacter(u[i - 1]) { return i + 1 }
        let schemes = [Self.schemeHTTP, Self.schemeHTTPS]
        guard let scheme = schemes.first(where: { s in
            i + s.count <= u.count && s.indices.allSatisfy { lower(u[i + $0]) == s[$0] }
        }) else { return i + 1 }
        var end = i + scheme.count
        var openParens = 0
        var closeParens = 0
        while end < u.count, !isWhiteSpace(u[end]), u[end] != 0x3C, u[end] != 0x3E { // < >
            if u[end] == 0x28 { openParens += 1 }
            else if u[end] == 0x29 { closeParens += 1 }
            end += 1
        }
        // Trailing punctuation belongs to the sentence, and marks to whatever they close.
        while end > i + scheme.count {
            let c = u[end - 1]
            if c == 0x2E || c == 0x2C || c == 0x3B || c == 0x3A || c == 0x21 || c == 0x3F ||
                c == 0x27 || c == 0x22 || c == 0x2A || c == 0x5F || c == 0x7E {
                end -= 1
            } else if c == 0x29, closeParens > openParens {
                closeParens -= 1
                end -= 1
            } else {
                break
            }
        }
        guard end > i + scheme.count else { return i + 1 }
        spans.append(.init(kind: .bareURL,
                           open: NSRange(location: i, length: 0),
                           content: NSRange(location: i, length: end - i),
                           close: NSRange(location: end, length: 0)))
        return end
    }

    // MARK: underline & highlight

    /// `==text==` default highlight (mint). Scans inner content so nested bold/links continue to pair.
    private mutating func equalHighlight(at i: Int) -> Int {
        let count = run(of: 0x3D, at: i)
        if count == 4 {
            emptyMarks.append(NSRange(location: i, length: 4))
            return i + 4
        }
        guard count == 2 else { return i + count }
        if noClosingEquals { return i + 2 }
        let contentStart = i + 2
        guard contentStart < u.count, !isWhiteSpace(u[contentStart]) else { return i + 2 }
        var j = contentStart
        while j + 1 < u.count {
            if u[j] == 0x5C {
                j += 2
                continue
            }
            if u[j] == 0x3D {
                let closeRun = run(of: 0x3D, at: j)
                if closeRun == 2, j > contentStart {
                    guard !isWhiteSpace(u[j - 1]) else {
                        // Another `==` opener before any valid closer: leave this one plain so the inner `==` can pair cleanly.
                        return i + 2
                    }
                    spans.append(.init(
                        kind: .highlight(.mint),
                        open: NSRange(location: i, length: 2),
                        content: NSRange(location: contentStart, length: j - contentStart),
                        close: NSRange(location: j, length: 2)
                    ))
                    jumps[j] = j + 2
                    return contentStart
                }
                j += closeRun
                continue
            }
            j += 1
        }
        noClosingEquals = true
        return i + 2
    }

    /// Exact `<u>text</u>` and `<mark[ data-color="..."]>text</mark>` tags. All other `<` stay plain text.
    private mutating func inlineTag(at i: Int) -> Int {
        if matchesASCII(Self.tagOpenU, at: i) {
            guard !noClosingUTag else { return i + 1 }
            let contentStart = i + 3
            var reachedEnd = false
            if let close = findASCII(Self.tagCloseU, from: contentStart, forbid: Self.tagOpenU, reachedEnd: &reachedEnd) {
                if close == contentStart {
                    emptyMarks.append(NSRange(location: i, length: (close + 4) - i))
                    return close + 4
                }
                spans.append(.init(
                    kind: .underline,
                    open: NSRange(location: i, length: 3),
                    content: NSRange(location: contentStart, length: close - contentStart),
                    close: NSRange(location: close, length: 4)
                ))
                jumps[close] = close + 4
                return contentStart
            }
            if reachedEnd { noClosingUTag = true }
            return i + 1
        }
        if matchesASCII(Self.tagOpenMark, at: i) {
            guard !noClosingMarkTag else { return i + 1 }
            let contentStart = i + 6
            var reachedEnd = false
            if let close = findASCII(Self.tagCloseMark, from: contentStart, forbid: Self.tagForbidMark, reachedEnd: &reachedEnd) {
                if close == contentStart {
                    emptyMarks.append(NSRange(location: i, length: (close + 7) - i))
                    return close + 7
                }
                spans.append(.init(
                    kind: .highlight(.mint),
                    open: NSRange(location: i, length: 6),
                    content: NSRange(location: contentStart, length: close - contentStart),
                    close: NSRange(location: close, length: 7)
                ))
                jumps[close] = close + 7
                return contentStart
            }
            if reachedEnd { noClosingMarkTag = true }
            return i + 1
        }
        if matchesASCII(Self.tagMarkAttrPrefix, at: i) {
            guard !noClosingMarkTag else { return i + 1 }
            let colorStart = i + Self.tagMarkAttrPrefix.count
            var k = colorStart
            while k < u.count, u[k] != 0x22, k - colorStart < 16 { k += 1 } // "
            if k + 1 < u.count, u[k] == 0x22, u[k + 1] == 0x3E {
                let rawColor = String(decoding: u[colorStart..<k], as: UTF16.self).lowercased()
                if let color = HighlightColor(rawValue: rawColor) {
                    let openLen = (k + 2) - i
                    let contentStart = k + 2
                    var reachedEnd = false
                    if let close = findASCII(Self.tagCloseMark, from: contentStart, forbid: Self.tagForbidMark, reachedEnd: &reachedEnd) {
                        if close == contentStart {
                            emptyMarks.append(NSRange(location: i, length: (close + 7) - i))
                            return close + 7
                        }
                        spans.append(.init(
                            kind: .highlight(color),
                            open: NSRange(location: i, length: openLen),
                            content: NSRange(location: contentStart, length: close - contentStart),
                            close: NSRange(location: close, length: 7)
                        ))
                        jumps[close] = close + 7
                        return contentStart
                    }
                    if reachedEnd { noClosingMarkTag = true }
                }
            }
        }
        return i + 1
    }

    private func matchesASCII(_ target: [UInt16], at index: Int) -> Bool {
        guard index + target.count <= u.count else { return false }
        for offset in target.indices {
            if lower(u[index + offset]) != target[offset] { return false }
        }
        return true
    }

    private func findASCII(_ needle: [UInt16], from startIndex: Int, forbid: [UInt16], reachedEnd: inout Bool) -> Int? {
        let nLen = needle.count
        var cursor = startIndex
        while cursor + nLen <= u.count {
            if u[cursor] == 0x5C {
                cursor += 2
                continue
            }
            if matchesASCII(needle, at: cursor) {
                return cursor
            }
            if matchesASCII(forbid, at: cursor) {
                return nil
            }
            cursor += 1
        }
        reachedEnd = true
        return nil
    }

    // MARK: emphasis

    private mutating func delimiterRun(at i: Int) -> Int {
        let char = u[i]
        let count = run(of: char, at: i)
        // `~~` only: a single tilde is plain text; `~~~~` is an empty strikethrough pair.
        if char == 0x7E {
            if count == 4 {
                emptyMarks.append(NSRange(location: i, length: 4))
                return i + 4
            }
            if count != 2 { return i + count }
        }
        let before = i > start ? u[i - 1] : 0x20
        let after = i + count < u.count ? u[i + count] : 0x20
        let beforeWhite = isWhiteSpace(before), afterWhite = isWhiteSpace(after)
        let beforePunctuation = isPunctuation(before), afterPunctuation = isPunctuation(after)
        let left = !afterWhite && (!afterPunctuation || beforeWhite || beforePunctuation)
        let right = !beforeWhite && (!beforePunctuation || afterWhite || afterPunctuation)
        let canOpen: Bool, canClose: Bool
        if char == 0x5F { // _ inside a word is just an underscore.
            canOpen = left && (!right || beforePunctuation)
            canClose = right && (!left || afterPunctuation)
        } else {
            canOpen = left
            canClose = right
        }
        if canOpen || canClose {
            delimiters.append(Delimiter(char: char, location: i, count: count, originalCount: count, canOpen: canOpen, canClose: canClose))
        } else if char == 0x2A, count == 4 {
            // Standalone empty bold pair (`****` surrounded by whitespace or at line edges).
            emptyMarks.append(NSRange(location: i, length: 4))
        }
        return i + count
    }

    private mutating func pairDelimiters() {
        // CommonMark `openersBottom` memoization keeps delimiter pairing linear (`O(N)`) even on lines
        // containing thousands of unmatched `*`, `_`, or `~~` runs.
        var openersBottom: [Int: Int] = [:]
        var closer = 0
        while closer < delimiters.count {
            guard delimiters[closer].canClose, delimiters[closer].count > 0 else {
                closer += 1
                continue
            }
            let c = delimiters[closer]
            let bottomKey = (Int(c.char) << 3) | ((c.originalCount % 3) << 1) | (c.canOpen ? 1 : 0)
            let bottom = openersBottom[bottomKey] ?? -1
            var opener = closer - 1
            var found: Int?
            while opener > bottom {
                if delimiters[opener].char == c.char, delimiters[opener].canOpen, delimiters[opener].count > 0, !breaksRuleOfThree(opener, closer) {
                    found = opener
                    break
                }
                opener -= 1
            }
            guard let found else {
                openersBottom[bottomKey] = closer - 1
                if !delimiters[closer].canOpen {
                    delimiters[closer].count = 0
                }
                closer += 1
                continue
            }
            let use = delimiters[found].count >= 2 && delimiters[closer].count >= 2 ? 2 : 1
            let openAt = delimiters[found].location + delimiters[found].count - use
            let closeAt = delimiters[closer].location
            let kind: MarkdownInline.Span.Kind = delimiters[closer].char == 0x7E ? .strikethrough : use == 2 ? .bold : .italic
            spans.append(.init(kind: kind,
                               open: NSRange(location: openAt, length: use),
                               content: NSRange(location: openAt + use, length: closeAt - openAt - use),
                               close: NSRange(location: closeAt, length: use)))
            delimiters[found].count -= use
            delimiters[closer].count -= use
            delimiters[closer].location += use
            // Marks between a pair can't pair with anything outside it.
            for between in (found + 1)..<closer { delimiters[between].count = 0 }
            if delimiters[closer].count == 0 { closer += 1 }
        }
        // Bold still open at the line's end, as in `**Shana`: while it is being typed, or when its pair went to another
        // line. It reads as bold to the end of the line, with the mark hidden like any other. Not `2**n`, which can close
        // as well as open, and only ever bold: a lone `*` or `_` in front of a word is too often just that character.
        for delimiter in delimiters {
            if delimiter.char == 0x2A && delimiter.originalCount == 2 && delimiter.count == 2 && delimiter.canOpen && !delimiter.canClose {
                spans.append(.init(kind: .bold,
                                   open: NSRange(location: delimiter.location, length: 2),
                                   content: NSRange(location: delimiter.location + 2, length: u.count - delimiter.location - 2),
                                   close: NSRange(location: u.count, length: 0)))
            } else if delimiter.char == 0x2A && delimiter.originalCount == 4 && delimiter.count == 4 {
                // Unpaired `****` (e.g. `2. ****The 14-...` left over after deleting bold text): hide instead of leaking raw syntax.
                emptyMarks.append(NSRange(location: delimiter.location, length: 4))
            }
        }
    }

    private func breaksRuleOfThree(_ a: Int, _ b: Int) -> Bool {
        let opener = delimiters[a], closer = delimiters[b]
        guard opener.canClose || closer.canOpen else { return false }
        return (opener.originalCount + closer.originalCount) % 3 == 0 && !(opener.originalCount % 3 == 0 && closer.originalCount % 3 == 0)
    }

    // MARK: characters

    private func lower(_ c: UInt16) -> UInt16 { (0x41...0x5A).contains(c) ? c + 32 : c }

    private func isASCIIPunctuation(_ c: UInt16) -> Bool {
        (0x21...0x2F).contains(c) || (0x3A...0x40).contains(c) || (0x5B...0x60).contains(c) || (0x7B...0x7E).contains(c)
    }

    private func isWhiteSpace(_ c: UInt16) -> Bool {
        Unicode.Scalar(c)?.properties.isWhitespace ?? false
    }

    private func isPunctuation(_ c: UInt16) -> Bool {
        if c < 0x80 { return isASCIIPunctuation(c) }
        guard let scalar = Unicode.Scalar(c) else { return false }
        switch scalar.properties.generalCategory {
        case .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation, .initialPunctuation, .finalPunctuation, .otherPunctuation,
             .mathSymbol, .currencySymbol, .modifierSymbol, .otherSymbol:
            return true
        default:
            return false
        }
    }

    private func isWordCharacter(_ c: UInt16) -> Bool {
        guard let scalar = Unicode.Scalar(c) else { return true }
        return scalar.properties.isAlphabetic || (0x30...0x39).contains(c)
    }
}

// MARK: - fenced code

/// Which lines of a note are fenced code. This takes state across paragraphs, so it is worked out for the whole note on
/// load and again only when an edit touches a fence line. Same rule as the note view: up to three spaces, then ``` or
/// ~~~; the same three characters close it; an unclosed fence runs to the end of the note.
public struct FencedCode: Sendable, Equatable {
    public enum Role: Sendable, Equatable {
        case none, opening, inside, closing
    }

    public struct Block: Sendable, Equatable {
        /// Paragraph ranges, line endings included.
        public var opening: NSRange
        public var closing: NSRange?
        /// True when the opening fence specifies a language/info string (e.g. ```swift), distinguishing literal code from bare ``` Monostyled blocks.
        public var hasInfoString: Bool

        public init(opening: NSRange, closing: NSRange?, hasInfoString: Bool = false) {
            self.opening = opening
            self.closing = closing
            self.hasInfoString = hasInfoString
        }
    }

    public private(set) var blocks: [Block] = []

    public init() {}

    public init(text: NSString) {
        var found: [Block] = []
        var open: (range: NSRange, mark: [UInt16], hasInfo: Bool)?
        text.enumerateSubstrings(in: NSRange(location: 0, length: text.length), options: [.byParagraphs, .substringNotRequired]) { _, paragraph, enclosing, _ in
            guard let info = Self.fenceMark(text, paragraph: paragraph, isClosing: open != nil) else { return }
            if let current = open {
                guard info.mark == current.mark else { return }
                found.append(Block(opening: current.range, closing: enclosing, hasInfoString: current.hasInfo))
                open = nil
            } else {
                open = (enclosing, info.mark, info.hasInfo)
            }
        }
        if let open { found.append(Block(opening: open.range, closing: nil, hasInfoString: open.hasInfo)) }
        blocks = found
    }

    public func role(ofParagraphAt location: Int) -> Role {
        var low = 0, high = blocks.count - 1
        while low <= high {
            let mid = (low + high) / 2
            let block = blocks[mid]
            if location < block.opening.location {
                high = mid - 1
            } else if let closing = block.closing, location >= NSMaxRange(closing) {
                low = mid + 1
            } else if location < NSMaxRange(block.opening) {
                return .opening
            } else if let closing = block.closing, location >= closing.location {
                return .closing
            } else {
                return .inside
            }
        }
        return .none
    }

    /// True when `location` is inside a bare fenced block (`Monostyled`, no language info string).
    public func isMonostyled(at location: Int) -> Bool {
        var low = 0, high = blocks.count - 1
        while low <= high {
            let mid = (low + high) / 2
            let block = blocks[mid]
            if location < block.opening.location {
                high = mid - 1
            } else if let closing = block.closing, location >= NSMaxRange(closing) {
                low = mid + 1
            } else if location < NSMaxRange(block.opening) {
                return false
            } else if let closing = block.closing, location >= closing.location {
                return false
            } else {
                return !block.hasInfoString
            }
        }
        return false
    }

    public func allowsInlineFormatting(at location: Int) -> Bool {
        role(ofParagraphAt: location) == .none || isMonostyled(at: location)
    }

    /// True if any paragraph touching `range` looks like a fence line, the one right after it included: a line ending
    /// typed into a line can leave a fence at the start of the next.
    public static func hasFenceLine(_ text: NSString, in range: NSRange) -> Bool {
        var found = false
        let reach = NSRange(location: range.location, length: min(range.length + 1, text.length - range.location))
        let lines = text.paragraphRange(for: reach)
        #if canImport(Darwin)
        text.enumerateSubstrings(in: lines, options: [.byParagraphs, .substringNotRequired]) { _, paragraph, _, stop in
            if fenceMark(text, paragraph: paragraph, isClosing: true) != nil {
                found = true
                stop.pointee = true
            }
        }
        #else
        // swift-corelibs-foundation's `.byParagraphs` enumeration ignores its range and walks the whole string, so
        // off Apple the paragraphs are stepped through by hand.
        var at = lines.location
        while at < NSMaxRange(lines), !found {
            var end = 0, contentsEnd = 0
            text.getParagraphStart(nil, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: at, length: 0))
            let paragraph = NSRange(location: at, length: contentsEnd - at)
            if fenceMark(text, paragraph: paragraph, isClosing: true) != nil { found = true }
            at = max(end, at + 1)
        }
        #endif
        return found
    }

    /// Keeps the offsets right after an edit: `edited` is the new text's range, `delta` the change in length. True if it
    /// touched a fence line, so that the note must be scanned again.
    public mutating func textChanged(edited: NSRange, delta: Int) -> Bool {
        let oldEnd = NSMaxRange(edited) - delta
        var touched = false
        func mapped(_ r: NSRange) -> NSRange {
            if NSMaxRange(r) <= edited.location, !(NSMaxRange(r) == edited.location && r.length == 0) { return r }
            if r.location >= oldEnd { return NSRange(location: r.location + delta, length: r.length) }
            let start = min(r.location, edited.location)
            return NSRange(location: start, length: max(NSMaxRange(r) + delta, NSMaxRange(edited)) - start)
        }
        func touches(_ r: NSRange) -> Bool { r.location <= oldEnd && edited.location < NSMaxRange(r) }
        for i in blocks.indices {
            if touches(blocks[i].opening) { touched = true }
            if let closing = blocks[i].closing, touches(closing) { touched = true }
            blocks[i].opening = mapped(blocks[i].opening)
            blocks[i].closing = blocks[i].closing.map(mapped)
        }
        return touched
    }

    /// The fence's three characters, if this paragraph is a fence line. A closing line can be indented any amount, as
    /// in the note view; an opening one by at most three spaces.
    private static func fenceMark(_ text: NSString, paragraph: NSRange, isClosing: Bool) -> (mark: [UInt16], hasInfo: Bool)? {
        var i = paragraph.location
        let end = NSMaxRange(paragraph)
        while i < end, text.character(at: i) == 0x20 { i += 1 }
        guard isClosing || i - paragraph.location <= 3, i + 3 <= end else { return nil }
        let c = text.character(at: i)
        guard c == 0x60 || c == 0x7E, text.character(at: i + 1) == c, text.character(at: i + 2) == c else { return nil }
        var j = i + 3
        while j < end, text.character(at: j) == c { j += 1 }
        while j < end, text.character(at: j) == 0x20 || text.character(at: j) == 0x09 { j += 1 }
        return ([c, c, c], j < end)
    }
}
