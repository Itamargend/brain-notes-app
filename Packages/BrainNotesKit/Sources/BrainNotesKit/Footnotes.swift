import Foundation

/// Document-level footnote lookup. Inline recognition itself lives in `MarkdownInline`.
public enum Footnotes {
    /// Starting paragraph ranges of `[^id]:` definitions, keyed by exact case-insensitive ID. Fenced code is ignored.
    public static func definitions(in text: String) -> [String: NSRange] {
        let ns = text as NSString
        let fences = FencedCode(text: ns)
        var out: [String: NSRange] = [:]
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: [.byParagraphs, .substringNotRequired]) { _, contents, enclosing, _ in
            guard contents.length > 0, fences.role(ofParagraphAt: contents.location) == .none else { return }
            guard let id = definitionID(ns.substring(with: contents)) else { return }
            let key = id.lowercased()
            if out[key] == nil { out[key] = enclosing }
        }
        return out
    }

    public static func definitionRange(for id: String, in text: String) -> NSRange? {
        definitions(in: text)[id.lowercased()]
    }

    /// `[^id]:` at the start of a paragraph, after at most three spaces of indentation.
    public static func definitionID(_ line: String) -> String? {
        let u = Array(line.utf16)
        var i = 0
        var spaces = 0
        while i < u.count, u[i] == 0x20, spaces < 4 {
            i += 1
            spaces += 1
        }
        guard spaces <= 3, i + 3 < u.count, u[i] == 0x5B, u[i + 1] == 0x5E else { return nil } // [^
        var j = i + 2
        while j < u.count {
            let c = u[j]
            let scalar = Unicode.Scalar(c)
            guard scalar?.properties.isAlphabetic == true || (0x30...0x39).contains(c) || c == 0x5F || c == 0x2D || c == 0x2E || c >= 0xD800 else { break }
            j += 1
        }
        guard j > i + 2, j + 1 < u.count, u[j] == 0x5D, u[j + 1] == 0x3A else { return nil } // ]:
        return String(decoding: u[(i + 2)..<j], as: UTF16.self)
    }
}
