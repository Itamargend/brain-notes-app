import Foundation

/// A display-math block delimited by lines containing only `$$` (plus surrounding whitespace), outside fenced code.
public struct DisplayMathBlock: Sendable, Equatable {
    public enum Role: Sendable, Equatable {
        case none
        case opening
        case content
        case closing
    }

    public var range: NSRange
    public var openingRange: NSRange
    public var contentRange: NSRange
    public var closingRange: NSRange?

    public init(range: NSRange, openingRange: NSRange, contentRange: NSRange, closingRange: NSRange?) {
        self.range = range
        self.openingRange = openingRange
        self.contentRange = contentRange
        self.closingRange = closingRange
    }
}

public enum DisplayMathBlocks {
    public static func scan(_ ns: NSString, fences: FencedCode) -> [DisplayMathBlock] {
        var paragraphs: [(contents: NSRange, enclosing: NSRange)] = []
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: [.byParagraphs, .substringNotRequired]) { _, contents, enclosing, _ in
            if contents.length > 0 { paragraphs.append((contents, enclosing)) }
        }
        func delimiter(_ paragraph: (contents: NSRange, enclosing: NSRange)) -> Bool {
            ns.substring(with: paragraph.contents).trimmingCharacters(in: .whitespaces) == "$$"
        }
        var out: [DisplayMathBlock] = []
        var index = 0
        while index < paragraphs.count {
            let first = paragraphs[index]
            guard fences.role(ofParagraphAt: first.contents.location) == .none, delimiter(first) else {
                index += 1
                continue
            }
            var close: Int?
            var look = index + 1
            while look < paragraphs.count {
                if fences.role(ofParagraphAt: paragraphs[look].contents.location) == .none, delimiter(paragraphs[look]) {
                    close = look
                    break
                }
                look += 1
            }
            let endIndex = close ?? paragraphs.count - 1
            let contentStart = NSMaxRange(first.enclosing)
            let contentEnd = close.map { paragraphs[$0].enclosing.location } ?? NSMaxRange(paragraphs[endIndex].enclosing)
            let finalEnd = close.map { NSMaxRange(paragraphs[$0].enclosing) } ?? NSMaxRange(paragraphs[endIndex].enclosing)
            out.append(DisplayMathBlock(
                range: NSRange(location: first.enclosing.location, length: finalEnd - first.enclosing.location),
                openingRange: first.enclosing,
                contentRange: NSRange(location: contentStart, length: max(0, contentEnd - contentStart)),
                closingRange: close.map { paragraphs[$0].enclosing }
            ))
            index = endIndex + 1
        }
        return out
    }

    public static func role(at location: Int, in blocks: [DisplayMathBlock]) -> DisplayMathBlock.Role {
        for block in blocks {
            if NSLocationInRange(location, block.openingRange) { return .opening }
            if let close = block.closingRange, NSLocationInRange(location, close) { return .closing }
            if NSLocationInRange(location, block.contentRange) { return .content }
        }
        return .none
    }
}
