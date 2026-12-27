import Foundation

/// Obsidian heading/block-anchor navigation and section extraction over the same UTF-16 paragraph model the editor uses.
public enum HeadingNavigation {
    /// The paragraph range a `[[Note#Heading]]`, `[[#Heading]]`, or best-effort `[[Note#^block]]` target should scroll to.
    public static func targetRange(for anchor: String, in text: String) -> NSRange? {
        guard let anchor = clean(anchor) else { return nil }
        if anchor.hasPrefix("^") { return blockRange(id: String(anchor.dropFirst()), in: text) }
        let wanted = lastAnchorComponent(anchor)
        guard !wanted.isEmpty else { return nil }
        let ns = text as NSString
        let fences = FencedCode(text: ns)
        let sections = HeadingSections.scan(ns, fences: fences)
        let key = normalizedKey(wanted)
        for section in sections {
            let title = headingText(section, in: ns)
            if normalizedKey(title) == key { return clamped(section.headingRange, to: ns.length) }
        }
        return nil
    }

    /// The markdown of a heading's whole section, including nested subsections but stopping before the next heading
    /// of the same or higher level. Used by embedded notes for `![[Note#Heading]]`.
    public static func sectionText(for anchor: String, in text: String) -> String? {
        guard let anchor = clean(anchor) else { return nil }
        let ns = text as NSString
        if anchor.hasPrefix("^") {
            guard let range = blockRange(id: String(anchor.dropFirst()), in: text) else { return nil }
            return ns.substring(with: range)
        }
        let wanted = lastAnchorComponent(anchor)
        guard !wanted.isEmpty else { return nil }
        let fences = FencedCode(text: ns)
        let sections = HeadingSections.scan(ns, fences: fences)
        let key = normalizedKey(wanted)
        for section in sections {
            let title = headingText(section, in: ns)
            guard normalizedKey(title) == key else { continue }
            let end = max(NSMaxRange(section.headingRange), NSMaxRange(section.bodyRange))
            let range = NSRange(location: section.headingRange.location, length: min(ns.length, end) - section.headingRange.location)
            return ns.substring(with: clamped(range, to: ns.length))
        }
        return nil
    }

    /// Human text of an ATX heading: `# Heading ##` becomes `Heading`.
    public static func headingText(_ section: HeadingSection, in ns: NSString) -> String {
        let safe = clamped(section.headingContentsRange, to: ns.length)
        var text = ns.substring(with: safe)
        text = stripDirectionControls(text)
        while text.first == " " || text.first == "\t" { text.removeFirst() }
        while text.first == "#" { text.removeFirst() }
        while text.first == " " || text.first == "\t" { text.removeFirst() }
        while let last = text.last, last == " " || last == "\t" { text.removeLast() }
        while let last = text.last, last == "#" { text.removeLast() }
        while let last = text.last, last == " " || last == "\t" { text.removeLast() }
        return text
    }

    /// Case-insensitive, whitespace/punctuation-tolerant comparison key. Letters and numbers survive; spacing,
    /// punctuation, symbols and direction marks do not.
    public static func normalizedKey(_ heading: String) -> String {
        var view = String.UnicodeScalarView()
        for scalar in stripDirectionControls(heading).unicodeScalars {
            if scalar.properties.isAlphabetic || scalar.properties.numericType != nil {
                view.append(scalar)
            }
        }
        return String(view).lowercased()
    }


    private static func clamped(_ range: NSRange, to length: Int) -> NSRange {
        let location = min(max(0, range.location), length)
        let end = min(max(location, NSMaxRange(range)), length)
        return NSRange(location: location, length: end - location)
    }

    private static func clean(_ anchor: String) -> String? {
        var value = AttachmentMarkdown.percentDecodeUTF8(anchor)
        value = stripDirectionControls(value).trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    private static func lastAnchorComponent(_ anchor: String) -> String {
        // Obsidian allows nested paths like `H1#H2`; for a jump the deepest heading is the concrete target.
        anchor.split(separator: "#", omittingEmptySubsequences: false).last.map(String.init)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? anchor
    }

    private static func blockRange(id rawID: String, in text: String) -> NSRange? {
        let id = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else { return nil }
        let ns = text as NSString
        let fences = FencedCode(text: ns)
        var found: NSRange?
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: [.byParagraphs, .substringNotRequired]) { _, contents, enclosing, stop in
            guard contents.length > 0, fences.role(ofParagraphAt: contents.location) == .none else { return }
            var line = ns.substring(with: contents)
            while let last = line.last, last == " " || last == "\t" { line.removeLast() }
            let suffix = "^" + id
            if line == suffix || line.hasSuffix(" " + suffix) || line.hasSuffix("\t" + suffix) {
                found = enclosing
                stop.pointee = true
            }
        }
        return found.map { clamped($0, to: ns.length) }
    }

    private static func stripDirectionControls(_ text: String) -> String {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: text.unicodeScalars.filter { !WikiLinks.isDirectionControl($0) })
        return String(view)
    }
}
