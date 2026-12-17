import Foundation

/// One ATX heading (`#`..`######`) and the body range it owns up to the next heading of equal or higher level.
/// All ranges are UTF-16 offsets matching `NSString` / `NSTextStorage`. Never mutates note bytes.
public struct HeadingSection: Sendable, Equatable {
    /// Full enclosing paragraph range of the heading line (including any trailing newline).
    public var headingRange: NSRange
    /// Content range of the heading line (excluding any trailing newline).
    public var headingContentsRange: NSRange
    /// All paragraphs owned by this heading until the next heading with `level <= self.level` or end of document.
    public var bodyRange: NSRange
    /// ATX heading level `1...6`.
    public var level: Int
    /// True for a level-1 document title on the very first non-empty paragraph (stays expanded).
    public var isTopTitle: Bool
    /// Number of non-empty paragraphs inside `bodyRange`.
    public var bodyParagraphCount: Int

    public init(
        headingRange: NSRange,
        headingContentsRange: NSRange,
        bodyRange: NSRange,
        level: Int,
        isTopTitle: Bool,
        bodyParagraphCount: Int
    ) {
        self.headingRange = headingRange
        self.headingContentsRange = headingContentsRange
        self.bodyRange = bodyRange
        self.level = level
        self.isTopTitle = isTopTitle
        self.bodyParagraphCount = bodyParagraphCount
    }

    /// Whether this heading displays a disclosure chevron and can fold/unfold.
    public var isFoldable: Bool {
        !isTopTitle && bodyRange.length > 0 && bodyParagraphCount > 0
    }
}

/// Pure, O(N) scanner for collapsible ATX heading sections outside fenced code blocks.
public enum HeadingSections {
    /// Scans `ns` once and returns every ATX heading in document order with its owned `bodyRange`.
    public static func scan(_ ns: NSString, fences: FencedCode) -> [HeadingSection] {
        let totalLength = ns.length
        guard totalLength > 0 else { return [] }

        struct RawHeading {
            var headingRange: NSRange
            var headingContentsRange: NSRange
            var level: Int
            var isTopTitle: Bool
            var nonEmptyBeforeBody: Int
        }

        var headings: [RawHeading] = []
        var nonEmptyParagraphIndex = 0
        var seenAnyNonEmpty = false

        var at = 0
        var peek = [UInt16](repeating: 0, count: 16)
        while at < totalLength {
            var start = 0, end = 0, contentsEnd = 0
            ns.getParagraphStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: at, length: 0))
            let contentLen = contentsEnd - start
            let isNonEmpty = !isBlankParagraph(ns, start: start, length: contentLen)

            if fences.role(ofParagraphAt: start) == .none,
               let level = atxHeadingLevel(in: ns, start: start, length: contentLen, buffer: &peek) {
                let isTopTitle = !seenAnyNonEmpty && level == 1
                headings.append(RawHeading(
                    headingRange: NSRange(location: start, length: end - start),
                    headingContentsRange: NSRange(location: start, length: contentLen),
                    level: level,
                    isTopTitle: isTopTitle,
                    nonEmptyBeforeBody: nonEmptyParagraphIndex + (isNonEmpty ? 1 : 0)
                ))
            }

            if isNonEmpty {
                seenAnyNonEmpty = true
                nonEmptyParagraphIndex += 1
            }

