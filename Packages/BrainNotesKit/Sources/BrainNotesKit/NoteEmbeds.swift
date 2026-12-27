import Foundation

/// An Obsidian note transclusion target written on a standalone line: `![[Other Note]]` or `![[Other Note#Heading]]`.
public struct NoteEmbed: Sendable, Equatable {
    /// Note target as written before `#` and `|`, without a trailing `.md`.
    public var target: String
    /// Everything after the first `#` and before `|`, if present.
    public var anchor: String?
    /// Text after `|`; presentation metadata, not part of the target.
    public var alias: String?

    public init(target: String, anchor: String?, alias: String?) {
        self.target = target
        self.anchor = anchor
        self.alias = alias
    }
}

public enum NoteEmbedMarkdown {
    /// A paragraph that is exactly one note embed, allowing surrounding whitespace. Attachment embeds deliberately
    /// return nil so the existing image/PDF/SVG pipeline keeps owning them.
    public static func standaloneEmbed(_ paragraph: String) -> NoteEmbed? {
        let trimmed = paragraph.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("![["), trimmed.hasSuffix("]]") else { return nil }
        let inner = String(trimmed.dropFirst(3).dropLast(2))
        guard !inner.isEmpty, !inner.contains("["), !inner.contains("]") else { return nil }
        var targetPart = inner
        var alias: String?
        if let pipe = inner.firstIndex(of: "|") {
            targetPart = String(inner[..<pipe])
            alias = String(inner[inner.index(after: pipe)...]).trimmingCharacters(in: .whitespaces)
        }
        var note = targetPart.trimmingCharacters(in: .whitespaces)
        var anchor: String?
        if let hash = targetPart.firstIndex(of: "#") {
            note = String(targetPart[..<hash]).trimmingCharacters(in: .whitespaces)
            anchor = String(targetPart[targetPart.index(after: hash)...]).trimmingCharacters(in: .whitespaces)
        }
        if note.lowercased().hasSuffix(".md") { note.removeLast(3) }
        guard !note.isEmpty else { return nil }
        // A supported attachment extension is media, not a note transclusion. Dots in ordinary note names remain
        // legal (`![[2026.01.Plan]]`); whether the target exists is the resolver's job, not this syntax parser's.
        if AttachmentKind.kind(forPath: note) != nil { return nil }
        return NoteEmbed(target: note, anchor: anchor?.isEmpty == true ? nil : anchor, alias: alias?.isEmpty == true ? nil : alias)
    }

    /// Resolves a transclusion target with the same note-link rules as `[[wiki links]]`.
    public static func resolve<S: Sequence>(_ embed: NoteEmbed, from source: String?, paths: S) -> String? where S.Element == String {
        let resolver = LinkResolver(paths: paths)
        guard let path = resolver.resolve(embed.target, from: source), PathPolicy.isLinkable(path), !FolderPlaceholder.isPlaceholder(path) else { return nil }
        return path
    }

    /// The markdown to transclude for `embed`, with recursion replacement delegated to the caller when needed.
    /// `#Heading` selects that section; `#^block` selects the block's paragraph; no anchor selects the whole body.
    public static func content(of text: String, embed: NoteEmbed) -> String {
        let (_, body) = NoteText.split(text)
        guard let anchor = embed.anchor, !anchor.isEmpty else { return body }
        return HeadingNavigation.sectionText(for: anchor, in: body) ?? ""
    }

    /// Recursively expands standalone note embeds to plain markdown text for card display. `read` is synchronous and
    /// path-based so the native editor overlay does not need async work in its layout pass. Cycles and excessive depth
    /// are replaced by a small, explicit placeholder line.
    public static func expandedContent(
        of text: String,
        embed root: NoteEmbed,
        rootPath: String?,
        read: (String) -> String?,
        resolve: (NoteEmbed, String?) -> String?,
        depth: Int = 0,
        visited: Set<String> = []
    ) -> String {
        guard depth < 3 else { return "_Embedded note recursion limit reached._" }
        let base = content(of: text, embed: root)
        var lines: [String] = []
        for line in NoteText.lines(base) {
            guard let nested = standaloneEmbed(line) else {
                lines.append(line)
                continue
            }
            guard let nestedPath = resolve(nested, rootPath) else {
                lines.append("_Embedded note not found._")
                continue
            }
            guard !visited.contains(nestedPath.lowercased()) else {
                lines.append("_Recursive note embed skipped._")
                continue
            }
            guard let nestedText = read(nestedPath) else {
                lines.append("_Embedded note not available on this device._")
                continue
            }
            var nextVisited = visited
            nextVisited.insert(nestedPath.lowercased())
            lines.append(expandedContent(of: nestedText, embed: nested, rootPath: nestedPath, read: read, resolve: resolve, depth: depth + 1, visited: nextVisited))
        }
        return lines.joined(separator: "\n")
    }
}
