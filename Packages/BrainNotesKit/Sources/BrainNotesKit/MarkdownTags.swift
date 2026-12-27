import BrainMerge
import Foundation

/// Obsidian-style tags, kept as a pure document concern. The editor only styles `#tag` spans; indexing and search
/// read the same normalized names without ever rewriting a note.
public enum MarkdownTags {
    public struct SearchQuery: Sendable, Equatable {
        public var tags: [String]
        public var text: String

        public init(tags: [String], text: String) {
            self.tags = tags
            self.text = text
        }
    }

    /// A tag name as compared and indexed: no leading `#`, Unicode/case-folded, or nil when the text cannot be a tag.
    /// Purely numeric tags (`#1`, `#2026`) are deliberately rejected, as in Obsidian.
    public static func normalized(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if (s.hasPrefix("\"") && s.hasSuffix("\"")) || (s.hasPrefix("'") && s.hasSuffix("'")), s.count >= 2 {
            s.removeFirst()
            s.removeLast()
        }
        while s.hasPrefix("#") { s.removeFirst() }
        while s.hasSuffix("/") { s.removeLast() }
        guard !s.isEmpty, !s.contains("//") else { return nil }
        var sawLetter = false
        for scalar in s.unicodeScalars {
            if scalar.properties.isAlphabetic {
                sawLetter = true
                continue
            }
            if scalar.properties.numericType != nil || scalar == "_" || scalar == "-" || scalar == "/" { continue }
            return nil
        }
        guard sawLetter else { return nil }
        return foldKey(s)
    }

    /// `tags` plus their hierarchical parents: `#a/b/c` matches `#a`, `#a/b` and `#a/b/c`.
    public static func expanded(_ tags: [String]) -> [String] {
        var out: Set<String> = []
        for raw in tags {
            guard let tag = normalized(raw) else { continue }
            let parts = tag.split(separator: "/", omittingEmptySubsequences: false)
            for count in 1...parts.count {
                out.insert(parts.prefix(count).joined(separator: "/"))
            }
        }
        return out.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
    }

    /// Tags in `tags:` frontmatter. Handles a YAML list, an inline array, and comma/space-separated scalar values,
    /// with or without leading `#` on each item.
    public static func frontmatterTags(in frontmatter: String) -> [String] {
        let lines = NoteText.lines(frontmatter)
        var out: [String] = []
        var index = 0
        while index < lines.count {
            let line = lines[index]
            guard isKeyLine(line), let colon = line.firstIndex(of: ":") else {
                index += 1
                continue
            }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            guard key == "tags" else {
                index += 1
                continue
            }
            var value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            if value.isEmpty {
                var next = index + 1
                while next < lines.count {
                    let itemLine = lines[next]
                    let trimmed = itemLine.trimmingCharacters(in: .whitespaces)
                    // YAML permits both indented sequences and indentless sequences directly under a key.
                    // A real item is `-` followed by whitespace (or nothing), so the frontmatter's own
                    // closing `---` delimiter can never be mistaken for one.
                    guard isYAMLListItem(trimmed) else { break }
                    let item = trimmed.dropFirst().trimmingCharacters(in: .whitespaces)
                    if let tag = normalized(stripYAMLComment(item)) { out.append(tag) }
                    next += 1
                }
                index = next
            } else {
                if value.hasPrefix("["), let close = value.firstIndex(of: "]") {
                    value = String(value[value.index(after: value.startIndex)..<close])
                }
                for piece in splitScalarTags(stripYAMLComment(value)) {
                    if let tag = normalized(piece) { out.append(tag) }
                }
                index += 1
            }
        }
        return expanded(out)
    }

    /// Inline tags in the note body, ignoring fenced code. Inline code and URL fragments are excluded by
    /// `MarkdownInline`'s own scanner.
    public static func inlineTags(inBody body: String) -> [String] {
        let ns = body as NSString
        let fences = FencedCode(text: ns)
        var out: [String] = []
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: [.byParagraphs, .substringNotRequired]) { _, contents, _, _ in
            guard contents.length > 0, fences.role(ofParagraphAt: contents.location) == .none else { return }
            // Most paragraphs never contain a tag. The cheap byte-level gate keeps indexing large vaults linear
            // without paying the full inline-Markdown scanner for every prose line.
            var hasHash = false
            for offset in 0..<contents.length where ns.character(at: contents.location + offset) == 0x23 {
                hasHash = true
                break
            }
            guard hasHash else { return }
            var units = [UInt16](repeating: 0, count: contents.length)
            ns.getCharacters(&units, range: contents)
            for span in MarkdownInline.line(units: units).spans {
                if case let .tag(name) = span.kind { out.append(name) }
            }
        }
        return expanded(out)
    }

    /// Every tag a note carries: YAML frontmatter plus inline body tags.
    public static func all(in text: String) -> [String] {
        let (frontmatter, body) = NoteText.split(text)
        var set = Set(frontmatterTags(in: frontmatter))
        set.formUnion(inlineTags(inBody: body))
        return set.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
    }

    /// Splits a user search query into tag filters and the remaining full-text query. `#tag` tokens are exact
    /// whitespace-delimited tokens; other punctuation stays in the FTS query.
    public static func parseSearchQuery(_ query: String) -> SearchQuery {
        var tags: [String] = []
        var words: [String] = []
        for raw in query.split(whereSeparator: { $0.isWhitespace }) {
            let token = String(raw)
            if token.hasPrefix("#"), let tag = normalized(token) {
                tags.append(tag)
            } else {
                words.append(token)
            }
        }
        return SearchQuery(tags: expanded(tags), text: words.joined(separator: " "))
    }

    private static func isYAMLListItem(_ trimmedLine: String) -> Bool {
        guard trimmedLine.first == "-" else { return false }
        let rest = trimmedLine.dropFirst()
        return rest.isEmpty || rest.first?.isWhitespace == true
    }

    private static func isKeyLine(_ line: String) -> Bool {
        guard let first = line.first else { return false }
        return first != " " && first != "\t" && !line.hasPrefix("#") && line.contains(":")
    }

    /// YAML comments start at whitespace followed by `#`; `#tag` itself must survive.
    private static func stripYAMLComment(_ value: String) -> String {
        var scalars = Array(value.unicodeScalars)
        for i in scalars.indices where scalars[i] == "#" {
            if i == scalars.startIndex { break }
            if scalars[scalars.index(before: i)].properties.isWhitespace {
                scalars.removeSubrange(i...)
                break
            }
        }
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars)
        return String(view).trimmingCharacters(in: .whitespaces)
    }

    private static func splitScalarTags(_ value: String) -> [String] {
        if value.contains(",") {
            return value.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        }
        return value.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }
}