            if end <= at { break }
            at = end
        }

        guard !headings.isEmpty else { return [] }

        // Resolve each heading's bodyRange: from NSMaxRange(headingRange) up to the next heading with level <= self.level (or EOF).
        // Also compute nonEmptyCount up to each stopping boundary cleanly using a monotonic stack in O(H).
        var endOffsets = [Int](repeating: totalLength, count: headings.count)
        var nonEmptyAtEnd = [Int](repeating: nonEmptyParagraphIndex, count: headings.count)
        var stack: [Int] = []
        stack.reserveCapacity(8)

        for i in headings.indices {
            let level = headings[i].level
            let boundaryOffset = headings[i].headingRange.location
            // Non-empty paragraphs strictly before this heading = nonEmptyBeforeBody - 1 (since a heading itself is non-empty).
            let nonEmptyBeforeThisHeading = max(0, headings[i].nonEmptyBeforeBody - 1)
            while let top = stack.last, headings[top].level >= level {
                endOffsets[top] = boundaryOffset
                nonEmptyAtEnd[top] = nonEmptyBeforeThisHeading
                stack.removeLast()
            }
            stack.append(i)
        }

        var result: [HeadingSection] = []
        result.reserveCapacity(headings.count)
        for i in headings.indices {
            let h = headings[i]
            let bodyStart = NSMaxRange(h.headingRange)
            let bodyEnd = max(bodyStart, endOffsets[i])
            let bodyCount = max(0, nonEmptyAtEnd[i] - h.nonEmptyBeforeBody)
            result.append(HeadingSection(
                headingRange: h.headingRange,
                headingContentsRange: h.headingContentsRange,
                bodyRange: NSRange(location: bodyStart, length: bodyEnd - bodyStart),
                level: h.level,
                isTopTitle: h.isTopTitle,
                bodyParagraphCount: bodyCount
            ))
        }
        return result
    }

    public static func scan(_ text: String, fences: FencedCode? = nil) -> [HeadingSection] {
        let ns = text as NSString
        return scan(ns, fences: fences ?? FencedCode(text: ns))
    }

    /// Merges the `bodyRange`s of all currently collapsed foldable headings into sorted, pairwise-disjoint ranges.
    public static func foldedRanges(collapsedStarts: Set<Int>, in sections: [HeadingSection]) -> [NSRange] {
        guard !collapsedStarts.isEmpty, !sections.isEmpty else { return [] }
        var out: [NSRange] = []
        out.reserveCapacity(collapsedStarts.count)
        for section in sections where section.isFoldable && collapsedStarts.contains(section.headingRange.location) {
            let r = section.bodyRange
            guard r.length > 0 else { continue }
            if let last = out.last, r.location <= NSMaxRange(last) {
                let end = max(NSMaxRange(last), NSMaxRange(r))
                out[out.count - 1] = NSRange(location: last.location, length: end - last.location)
            } else {
                out.append(r)
            }
        }
        return out
    }

    /// Binary search: true when `location` falls inside any sorted, disjoint folded range.
    public static func isFolded(location: Int, in foldedRanges: [NSRange]) -> Bool {
        guard !foldedRanges.isEmpty else { return false }
        var lo = 0, hi = foldedRanges.count - 1
        while lo <= hi {
            let mid = (lo + hi) >> 1
            let r = foldedRanges[mid]
            if location < r.location {
                hi = mid - 1
            } else if location >= NSMaxRange(r) {
                lo = mid + 1
            } else {
                return true
            }
        }
        return false
    }

    /// Binary search: finds the heading section starting at `paragraphStart`, if any.
    public static func section(startingAt paragraphStart: Int, in sections: [HeadingSection]) -> HeadingSection? {
        guard !sections.isEmpty else { return nil }
        var lo = 0, hi = sections.count - 1
        while lo <= hi {
            let mid = (lo + hi) >> 1
            let loc = sections[mid].headingRange.location
            if paragraphStart < loc {
                hi = mid - 1
            } else if paragraphStart > loc {
                lo = mid + 1
            } else {
                return sections[mid]
            }
        }
        return nil
    }

    /// Returns the heading starts of every collapsed foldable heading whose `bodyRange` contains `selection`
    /// (for auto-unfolding on caret movement, Find in Note, or edits inside a folded section).
    public static func collapsedHeadingsContaining(
        selection: NSRange,
        collapsedStarts: Set<Int>,
        in sections: [HeadingSection]
    ) -> [Int] {
        guard !collapsedStarts.isEmpty, !sections.isEmpty else { return [] }
        var hits: [Int] = []
        for section in sections where section.isFoldable && collapsedStarts.contains(section.headingRange.location) {
            let body = section.bodyRange
            guard body.length > 0 else { continue }
            if selection.length == 0 {
                if selection.location >= body.location && selection.location < NSMaxRange(body) {
                    hits.append(section.headingRange.location)
                }
            } else {
                if NSIntersectionRange(selection, body).length > 0 {
                    hits.append(section.headingRange.location)
                }
            }
        }
        return hits
    }

    /// Remaps `collapsedStarts` after an edit `(edited, delta)`, dropping any heading whose start was deleted.
    /// Edits strictly inside a collapsed heading's body also unfold that heading so changes are never hidden.
    public static func remapCollapsedStarts(
        _ collapsedStarts: Set<Int>,
        oldSections: [HeadingSection],
        edited: NSRange,
        delta: Int
    ) -> Set<Int> {
        guard !collapsedStarts.isEmpty else { return [] }
        let oldEditEnd = NSMaxRange(edited) - delta
        var out: Set<Int> = []
        out.reserveCapacity(collapsedStarts.count)
        for section in oldSections where collapsedStarts.contains(section.headingRange.location) {
            let start = section.headingRange.location
            let body = section.bodyRange
            // If the edit touched inside or at the start of the folded body, unfold this section so the edit is visible.
            let touchesBody = body.length > 0 && (
                (edited.location >= body.location && edited.location < NSMaxRange(body))
                    || (edited.location < body.location && oldEditEnd > body.location)
            )
            if touchesBody {
                continue
            }
            if start < edited.location {
                out.insert(start)
            } else if start >= oldEditEnd {
                out.insert(max(0, start + delta))
            } else if start == edited.location && delta >= 0 {
                // Inserted right at the heading start (e.g., typing inside/before) — keep if it still parses as a heading.
                out.insert(start)
            }
        }
        return out
    }

    /// Matches `MarkdownLine`'s exact ATX heading prefix rule (`<indent><mark?><1..6 '#' ><space|tab>`) without allocating.
    private static func atxHeadingLevel(in ns: NSString, start: Int, length: Int, buffer: inout [UInt16]) -> Int? {
        guard length >= 2 else { return nil }
        // Fast scan past any leading spaces/tabs and optional bidi direction mark.
        var i = 0
        while i < length {
            let c = ns.character(at: start + i)
            if c == 0x20 || c == 0x09 {
                i += 1
            } else {
                break
            }
        }
        if i < length {
            let c = ns.character(at: start + i)
            if c == MarkdownLine.rightToLeftMark || c == MarkdownLine.leftToRightMark {
                i += 1
            }
        }
        let rem = min(8, length - i)
        guard rem >= 2 else { return nil }
        ns.getCharacters(&buffer, range: NSRange(location: start + i, length: rem))
        var level = 0
        while level < rem, buffer[level] == 0x23 { level += 1 }
        guard (1...6).contains(level), level < rem, buffer[level] == 0x20 || buffer[level] == 0x09 else {
            return nil
        }
        return level
    }

    private static func isBlankParagraph(_ ns: NSString, start: Int, length: Int) -> Bool {
        guard length > 0 else { return true }
        for offset in 0..<length {
            let c = ns.character(at: start + offset)
            if c != 0x20 && c != 0x09 && c != 0x0D && c != 0x0A && c != MarkdownLine.rightToLeftMark && c != MarkdownLine.leftToRightMark {
                return false
            }
        }
        return true
    }
}
