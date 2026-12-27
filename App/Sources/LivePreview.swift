import BrainNotesKit
import CoreText
import Foundation
import os
import QuartzCore

#if os(iOS)
import UIKit
#else
import AppKit
#endif

// Live Preview, as in Obsidian: the file stays plain Markdown, byte for byte, and only its look changes. Syntax marks
// are hidden everywhere except in the paragraphs holding the caret or the selection, where they show, dimmed, for
// editing. Nothing here edits the text: marks are attributes on characters that stay in the storage, so caret offsets,
// selection, copy (the source), undo, saving and the sync are the same as if every mark were on screen.

extension NSAttributedString.Key {
    /// On a syntax mark while it is hidden.
    static let bnHiddenMark = NSAttributedString.Key("bnHiddenMark")
    /// A wiki link's target, for links and backlinks later.
    static let bnWikiTarget = NSAttributedString.Key("bnWikiTarget")
    /// An external or relative Markdown link's destination URL/path.
    static let bnExternalLink = NSAttributedString.Key("bnExternalLink")
    /// A normalized inline tag name, without its leading `#`.
    static let bnTag = NSAttributedString.Key("bnTag")
    /// A footnote ID, on both references and definition labels.
    static let bnFootnoteID = NSAttributedString.Key("bnFootnoteID")
    /// `true` on a footnote definition's visible ID, `false` or absent on a reference.
    static let bnFootnoteDefinition = NSAttributedString.Key("bnFootnoteDefinition")
    /// What `MarkdownLayoutFragment` draws for this paragraph, instead of the marks it stands for.
    static let bnLineDecoration = NSAttributedString.Key("bnLineDecoration")
}

/// One paragraph's drawn part. An attribute, so the storage's text stays the file's.
final class LineDecoration: NSObject {
    enum Kind: Equatable {
        case checkbox(done: Bool)
        case bullet
        case dashed
        /// A numbered list marker (`1.`, `12.`, `4)`) drawn directly in its marker slot so line 1 and wrapped lines share exact alignment.
        case numbered(label: String, slotWidth: CGFloat, headingLevel: Int)
        case quote
        case rule
        /// The band behind fenced code, with its round corners at the two ends.
        case codeFirst, codeMiddle, codeLast
        /// First line of a GFM table: its line is as tall as the grid (`TableOverlay`) that sits over it. Bytes stay pipe Markdown.
        case tableAnchor
        /// Later table lines: collapsed, since the grid above already shows them.
        case tableHidden
        /// Disclosure chevron in front of a foldable ATX heading (`▸` collapsed / `▾` expanded).
        case headingDisclosure(collapsed: Bool)
        /// A paragraph inside a collapsed heading section: zero height, skipped in drawing (bytes stay untouched).
        case foldedLine
        /// A standalone image/PDF/SVG embed whose source stays in the note while a native attachment block draws over it.
        case attachmentAnchor
        /// Callout block parts. `collapsed` is non-nil on a foldable callout's first line.
        case calloutFirst(kind: CalloutKind, title: String, collapsed: Bool?, isLast: Bool)
        case calloutMiddle(kind: CalloutKind)
        case calloutLast(kind: CalloutKind)
        /// A standalone note transclusion whose source stays in the note while a native bordered card draws over it.
        case noteEmbedAnchor
    }

    let kind: Kind
    let rightToLeft: Bool
    /// From the paragraph's leading edge to the glyph.
    let lead: CGFloat
    /// Editor zoom multiplier (`1.0` = default).
    let scale: CGFloat

    init(kind: Kind, rightToLeft: Bool, lead: CGFloat, scale: CGFloat = 1.0) {
        self.kind = kind
        self.rightToLeft = rightToLeft
        self.lead = lead
        self.scale = scale
    }

    override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? LineDecoration else { return false }
        return kind == other.kind && rightToLeft == other.rightToLeft && lead == other.lead && abs(scale - other.scale) < 0.001
    }

    override var hash: Int {
        var h = Int(lead) &* 31 &+ (rightToLeft ? 1 : 0)
        h = h &* 31 &+ Int((scale * 100).rounded())
        return h
    }

    /// A table's source, hidden behind its grid.
    var isTable: Bool { kind == .tableAnchor || kind == .tableHidden }

    /// Any paragraph whose text is hidden from TextKit drawing (tables and folded heading bodies).
    var isHiddenLine: Bool { isTable || kind == .foldedLine || kind == .attachmentAnchor || kind == .noteEmbedAnchor }
}

enum LivePreviewMetrics {
    /// One level of a nested list.
    static let levelIndent: CGFloat = 20
    /// The room a checkbox or a bullet takes in front of its text.
    static let markerSlot: CGFloat = 26
    /// Leading slot for a foldable heading's disclosure chevron (`▸` / `▾`).
    static let headingDisclosureSlot: CGFloat = 20
    static let quoteIndent: CGFloat = 14

    static func levelIndent(scale: CGFloat) -> CGFloat { abs(scale - 1.0) < 0.001 ? levelIndent : round(levelIndent * scale) }
    static func markerSlot(scale: CGFloat) -> CGFloat { abs(scale - 1.0) < 0.001 ? markerSlot : round(markerSlot * scale) }
    static func headingDisclosureSlot(scale: CGFloat) -> CGFloat { abs(scale - 1.0) < 0.001 ? headingDisclosureSlot : round(headingDisclosureSlot * scale) }
    static func quoteIndent(scale: CGFloat) -> CGFloat { abs(scale - 1.0) < 0.001 ? quoteIndent : round(quoteIndent * scale) }
}

extension PlatformColor {
    static var bnText: PlatformColor {
        #if os(iOS)
        .label
        #else
        .labelColor
        #endif
    }

    static var bnSecondary: PlatformColor {
        #if os(iOS)
        .secondaryLabel
        #else
        .secondaryLabelColor
        #endif
    }

    static var bnMark: PlatformColor {
        #if os(iOS)
        .tertiaryLabel
        #else
        .tertiaryLabelColor
        #endif
    }

    static var bnAccent: PlatformColor {
        #if os(iOS)
        UIColor(named: "AccentColor") ?? .tintColor
        #else
        NSColor(named: "AccentColor") ?? .controlAccentColor
        #endif
    }

    static var bnCodeFill: PlatformColor {
        #if os(iOS)
        .tertiarySystemFill
        #else
        .quaternaryLabelColor
        #endif
    }

    static var bnSeparator: PlatformColor {
        #if os(iOS)
        .separator
        #else
        .separatorColor
        #endif
    }

    static func bnHighlightFill(_ color: HighlightColor) -> PlatformColor {
        switch color {
        case .mint: PlatformColor(red: 0.16, green: 0.82, blue: 0.72, alpha: 0.28)
        case .purple: PlatformColor(red: 0.68, green: 0.34, blue: 0.92, alpha: 0.28)
        case .pink: PlatformColor(red: 0.98, green: 0.25, blue: 0.58, alpha: 0.28)
        case .orange: PlatformColor(red: 1.00, green: 0.56, blue: 0.12, alpha: 0.28)
        case .amber: PlatformColor(red: 0.96, green: 0.76, blue: 0.16, alpha: 0.28)
        }
    }

    /// Obsidian's callout colors, adapted only slightly for legibility in both appearances.
    static func bnCallout(_ kind: CalloutKind) -> PlatformColor {
        switch kind {
        case .note, .info, .todo: PlatformColor(red: 0.10, green: 0.48, blue: 0.92, alpha: 1)
        case .abstract: PlatformColor(red: 0.00, green: 0.62, blue: 0.70, alpha: 1)
        case .tip, .success: PlatformColor(red: 0.10, green: 0.62, blue: 0.32, alpha: 1)
        case .question: PlatformColor(red: 0.76, green: 0.55, blue: 0.05, alpha: 1)
        case .warning: PlatformColor(red: 0.90, green: 0.43, blue: 0.03, alpha: 1)
        case .failure, .danger, .bug: PlatformColor(red: 0.86, green: 0.18, blue: 0.20, alpha: 1)
        case .example: PlatformColor(red: 0.55, green: 0.34, blue: 0.90, alpha: 1)
        case .quote: PlatformColor.bnSecondary
        }
    }
}

// MARK: - the attributes

/// Markdown attributes for the editor, one paragraph at a time. Only the look changes; the text is the file's text,
/// byte for byte, because the storage's characters are never touched here.
enum MarkdownStyler {
    /// A table of the note, as the styling and the grid over it see it.
    struct TableSpan: Equatable {
        var range: NSRange
        var table: MarkdownTable
        /// Its text's direction, or the one of the line above it if it has no text yet.
        var rightToLeft: Bool
        /// What its first line reserves for the grid.
        var height: CGFloat
    }

    /// A standalone image/PDF embed of the note, as the styling and the native block over it see it.
    struct AttachmentSpan: Equatable {
        var range: NSRange
        var embed: AttachmentEmbed
        /// What its paragraph reserves for the native block.
        var height: CGFloat
    }

    /// A standalone note transclusion, as styling and the native card over it see it.
    struct NoteEmbedSpan: Equatable {
        var range: NSRange
        var embed: NoteEmbed
        var height: CGFloat
    }

    /// What styling needs from outside the paragraph.
    struct Context {
        var fences = FencedCode()
        /// Always hidden, focus or not, VoiceOver or not: a table is only ever its grid.
        var tables: [TableSpan] = []
        /// Standalone attachment embeds, hidden the same way: the visual block is native and the bytes stay Markdown.
        var attachments: [AttachmentSpan] = []
        /// Standalone note transclusions, also hidden behind native cards.
        var noteEmbeds: [NoteEmbedSpan] = []
        /// Obsidian callout blocks in document order.
        var calloutSections: [CalloutSpan] = []
        /// UTF-16 starts of callouts whose body is visually collapsed in this editing session.
        var collapsedCallouts: Set<Int> = []
        /// Display-math blocks delimited by standalone `$$` lines.
        var mathBlocks: [DisplayMathBlock] = []
        /// Tracked for caret changes; syntax marks stay hidden whenever `hidesMarks` is on (Apple Notes WYSIWYG).
        var revealed: NSRange?
        /// Off while VoiceOver runs: what it reads and where the caret stops are then what is on screen.
        var hidesMarks = true
        /// Device-local editor zoom multiplier (`0.75...2.50`, `1.0` default).
        var zoomScale: CGFloat = 1.0
        /// Scanned ATX heading sections in document order (device-local visual folding only).
        var headingSections: [HeadingSection] = []
        /// UTF-16 start offsets of currently collapsed headings (never written to the `.md` file).
        var collapsedHeadings: Set<Int> = []
        /// Merged, sorted, disjoint UTF-16 ranges hidden by `collapsedHeadings` (empty when VoiceOver disables `hidesMarks`).
        var foldedRanges: [NSRange] = []

        func shows(_ paragraph: NSRange) -> Bool {
            !hidesMarks
        }

        func isFolded(_ location: Int) -> Bool {
            guard hidesMarks, !foldedRanges.isEmpty else { return false }
            return HeadingSections.isFolded(location: location, in: foldedRanges)
        }

        enum CalloutPart: Equatable {
            case first
            case middle
            case last
        }

        /// The callout containing a paragraph that starts exactly at `paragraphStart`, and which visual part it is.
        func callout(at paragraphStart: Int, paragraphEnd: Int) -> (span: CalloutSpan, part: CalloutPart, collapsed: Bool)? {
            for span in calloutSections {
                guard paragraphStart >= span.range.location, paragraphStart < NSMaxRange(span.range) else { continue }
                if paragraphStart == span.firstLineRange.location {
                    return (span, .first, collapsedCallouts.contains(span.range.location))
                }
                let part: CalloutPart = paragraphEnd >= NSMaxRange(span.range) ? .last : .middle
                return (span, part, collapsedCallouts.contains(span.range.location))
            }
            return nil
        }

        /// Returns `true` if the paragraph at `paragraphStart` is a collapsed foldable heading, `false` if expanded, or `nil` if not foldable.
        func foldableHeadingState(at paragraphStart: Int) -> Bool? {
            guard hidesMarks, !headingSections.isEmpty else { return nil }
            guard let section = HeadingSections.section(startingAt: paragraphStart, in: headingSections),
                  section.isFoldable else { return nil }
            return collapsedHeadings.contains(paragraphStart)
        }
    }

    /// Scales a system font by `scale`, returning the original font directly at `1.0`.
    fileprivate static func scaledFont(_ font: PlatformFont, by scale: CGFloat) -> PlatformFont {
        guard abs(scale - 1.0) >= 0.001 else { return font }
        let targetSize = max(8, (font.pointSize * scale * 2).rounded() / 2)
        #if os(iOS)
        return UIFont(descriptor: font.fontDescriptor, size: targetSize)
        #else
        return NSFont(descriptor: font.fontDescriptor, size: targetSize) ?? font
        #endif
    }

    private struct FontBox: @unchecked Sendable {
        let font: PlatformFont
    }

    /// Thread-safe cache of monospaced-digit fonts for drawn numbered-list slot labels (`1.`, `4.`, `10.`).
    private static let numberFontCache = OSAllocatedUnfairLock(initialState: [Int: FontBox]())

    fileprivate static func numberFont(level: Int, scale: CGFloat) -> PlatformFont {
        let style: PlatformFont.TextStyle = level == 0 ? .body : level == 1 ? .title1 : level == 2 ? .title2 : level == 3 ? .title3 : .headline
        let basePointSize = PlatformFont.preferredFont(forTextStyle: style).pointSize
        let size = abs(scale - 1.0) < 0.001 ? basePointSize : max(8, (basePointSize * scale * 2).rounded() / 2)
        let key = Int((size * 2).rounded()) &* 2 &+ (level > 0 ? 1 : 0)
        return numberFontCache.withLock { cache -> FontBox in
            if let cached = cache[key] { return cached }
            let box = FontBox(font: PlatformFont.monospacedDigitSystemFont(ofSize: size, weight: level > 0 ? .bold : .regular))
            cache[key] = box
            return box
        }.font
    }

    /// Fonts and colours for one pass.
    fileprivate final class Palette {
        let scale: CGFloat
        let body: PlatformFont
        lazy var hidden = PlatformFont.systemFont(ofSize: 0.01)
        lazy var code = PlatformFont.monospacedSystemFont(ofSize: body.pointSize * 0.94, weight: .regular)
        /// Serif math keeps TeX source readable without pretending to be a full LaTeX renderer.
        lazy var math: PlatformFont = {
            #if os(iOS)
            return UIFont(name: "Georgia", size: body.pointSize * 0.98) ?? code
            #else
            return NSFont(name: "Georgia", size: body.pointSize * 0.98) ?? code
            #endif
        }()
        lazy var footnote: PlatformFont = PlatformFont.systemFont(ofSize: max(9, body.pointSize * 0.78))
        lazy var hiddenMarkAttributes: [NSAttributedString.Key: Any] = [.font: hidden, .foregroundColor: PlatformColor.clear, .bnHiddenMark: true]
        lazy var shownMarkAttributes: [NSAttributedString.Key: Any] = [.foregroundColor: PlatformColor.bnMark]
        lazy var codeSpanAttributes: [NSAttributedString.Key: Any] = [.font: code, .backgroundColor: PlatformColor.bnCodeFill]
        lazy var foldedParagraphAttributes: [NSAttributedString.Key: Any] = {
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byClipping
            style.minimumLineHeight = 0.01
            style.maximumLineHeight = 0.01
            style.paragraphSpacing = 0
            style.paragraphSpacingBefore = 0
            return [
                .font: hidden,
                .foregroundColor: PlatformColor.clear,
                .bnHiddenMark: true,
                .paragraphStyle: style,
                .bnLineDecoration: LineDecoration(kind: .foldedLine, rightToLeft: false, lead: 0),
            ]
        }()
        private var fonts: [Int: PlatformFont] = [:]
        private var numFonts: [Int: PlatformFont] = [:]
        private var markerWidths: [String: CGFloat] = [:]
        private var baseNumberSlots: [Int: CGFloat] = [:]
        var lookCache: [LookKey: [NSAttributedString.Key: Any]] = [:]

        init(scale: CGFloat = 1.0) {
            self.scale = scale
            self.body = MarkdownStyler.scaledFont(PlatformFont.preferredFont(forTextStyle: .body), by: scale)
        }

        func numberFont(level: Int) -> PlatformFont {
            if let known = numFonts[level] { return known }
            let base = font(level: level)
            let nf = PlatformFont.monospacedDigitSystemFont(ofSize: base.pointSize, weight: level > 0 ? .bold : .regular)
            numFonts[level] = nf
            return nf
        }

        func baseNumberSlot(level: Int, minSlot: CGFloat) -> CGFloat {
            if let known = baseNumberSlots[level] { return known }
            let slot = max(minSlot, width(ofMarker: "00. ", in: numberFont(level: level)))
            baseNumberSlots[level] = slot
            return slot
        }

        /// How wide a number's marker is, `12. ` with its space, in a font.
        func width(ofMarker marker: String, in font: PlatformFont) -> CGFloat {
            let key = "\(font.pointSize) \(marker)"
            if let known = markerWidths[key] { return known }
            let width = ceil((marker as NSString).size(withAttributes: [.font: font]).width)
            markerWidths[key] = width
            return width
        }

        /// Level 0 is body text.
        func font(level: Int, bold: Bool = false, italic: Bool = false) -> PlatformFont {
            let key = level * 4 + (bold ? 1 : 0) + (italic ? 2 : 0)
            if let known = fonts[key] { return known }
            let base: PlatformFont
            if level == 0 {
                base = body
            } else {
                let style: PlatformFont.TextStyle = level == 1 ? .title1 : level == 2 ? .title2 : level == 3 ? .title3 : .headline
                base = Self.with(MarkdownStyler.scaledFont(PlatformFont.preferredFont(forTextStyle: style), by: scale), bold: true, italic: false)
            }
            let font = Self.with(base, bold: bold, italic: italic)
            fonts[key] = font
            return font
        }

        /// Hebrew has no italic in the system font, so an italic font alone would change nothing: a run with Hebrew in
        /// it gets the upright font, skewed.
        func slanted(level: Int, bold: Bool) -> PlatformFont {
            let key = -(level * 4 + (bold ? 1 : 0)) - 1
            if let known = fonts[key] { return known }
            let upright = font(level: level, bold: bold)
            #if os(iOS)
            let skew = CGAffineTransform(a: 1, b: 0, c: 0.2, d: 1, tx: 0, ty: 0)
            let slanted = UIFont(descriptor: upright.fontDescriptor.addingAttributes([.matrix: skew]), size: 0)
            #else
            let skew = AffineTransform(m11: 1, m12: 0, m21: 0.2, m22: 1, tX: 0, tY: 0)
            let slanted = NSFont(descriptor: upright.fontDescriptor.addingAttributes([.matrix: skew]), size: 0) ?? upright
            #endif
            fonts[key] = slanted
            return slanted
        }

        private static func with(_ font: PlatformFont, bold: Bool, italic: Bool) -> PlatformFont {
            guard bold || italic else { return font }
            #if os(iOS)
            var traits = font.fontDescriptor.symbolicTraits
            if bold { traits.insert(.traitBold) }
            if italic { traits.insert(.traitItalic) }
            guard let descriptor = font.fontDescriptor.withSymbolicTraits(traits) else { return font }
            return UIFont(descriptor: descriptor, size: 0)
            #else
            var out = font
            if bold { out = NSFontManager.shared.convert(out, toHaveTrait: .boldFontMask) }
            if italic { out = NSFontManager.shared.convert(out, toHaveTrait: .italicFontMask) }
            return out
            #endif
        }

        func codeFont(bold: Bool, italic: Bool, hebrew: Bool) -> PlatformFont {
            let base = PlatformFont.monospacedSystemFont(ofSize: body.pointSize * 0.94, weight: bold ? .bold : .regular)
            guard italic else { return base }
            if hebrew {
                #if os(iOS)
                let skew = CGAffineTransform(a: 1, b: 0, c: 0.2, d: 1, tx: 0, ty: 0)
                return UIFont(descriptor: base.fontDescriptor.addingAttributes([.matrix: skew]), size: 0)
                #else
                let skew = AffineTransform(m11: 1, m12: 0, m21: 0.2, m22: 1, tX: 0, tY: 0)
                return NSFont(descriptor: base.fontDescriptor.addingAttributes([.matrix: skew]), size: 0) ?? base
                #endif
            }
            return Self.with(base, bold: false, italic: true)
        }
    }

    fileprivate struct LookKey: Hashable {
        enum Kind: Hashable {
            case plain(Int)
            case heading(Int, disclosure: Int)
            case bullet(level: Int, dashed: Bool, heading: Int)
            case task(done: Bool, level: Int, heading: Int)
            case quote(heading: Int)
            case rule
            case fence(FencedCode.Role)
            case code
        }
        let kind: Kind
        let rtl: Bool
        let shown: Bool
    }

    private static func lookAttributes(of line: MarkdownInline.Line, units: [UInt16], role: FencedCode.Role, rightToLeft rtl: Bool, shown: Bool, headingCollapsed: Bool? = nil, palette: Palette) -> [NSAttributedString.Key: Any] {
        let key: LookKey?
        switch line.block {
        case .plain: key = LookKey(kind: .plain(line.plainIndentLevel), rtl: rtl, shown: shown)
        case let .heading(n):
            let disclosure = headingCollapsed.map { $0 ? 2 : 1 } ?? 0
            key = LookKey(kind: .heading(n, disclosure: disclosure), rtl: rtl, shown: shown)
        case let .bullet(level): key = LookKey(kind: .bullet(level: level, dashed: line.isDashedBullet, heading: line.headingLevel), rtl: rtl, shown: shown)
        case let .task(done, level, _): key = LookKey(kind: .task(done: done, level: level, heading: line.headingLevel), rtl: rtl, shown: shown)
        case .quote: key = LookKey(kind: .quote(heading: line.headingLevel), rtl: rtl, shown: shown)
        case .rule: key = LookKey(kind: .rule, rtl: rtl, shown: shown)
        case .fence: key = LookKey(kind: .fence(role), rtl: rtl, shown: shown)
        case .code: key = LookKey(kind: .code, rtl: rtl, shown: shown)
        case .numbered: key = nil
        }
        if let key, let cached = palette.lookCache[key] { return cached }
        let attrs = look(of: line, units: units, role: role, rightToLeft: rtl, shown: shown, headingCollapsed: headingCollapsed, palette: palette).attributes
        if let key { palette.lookCache[key] = attrs }
        return attrs
    }

    /// The look a paragraph's text has, before its spans.
    private struct Look {
        var font: PlatformFont
        var color: PlatformColor
        var style: NSParagraphStyle
        var decoration: LineDecoration?

        var attributes: [NSAttributedString.Key: Any] {
            var out: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: style.copy()]
            if let decoration { out[.bnLineDecoration] = decoration }
            return out
        }
    }

    private static func look(of line: MarkdownInline.Line, units: [UInt16], role: FencedCode.Role, rightToLeft rtl: Bool, shown: Bool, headingCollapsed: Bool? = nil, palette: Palette) -> Look {
        let style = NSMutableParagraphStyle()
        style.baseWritingDirection = rtl ? .rightToLeft : .leftToRight
        style.alignment = rtl ? .right : .left
        style.paragraphSpacing = 4
        var font = line.headingLevel > 0 ? palette.font(level: line.headingLevel) : palette.body
        var color = PlatformColor.bnText
        var decoration: LineDecoration?
        // A line whose text is all hidden marks would otherwise have no height at all.
        var hasHiddenMarker = false
        let levelIndent = LivePreviewMetrics.levelIndent(scale: palette.scale)
        let baseSlot = LivePreviewMetrics.markerSlot(scale: palette.scale)
        let quoteIndent = LivePreviewMetrics.quoteIndent(scale: palette.scale)

        switch line.block {
        case .plain:
            if line.plainIndentLevel > 0 {
                let lead = CGFloat(line.plainIndentLevel) * levelIndent
                style.headIndent = lead
                if !shown {
                    style.firstLineHeadIndent = lead
                    hasHiddenMarker = true
                }
            }
        case let .numbered(marker, level):
            // Draw the number in its own slot (matching bullets & tasks) so line 1 and wrapped lines share exact
            // `firstLineHeadIndent == headIndent` alignment without TextKit 2 kerning or proportional-digit drift.
            let markerEnd = NSMaxRange(marker)
            let labelEnd = (markerEnd > marker.location && units[markerEnd - 1] == 0x20) ? (markerEnd - 1) : markerEnd
            let label = String(decoding: units[marker.location..<labelEnd], as: UTF16.self)
            let baseNumberSlot = palette.baseNumberSlot(level: line.headingLevel, minSlot: baseSlot)
            let slot: CGFloat
            if labelEnd - marker.location <= 3 {
                // 1- and 2-digit markers (`1.`..`99.`) use monospaced digits and always fit in `"00. "`.
                slot = baseNumberSlot
            } else {
                let rawMarker = String(decoding: units[marker.location..<markerEnd], as: UTF16.self)
                slot = max(baseNumberSlot, palette.width(ofMarker: rawMarker, in: palette.numberFont(level: line.headingLevel)))
            }
            let lead = CGFloat(level) * levelIndent
            style.headIndent = lead + slot
            if !shown {
                style.firstLineHeadIndent = style.headIndent
                decoration = LineDecoration(
                    kind: .numbered(label: label, slotWidth: slot, headingLevel: line.headingLevel),
                    rightToLeft: rtl,
                    lead: lead,
                    scale: palette.scale
                )
                hasHiddenMarker = true
            } else {
                style.firstLineHeadIndent = lead
            }
        case .heading:
            hasHiddenMarker = !shown
            if !shown, let collapsed = headingCollapsed {
                let slot = LivePreviewMetrics.headingDisclosureSlot(scale: palette.scale)
                style.firstLineHeadIndent = slot
                style.headIndent = slot
                decoration = LineDecoration(kind: .headingDisclosure(collapsed: collapsed), rightToLeft: rtl, lead: 0, scale: palette.scale)
            }
        case let .bullet(level):
            let lead = CGFloat(level) * levelIndent
            style.headIndent = lead + baseSlot
            if !shown {
                style.firstLineHeadIndent = style.headIndent
                decoration = LineDecoration(kind: line.isDashedBullet ? .dashed : .bullet, rightToLeft: rtl, lead: lead, scale: palette.scale)
                hasHiddenMarker = true
            }
        case let .task(done, level, _):
            let lead = CGFloat(level) * levelIndent
            style.headIndent = lead + baseSlot
            if !shown {
                style.firstLineHeadIndent = style.headIndent
                decoration = LineDecoration(kind: .checkbox(done: done), rightToLeft: rtl, lead: lead, scale: palette.scale)
                hasHiddenMarker = true
            }
        case .quote:
            color = .bnSecondary
            if !shown {
                style.firstLineHeadIndent = quoteIndent
                style.headIndent = quoteIndent
                decoration = LineDecoration(kind: .quote, rightToLeft: rtl, lead: 0, scale: palette.scale)
                hasHiddenMarker = true
            }
        case .rule:
            if !shown {
                decoration = LineDecoration(kind: .rule, rightToLeft: rtl, lead: 0, scale: palette.scale)
                hasHiddenMarker = true
            }
        case .fence:
            font = palette.code
            style.paragraphSpacing = 0
            let kind: LineDecoration.Kind = role == .opening ? .codeFirst : role == .closing ? .codeLast : .codeMiddle
            decoration = LineDecoration(kind: kind, rightToLeft: false, lead: 0, scale: palette.scale)
            if !shown {
                style.minimumLineHeight = 8
                style.maximumLineHeight = 8
            }
        case .code:
            font = palette.code
            style.paragraphSpacing = 0
            decoration = LineDecoration(kind: .codeMiddle, rightToLeft: rtl, lead: 0, scale: palette.scale)
        }
        // Footnote definition paragraphs read as quiet reference material, with only their raw label hidden.
        if line.spans.contains(where: { span in
            if case .footnoteDefinition = span.kind { return span.whole.location <= 3 }
            return false
        }) {
            font = palette.footnote
            color = .bnSecondary
            style.paragraphSpacing = 2
            style.headIndent = 10 * palette.scale
            if decoration == nil {
                style.firstLineHeadIndent = 0
            }
        }
        if hasHiddenMarker {
            style.minimumLineHeight = ceil(lineHeight(of: font))
        }
        return Look(font: font, color: color, style: style, decoration: decoration)
    }

    fileprivate static func lineHeight(of font: PlatformFont) -> CGFloat {
        #if os(iOS)
        font.lineHeight
        #else
        font.ascender - font.descender + font.leading
        #endif
    }

    /// Styles every paragraph touching `range`.
    static func style(_ storage: NSTextStorage, in range: NSRange, context: Context = Context()) {
        let ns = storage.string as NSString
        guard ns.length > 0 else { return }
        let clamped = NSRange(location: min(range.location, ns.length), length: min(range.length, ns.length - min(range.location, ns.length)))
        let whole = ns.paragraphRange(for: clamped)
        let palette = Palette(scale: context.zoomScale)
        storage.beginEditing()
        ns.enumerateSubstrings(in: whole, options: [.byParagraphs, .substringNotRequired]) { _, paragraph, enclosing, _ in
            if context.isFolded(paragraph.location) {
                storage.setAttributes(palette.foldedParagraphAttributes, range: enclosing)
                return
            }
            let mathRole = DisplayMathBlocks.role(at: paragraph.location, in: context.mathBlocks)
            if mathRole == .opening || mathRole == .closing {
                storage.setAttributes(palette.foldedParagraphAttributes, range: enclosing)
                return
            }
            var units = [UInt16](repeating: 0, count: paragraph.length)
            ns.getCharacters(&units, range: paragraph)
            let role = context.fences.role(ofParagraphAt: paragraph.location)
            let mono = context.fences.isMonostyled(at: paragraph.location)
            let line = MarkdownInline.line(units: units, fence: role, monostyled: mono)
            var marks = line.marks
            let shown = context.shows(enclosing)
            let callout = shown ? nil : context.callout(at: paragraph.location, paragraphEnd: NSMaxRange(enclosing))
            if let callout, callout.part == .first {
                let relative = NSRange(location: callout.span.titleSourceRange.location - paragraph.location, length: callout.span.titleSourceRange.length)
                if relative.location >= 0, NSMaxRange(relative) <= units.count {
                    marks.append(relative)
                }
            }
            if callout != nil, let quoteMark = rawQuoteMarker(in: units), !marks.contains(where: { NSIntersectionRange($0, quoteMark).length == quoteMark.length }) {
                marks.append(quoteMark)
            }
            marks.sort { $0.location == $1.location ? $0.length < $1.length : $0.location < $1.location }
            let rtl = isRightToLeft(units, line: line, marks: marks, role: role, monostyled: mono, at: paragraph.location, in: ns)
            let headingCollapsed: Bool?
            if case .heading = line.block {
                headingCollapsed = context.foldableHeadingState(at: paragraph.location)
            } else {
                headingCollapsed = nil
            }
            var attrs = lookAttributes(of: line, units: units, role: role, rightToLeft: rtl, shown: shown, headingCollapsed: headingCollapsed, palette: palette)
            if mathRole == .content {
                attrs[.font] = palette.math
                if let paragraphStyle = (attrs[.paragraphStyle] as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle {
                    paragraphStyle.alignment = .center
                    attrs[.paragraphStyle] = paragraphStyle
                }
            }
            if let callout {
                let kind: LineDecoration.Kind
                switch callout.part {
                case .first:
                    kind = .calloutFirst(kind: callout.span.kind, title: callout.span.displayTitle, collapsed: callout.span.isFoldable ? callout.collapsed : nil, isLast: NSMaxRange(enclosing) >= NSMaxRange(callout.span.range))
                case .middle:
                    kind = .calloutMiddle(kind: callout.span.kind)
                case .last:
                    kind = .calloutLast(kind: callout.span.kind)
                }
                attrs[.bnLineDecoration] = LineDecoration(kind: kind, rightToLeft: rtl, lead: 0, scale: context.zoomScale)
                attrs[.foregroundColor] = PlatformColor.bnText
                if callout.part == .first {
                    attrs[.font] = palette.font(level: line.headingLevel, bold: true)
                }
                if let paragraphStyle = (attrs[.paragraphStyle] as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle {
                    let indent = 28 * palette.scale
                    paragraphStyle.firstLineHeadIndent = indent
                    paragraphStyle.headIndent = indent
                    paragraphStyle.paragraphSpacing = 0
                    paragraphStyle.paragraphSpacingBefore = callout.part == .first ? 5 * palette.scale : 0
                    attrs[.paragraphStyle] = paragraphStyle
                }
            }
            storage.setAttributes(attrs, range: enclosing)
            applySpans(of: line, units: units, marks: marks, level: line.headingLevel, to: storage, at: paragraph.location, shown: shown, palette: palette)
        }
        hideTables(storage, in: whole, context: context, palette: palette)
        hideAttachments(storage, in: whole, context: context, palette: palette)
        hideNoteEmbeds(storage, in: whole, context: context, palette: palette)
        storage.endEditing()
    }

    /// The literal quote marker at a line's start, including lines like bare `>` that `MarkdownLine` does not classify
    /// as a normal quote because they have no following space.
    private static func rawQuoteMarker(in units: [UInt16]) -> NSRange? {
        var i = 0
        var spaces = 0
        while i < units.count, units[i] == 0x20, spaces < 4 {
            i += 1
            spaces += 1
        }
        guard spaces <= 3, i < units.count, units[i] == 0x3E else { return nil }
        var end = i + 1
        if end < units.count, (units[end] == 0x20 || units[end] == 0x09) { end += 1 }
        return NSRange(location: 0, length: end)
    }

    /// A paragraph's direction. Tagged code reads left to right, even inside a Hebrew note; bare Monostyled blocks follow
    /// natural direction like Apple Notes. A list item with no text yet takes the direction of the item above it.
    static func isRightToLeft(_ units: [UInt16], line: MarkdownInline.Line, marks: [NSRange]? = nil, role: FencedCode.Role, monostyled: Bool = false, at start: Int, in ns: NSString) -> Bool {
        guard role == .none || (role == .inside && monostyled) else { return false }
        guard isEmptyItem(line, units: units) else {
            return MarkdownEdits.isRightToLeft(units: units, line: line, marks: marks ?? line.marks)
        }
        var at = start
        // No further than anyone is writing a list of empty items.
        for _ in 0..<32 where at > 0 {
            var previous = 0, contentsEnd = 0
            ns.getParagraphStart(&previous, end: nil, contentsEnd: &contentsEnd, for: NSRange(location: at - 1, length: 0))
            var above = [UInt16](repeating: 0, count: contentsEnd - previous)
            ns.getCharacters(&above, range: NSRange(location: previous, length: contentsEnd - previous))
            let aboveLine = MarkdownInline.line(units: above)
            guard isEmptyItem(aboveLine, units: above) else {
                return MarkdownEdits.isRightToLeft(units: above, line: aboveLine, marks: aboveLine.marks)
            }
            at = previous
        }
        return false
    }

    private static func isEmptyItem(_ line: MarkdownInline.Line, units: [UInt16]) -> Bool {
        guard line.directionMark == nil, line.textStart == units.count else { return false }
        switch line.block {
        case .bullet, .task, .numbered: return true
        default: return false
        }
    }

    fileprivate static func applySpans(of line: MarkdownInline.Line, units: [UInt16], marks: [NSRange]? = nil, level: Int, to storage: NSMutableAttributedString, at start: Int, shown: Bool, palette: Palette) {
        let length = units.count
        func absolute(_ r: NSRange) -> NSRange { NSRange(location: start + r.location, length: r.length) }
        if case let .numbered(marker, _) = line.block {
            let r = absolute(marker)
            if shown {
                storage.addAttribute(.foregroundColor, value: PlatformColor.bnSecondary, range: r)
            } else {
                storage.addAttributes(palette.hiddenMarkAttributes, range: r)
            }
        }

        if !line.spans.isEmpty {
            // Bold and italic can nest and overlap, so fonts are worked out per run of characters.
            var traits: [UInt8]?
            func mark(_ r: NSRange, _ flag: UInt8) {
                if traits == nil { traits = [UInt8](repeating: 0, count: length) }
                for i in r.location..<NSMaxRange(r) { traits?[i] |= flag }
            }
            for span in line.spans {
                let content = absolute(span.content)
                switch span.kind {
                case .bold:
                    mark(span.content, 1)
                case .italic:
                    mark(span.content, 2)
                case .strikethrough:
                    storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: content)
                case .underline:
                    storage.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: content)
                case .highlight, .code, .wikiLink, .link, .tag, .math, .footnoteReference, .footnoteDefinition, .bareURL:
                    break
                }
            }
            if let traits {
                var i = 0
                while i < length {
                    let t = traits[i]
                    var j = i + 1
                    while j < length, traits[j] == t { j += 1 }
                    if t != 0 {
                        let hebrew = t & 2 != 0 && units[i..<j].contains { (0x0590...0x05FF).contains($0) }
                        let font: PlatformFont
                        if line.block == .code {
                            font = palette.codeFont(bold: t & 1 != 0, italic: t & 2 != 0, hebrew: hebrew)
                        } else {
                            font = hebrew ? palette.slanted(level: level, bold: t & 1 != 0) : palette.font(level: level, bold: t & 1 != 0, italic: t & 2 != 0)
                        }
                        storage.addAttribute(.font, value: font, range: NSRange(location: start + i, length: j - i))
                    }
                    i = j
                }
            }
            for span in line.spans {
                let content = absolute(span.content)
                switch span.kind {
                case let .highlight(color):
                    storage.addAttribute(.backgroundColor, value: PlatformColor.bnHighlightFill(color), range: content)
                case .code:
                    storage.addAttributes(palette.codeSpanAttributes, range: content)
                case let .wikiLink(target):
                    storage.addAttributes([
                        .foregroundColor: PlatformColor.bnAccent,
                        .underlineStyle: NSUnderlineStyle.single.rawValue,
                        .bnWikiTarget: target,
                    ], range: content)
                case let .link(url):
                    storage.addAttributes([
                        .foregroundColor: PlatformColor.bnAccent,
                        .underlineStyle: NSUnderlineStyle.single.rawValue,
                        .bnExternalLink: url,
                    ], range: content)
                case .bareURL:
                    let urlText = String(decoding: units[span.content.location..<NSMaxRange(span.content)], as: UTF16.self)
                    storage.addAttributes([
                        .foregroundColor: PlatformColor.bnAccent,
                        .underlineStyle: NSUnderlineStyle.single.rawValue,
                        .bnExternalLink: urlText,
                    ], range: content)
                case let .tag(name):
                    storage.addAttributes([
                        .foregroundColor: PlatformColor.bnAccent,
                        .backgroundColor: PlatformColor.bnAccent.withAlphaComponent(0.11),
                        .bnTag: name,
                    ], range: content)
                case .math:
                    storage.addAttributes([
                        .font: palette.math,
                        .foregroundColor: PlatformColor.bnAccent,
                    ], range: content)
                case let .footnoteReference(id):
                    storage.addAttributes([
                        .font: palette.footnote,
                        .foregroundColor: PlatformColor.bnAccent,
                        .baselineOffset: NSNumber(value: Double(palette.body.pointSize * 0.34)),
                        .bnFootnoteID: id,
                        .bnFootnoteDefinition: false,
                    ], range: content)
                case let .footnoteDefinition(id):
                    storage.addAttributes([
                        .font: palette.footnote,
                        .foregroundColor: PlatformColor.bnAccent,
                        .baselineOffset: NSNumber(value: Double(palette.body.pointSize * 0.30)),
                        .bnFootnoteID: id,
                        .bnFootnoteDefinition: true,
                    ], range: content)
                case .bold, .italic, .strikethrough, .underline:
                    break
                }
            }
        }

        for range in (marks ?? line.marks) {
            let r = absolute(range)
            if shown {
                storage.addAttributes(palette.shownMarkAttributes, range: r)
            } else {
                storage.addAttributes(palette.hiddenMarkAttributes, range: r)
            }
        }
    }

    /// A table's source takes no room and draws nothing, wherever the caret is: the first line is as tall as the grid
    /// over it (`TableOverlay`) and the others have no height. Only what this pass touches is changed, so a keystroke in a
    /// cell of a long table costs one line. Only attributes change: the storage still holds the file's bytes.
    private static func hideTables(_ storage: NSTextStorage, in whole: NSRange, context: Context, palette: Palette) {
        guard !context.tables.isEmpty else { return }
        let ns = storage.string as NSString
        for span in context.tables {
            if context.isFolded(span.range.location) { continue }
            let touched = NSIntersectionRange(span.range, whole)
            guard touched.length > 0 else { continue }
            var at = touched.location
            while at < NSMaxRange(touched) {
                let paragraph = ns.paragraphRange(for: NSRange(location: at, length: 0))
                let isFirst = paragraph.location <= span.range.location
                let style = NSMutableParagraphStyle()
                style.lineBreakMode = .byClipping
                if isFirst {
                    style.minimumLineHeight = span.height
                } else {
                    style.minimumLineHeight = 0.01
                    style.maximumLineHeight = 0.01
                }
                storage.setAttributes([
                    .font: palette.hidden,
                    .foregroundColor: PlatformColor.clear,
                    .bnHiddenMark: true,
                    .paragraphStyle: style,
                    .bnLineDecoration: LineDecoration(kind: isFirst ? .tableAnchor : .tableHidden, rightToLeft: span.rightToLeft, lead: 0),
                ], range: NSIntersectionRange(paragraph, span.range))
                let next = NSMaxRange(paragraph)
                if next <= at { break }
                at = next
            }
        }
    }

    /// An attachment embed's one source line reserves exactly the room its native block needs. The bytes remain in the
    /// storage, but they never draw: the block view is the representation, just as a grid is the representation of a table.
    private static func hideAttachments(_ storage: NSTextStorage, in whole: NSRange, context: Context, palette: Palette) {
        guard !context.attachments.isEmpty else { return }
        for span in context.attachments {
            if context.isFolded(span.range.location) { continue }
            let touched = NSIntersectionRange(span.range, whole)
            guard touched.length > 0 else { continue }
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byClipping
            style.minimumLineHeight = span.height
            style.maximumLineHeight = span.height
            style.paragraphSpacing = 0
            storage.setAttributes([
                .font: palette.hidden,
                .foregroundColor: PlatformColor.clear,
                .bnHiddenMark: true,
                .paragraphStyle: style,
                .bnLineDecoration: LineDecoration(kind: .attachmentAnchor, rightToLeft: false, lead: 0),
            ], range: touched)
        }
    }

    /// A note transclusion's one source line reserves exactly the room its native card needs.
    private static func hideNoteEmbeds(_ storage: NSTextStorage, in whole: NSRange, context: Context, palette: Palette) {
        guard !context.noteEmbeds.isEmpty else { return }
        for span in context.noteEmbeds {
            if context.isFolded(span.range.location) { continue }
            let touched = NSIntersectionRange(span.range, whole)
            guard touched.length > 0 else { continue }
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byClipping
            style.minimumLineHeight = span.height
            style.maximumLineHeight = span.height
            style.paragraphSpacing = 0
            storage.setAttributes([
                .font: palette.hidden,
                .foregroundColor: PlatformColor.clear,
                .bnHiddenMark: true,
                .paragraphStyle: style,
                .bnLineDecoration: LineDecoration(kind: .noteEmbedAnchor, rightToLeft: false, lead: 0),
            ], range: touched)
        }
    }

    /// What the styling reserves for an embed before its media has reported dimensions.
    static func estimatedAttachmentHeight(_ embed: AttachmentEmbed, scale: CGFloat = 1.0) -> CGFloat {
        let base: CGFloat = embed.kind == .pdf ? 380 : 280
        return ceil(base * scale + 44)
    }

    static func estimatedNoteEmbedHeight(scale: CGFloat = 1.0) -> CGFloat {
        ceil(132 * scale + 24)
    }

    static func estimatedTableHeight(_ table: MarkdownTable, scale: CGFloat = 1.0) -> CGFloat {
        let body = scaledFont(PlatformFont.preferredFont(forTextStyle: .body), by: scale)
        let row = ceil(lineHeight(of: body)) + 2 * TableGridMetrics.cellPaddingY
        return row * CGFloat(table.gridRowCount) + TableGridMetrics.marginAbove + TableGridMetrics.marginBelow
    }

    /// Paints table cells: their text with its inline Markdown, for one pass over a grid. Fonts are the note's, so a cell
    /// reads like the text around it.
    @MainActor
    final class CellPainter {
        private let palette: Palette
        private let header: PlatformFont

        init(scale: CGFloat = 1.0) {
            palette = Palette(scale: scale)
            header = PlatformFont.systemFont(ofSize: palette.body.pointSize, weight: .semibold)
        }

        var lineHeight: CGFloat { MarkdownStyler.lineHeight(of: palette.body) }

        /// A cell's paragraph: right to left if its text is, or if it has none and the table is. An explicit alignment
        /// goes by the table's direction, as in the note view.
        func paragraph(text: String, alignment: MarkdownTable.Alignment, tableRightToLeft: Bool) -> NSParagraphStyle {
            let rightToLeft = MarkdownTable.statedRightToLeft(ofText: text) ?? tableRightToLeft
            let style = NSMutableParagraphStyle()
            style.baseWritingDirection = rightToLeft ? .rightToLeft : .leftToRight
            switch alignment {
            case .none: style.alignment = rightToLeft ? .right : .left
            case .center: style.alignment = .center
            case .left: style.alignment = tableRightToLeft ? .right : .left
            case .right: style.alignment = tableRightToLeft ? .left : .right
            }
            return style
        }

        func attributes(isHeader: Bool, paragraph: NSParagraphStyle) -> [NSAttributedString.Key: Any] {
            [.font: isHeader ? header : palette.body, .foregroundColor: PlatformColor.bnText, .paragraphStyle: paragraph]
        }

        /// A cell as it looks. With `showsMarks`, the same characters as `text`, marks dimmed, as on a line being edited.
        /// Without, the marks are gone: what a reader sees.
        func text(_ text: String, isHeader: Bool, showsMarks: Bool, alignment: MarkdownTable.Alignment, tableRightToLeft: Bool) -> NSAttributedString {
            let out = NSMutableAttributedString(string: text, attributes: attributes(isHeader: isHeader, paragraph: paragraph(text: text, alignment: alignment, tableRightToLeft: tableRightToLeft)))
            guard !text.isEmpty else { return out }
            let units = Array(text.utf16)
            let line = MarkdownInline.inline(units: units)
            MarkdownStyler.applySpans(of: line, units: units, level: 0, to: out, at: 0, shown: showsMarks, palette: palette)
            if !showsMarks {
                for mark in line.marks.reversed() { out.deleteCharacters(in: mark) }
            }
            return out
        }
    }

    /// Typing attributes for a paragraph: its plain look, so that what is typed next to a mark is neither dim nor hidden,
    /// also during a composition, when nothing is restyled.
    static func typing(forParagraph units: [UInt16], role: FencedCode.Role, monostyled: Bool = false, rightToLeft: Bool, shown: Bool = false, headingCollapsed: Bool? = nil, scale: CGFloat = 1.0) -> [NSAttributedString.Key: Any] {
        let line = MarkdownInline.line(units: units, fence: role, monostyled: monostyled)
        return look(of: line, units: units, role: role, rightToLeft: rightToLeft, shown: shown, headingCollapsed: headingCollapsed, palette: Palette(scale: scale)).attributes
    }

    /// Typing attributes for an empty note.
    static func typing(scale: CGFloat = 1.0) -> [NSAttributedString.Key: Any] {
        typing(forParagraph: [], role: .none, rightToLeft: false, scale: scale)
    }

    static var typing: [NSAttributedString.Key: Any] { typing(scale: 1.0) }
}

// MARK: - the drawn part

/// Draws a paragraph's checkbox, bullet, quote bar, rule or code band. These stand in for marks that are still in the text.
final class MarkdownLayoutFragment: NSTextLayoutFragment {
    private var decoration: LineDecoration? {
        guard let paragraph = textElement as? NSTextParagraph, paragraph.attributedString.length > 0 else { return nil }
        return paragraph.attributedString.attribute(.bnLineDecoration, at: 0, effectiveRange: nil) as? LineDecoration
    }

    private var padding: CGFloat { textLayoutManager?.textContainer?.lineFragmentPadding ?? 0 }
    private var containerWidth: CGFloat { textLayoutManager?.textContainer?.size.width ?? layoutFragmentFrame.maxX }
    /// A fragment's frame hugs its text, so what is drawn here is placed from the container's edges. In this fragment's
    /// coordinates, the container's left edge is at minus the frame's x.
    private var containerLeft: CGFloat { -layoutFragmentFrame.minX }

    override var renderingSurfaceBounds: CGRect {
        guard let decoration else { return super.renderingSurfaceBounds }
        // Nothing to draw, and a surface as tall as the grid would be memory for no pixels.
        if decoration.isHiddenLine { return CGRect(x: 0, y: 0, width: 1, height: 1) }
        return super.renderingSurfaceBounds.union(CGRect(x: containerLeft, y: 0, width: containerWidth, height: layoutFragmentFrame.height))
    }

    /// The first line's slot in front of its text, in this fragment's coordinates.
    func markerSlot(lead: CGFloat, rightToLeft: Bool, scale: CGFloat = 1.0, slotWidth: CGFloat? = nil) -> CGRect {
        let line = textLineFragments.first
        let height = line?.typographicBounds.height ?? layoutFragmentFrame.height
        let top = line?.typographicBounds.minY ?? 0
        let width = slotWidth ?? LivePreviewMetrics.markerSlot(scale: scale)
        let x = rightToLeft
            ? containerLeft + containerWidth - padding - lead - width
            : containerLeft + padding + lead
        return CGRect(x: x, y: top, width: width, height: height)
    }

    override func draw(at point: CGPoint, in context: CGContext) {
        if decoration?.isHiddenLine == true { return }
        if let decoration {
            context.saveGState()
            context.translateBy(x: point.x, y: point.y)
            drawDecoration(decoration, in: context)
            context.restoreGState()
        }
        super.draw(at: point, in: context)
    }

    private func drawDecoration(_ decoration: LineDecoration, in context: CGContext) {
        let scale = decoration.scale
        switch decoration.kind {
        case let .checkbox(done):
            let slot = markerSlot(lead: decoration.lead, rightToLeft: decoration.rightToLeft, scale: scale)
            let size = checkboxSize(scale: scale)
            drawCheckbox(done: done, size: size, at: glyphCenter(in: slot, rightToLeft: decoration.rightToLeft, inset: size / 2 + 6 * scale), context)
        case .bullet:
            let slot = markerSlot(lead: decoration.lead, rightToLeft: decoration.rightToLeft, scale: scale)
            let size: CGFloat = 5.5 * scale
            let center = glyphCenter(in: slot, rightToLeft: decoration.rightToLeft, inset: 12 * scale)
            context.setFillColor(PlatformColor.bnSecondary.cgColor)
            context.fillEllipse(in: CGRect(x: center.x - size / 2, y: center.y - size / 2, width: size, height: size))
        case .dashed:
            let slot = markerSlot(lead: decoration.lead, rightToLeft: decoration.rightToLeft, scale: scale)
            let center = glyphCenter(in: slot, rightToLeft: decoration.rightToLeft, inset: 12 * scale)
            context.setFillColor(PlatformColor.bnSecondary.cgColor)
            let w = 8 * scale, h = 1.6 * scale
            context.fill(CGRect(x: center.x - w / 2, y: center.y - h / 2, width: w, height: h))
        case let .numbered(label, slotWidth, headingLevel):
            let slot = markerSlot(lead: decoration.lead, rightToLeft: decoration.rightToLeft, scale: scale, slotWidth: slotWidth)
            drawNumberedLabel(label, headingLevel: headingLevel, scale: scale, in: slot, rightToLeft: decoration.rightToLeft, context: context)
        case .quote:
            guard layoutFragmentFrame.height > 2 else { break }
            let x = decoration.rightToLeft ? containerLeft + containerWidth - padding - 3 : containerLeft + padding
            context.setFillColor(PlatformColor.bnAccent.cgColor)
            let bar = CGRect(x: x, y: 1, width: 3, height: layoutFragmentFrame.height - 2)
            let r = min(1.5, bar.height / 2)
            context.addPath(CGPath(roundedRect: bar, cornerWidth: r, cornerHeight: r, transform: nil))
            context.fillPath()
        case .rule:
            let y = (textLineFragments.first?.typographicBounds.height ?? layoutFragmentFrame.height) / 2
            context.setFillColor(PlatformColor.bnSeparator.cgColor)
            context.fill(CGRect(x: containerLeft + padding, y: y, width: containerWidth - 2 * padding, height: 1))
        case .codeFirst, .codeMiddle, .codeLast:
            drawCodeBand(decoration.kind, in: context)
        case let .calloutFirst(kind, title, collapsed, isLast):
            drawCallout(kind: kind, title: title, isFirst: true, isLast: isLast, collapsed: collapsed, rightToLeft: decoration.rightToLeft, scale: scale, in: context)
        case let .calloutMiddle(kind):
            drawCallout(kind: kind, title: nil, isFirst: false, isLast: false, collapsed: nil, rightToLeft: decoration.rightToLeft, scale: scale, in: context)
        case let .calloutLast(kind):
            drawCallout(kind: kind, title: nil, isFirst: false, isLast: true, collapsed: nil, rightToLeft: decoration.rightToLeft, scale: scale, in: context)
        case let .headingDisclosure(collapsed):
            let slotWidth = LivePreviewMetrics.headingDisclosureSlot(scale: scale)
            let slot = markerSlot(lead: 0, rightToLeft: decoration.rightToLeft, scale: scale, slotWidth: slotWidth)
            drawHeadingDisclosure(collapsed: collapsed, rightToLeft: decoration.rightToLeft, scale: scale, in: slot, context: context)
        case .tableAnchor, .tableHidden, .foldedLine, .attachmentAnchor, .noteEmbedAnchor:
            break
        }
    }

    private func drawCallout(kind: CalloutKind, title visibleTitle: String?, isFirst: Bool, isLast: Bool, collapsed: Bool?, rightToLeft: Bool, scale: CGFloat, in context: CGContext) {
        let tint = PlatformColor.bnCallout(kind)
        let radius: CGFloat = 9 * scale
        let band = CGRect(x: containerLeft + padding - 4, y: 0, width: containerWidth - 2 * padding + 8, height: layoutFragmentFrame.height)
        guard band.width > 2, band.height > 0 else { return }
        var rounded = band
        if !isFirst {
            rounded.origin.y -= radius
            rounded.size.height += radius
        }
        if !isLast {
            rounded.size.height += radius
        }
        context.saveGState()
        context.clip(to: band)
        let path = CGMutablePath()
        path.addRoundedRect(in: rounded, cornerWidth: radius, cornerHeight: radius)
        context.addPath(path)
        context.setFillColor(tint.withAlphaComponent(0.085).cgColor)
        context.fillPath()
        context.restoreGState()

        let barWidth: CGFloat = 3.5 * scale
        let barX = rightToLeft ? band.maxX - barWidth - 4 : band.minX + 4
        let bar = CGRect(x: barX, y: band.minY + 3, width: barWidth, height: max(1, band.height - 6))
        context.setFillColor(tint.cgColor)
        let barPath = CGMutablePath()
        barPath.addRoundedRect(in: bar, cornerWidth: barWidth / 2, cornerHeight: barWidth / 2)
        context.addPath(barPath)
        context.fillPath()

        guard isFirst, let line = textLineFragments.first else { return }
        let iconSide = 15 * scale
        let contentLeading = rightToLeft ? band.maxX - 13 * scale - iconSide : band.minX + 13 * scale
        let iconRect = CGRect(x: contentLeading, y: line.typographicBounds.midY - iconSide / 2, width: iconSide, height: iconSide)
        drawCalloutSymbol(kind: kind, in: iconRect, tint: tint, scale: scale)

        let font = PlatformFont.systemFont(ofSize: PlatformFont.preferredFont(forTextStyle: .body).pointSize * scale, weight: .semibold)
        let title = visibleTitle ?? kind.rawValue.capitalized
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: tint]
        let ctLine = CTLineCreateWithAttributedString(NSAttributedString(string: title, attributes: attrs))
        let textX = rightToLeft
            ? contentLeading - 7 * scale - CGFloat(CTLineGetTypographicBounds(ctLine, nil, nil, nil))
            : contentLeading + iconSide + 7 * scale
        let baselineY = line.typographicBounds.minY + line.glyphOrigin.y
        context.saveGState()
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        context.textPosition = CGPoint(x: textX, y: baselineY)
        CTLineDraw(ctLine, context)
        context.restoreGState()

        if let collapsed {
            let slotSide = LivePreviewMetrics.headingDisclosureSlot(scale: scale)
            let slot = CGRect(x: rightToLeft ? band.minX + 6 * scale : band.maxX - slotSide - 6 * scale,
                              y: line.typographicBounds.minY,
                              width: slotSide,
                              height: line.typographicBounds.height)
            drawHeadingDisclosure(collapsed: collapsed, rightToLeft: rightToLeft, scale: scale, in: slot, context: context)
        }
    }

    private func drawCalloutSymbol(kind: CalloutKind, in rect: CGRect, tint: PlatformColor, scale: CGFloat) {
        let name: String
        switch kind {
        case .note: name = "pencil.line"
        case .abstract: name = "doc.text.magnifyingglass"
        case .info: name = "info.circle"
        case .todo: name = "checklist"
        case .tip: name = "lightbulb"
        case .success: name = "checkmark.circle"
        case .question: name = "questionmark.circle"
        case .warning: name = "exclamationmark.triangle"
        case .failure: name = "xmark.octagon"
        case .danger: name = "bolt.trianglebadge.exclamationmark"
        case .bug: name = "ladybug"
        case .example: name = "list.bullet.rectangle"
        case .quote: name = "quote.opening"
        }
        #if os(iOS)
        let configuration = UIImage.SymbolConfiguration(pointSize: rect.height, weight: .semibold, scale: .small)
        let image = UIImage(systemName: name, withConfiguration: configuration)?.withTintColor(tint, renderingMode: .alwaysOriginal)
        image?.draw(in: rect)
        #else
        let configuration = NSImage.SymbolConfiguration(pointSize: rect.height, weight: .semibold)
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
        image?.draw(in: rect)
        #endif
    }

    private func drawHeadingDisclosure(collapsed: Bool, rightToLeft: Bool, scale: CGFloat, in slot: CGRect, context: CGContext) {
        let center = CGPoint(x: slot.midX, y: slot.midY + 0.5 * scale)
        let arm = 3.6 * scale
        let depth = 2.6 * scale
        context.setStrokeColor((collapsed ? PlatformColor.bnAccent : PlatformColor.bnSecondary).cgColor)
        context.setLineWidth(max(1.5, 1.7 * scale))
        context.setLineCap(.round)
        context.setLineJoin(.round)
        if collapsed {
            if rightToLeft {
                context.move(to: CGPoint(x: center.x + depth * 0.55, y: center.y - arm))
                context.addLine(to: CGPoint(x: center.x - depth * 0.85, y: center.y))
                context.addLine(to: CGPoint(x: center.x + depth * 0.55, y: center.y + arm))
            } else {
                context.move(to: CGPoint(x: center.x - depth * 0.55, y: center.y - arm))
                context.addLine(to: CGPoint(x: center.x + depth * 0.85, y: center.y))
                context.addLine(to: CGPoint(x: center.x - depth * 0.55, y: center.y + arm))
            }
        } else {
            context.move(to: CGPoint(x: center.x - arm, y: center.y - depth * 0.55))
            context.addLine(to: CGPoint(x: center.x, y: center.y + depth * 0.85))
            context.addLine(to: CGPoint(x: center.x + arm, y: center.y - depth * 0.55))
        }
        context.strokePath()
    }

    private func checkboxSize(scale: CGFloat) -> CGFloat {
        ceil(PlatformFont.preferredFont(forTextStyle: .body).pointSize * scale * 1.05)
    }

    private func drawNumberedLabel(_ label: String, headingLevel: Int, scale: CGFloat, in slot: CGRect, rightToLeft: Bool, context: CGContext) {
        let font = MarkdownStyler.numberFont(level: headingLevel, scale: scale)
        let displayText = rightToLeft ? ("\u{200F}" + label) : label
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: PlatformColor.bnSecondary,
        ]
        let attrStr = NSAttributedString(string: displayText, attributes: attrs)
        let ctLine = CTLineCreateWithAttributedString(attrStr)
        let width = CGFloat(CTLineGetTypographicBounds(ctLine, nil, nil, nil))
        let x = rightToLeft ? (slot.maxX - width) : slot.minX
        let line = textLineFragments.first
        let baselineY: CGFloat
        if let line, line.glyphOrigin.y >= font.ascender * 0.6 {
            baselineY = line.typographicBounds.minY + line.glyphOrigin.y
        } else {
            let lh = MarkdownStyler.lineHeight(of: font)
            baselineY = slot.minY + font.ascender + max(0, (slot.height - lh) / 2)
        }
        context.saveGState()
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        context.textPosition = CGPoint(x: x, y: baselineY)
        CTLineDraw(ctLine, context)
        context.restoreGState()
    }

    /// The middle of a glyph in a slot: `inset` from the slot's text end, on the middle of the first line. Not on the
    /// baseline: a line with no text yet has its baseline in another place.
    private func glyphCenter(in slot: CGRect, rightToLeft: Bool, inset: CGFloat) -> CGPoint {
        CGPoint(x: rightToLeft ? slot.minX + inset : slot.maxX - inset, y: slot.midY)
    }

    private func drawCheckbox(done: Bool, size: CGFloat, at center: CGPoint, _ context: CGContext) {
        let circle = CGRect(x: center.x - size / 2, y: center.y - size / 2, width: size, height: size)
        if done {
            context.setFillColor(PlatformColor.bnAccent.cgColor)
            context.fillEllipse(in: circle)
            context.setStrokeColor(PlatformColor.white.cgColor)
            context.setLineWidth(max(1.5, size * 0.11))
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.move(to: CGPoint(x: center.x - size * 0.24, y: center.y + size * 0.02))
            context.addLine(to: CGPoint(x: center.x - size * 0.06, y: center.y + size * 0.2))
            context.addLine(to: CGPoint(x: center.x + size * 0.26, y: center.y - size * 0.2))
            context.strokePath()
        } else {
            context.setStrokeColor(PlatformColor.bnSecondary.cgColor)
            context.setLineWidth(1.2)
            context.strokeEllipse(in: circle.insetBy(dx: 0.6, dy: 0.6))
        }
    }

    private func drawCodeBand(_ kind: LineDecoration.Kind, in context: CGContext) {
        // Not the frame's height: at the end of a note it also holds the empty line after the last line ending.
        let height = textLineFragments.last { $0.characterRange.length > 0 }?.typographicBounds.maxY ?? layoutFragmentFrame.height
        let band = CGRect(x: containerLeft + padding - 4, y: 0, width: containerWidth - 2 * padding + 8, height: height)
        guard band.width > 0, band.height > 0 else { return }
        let radius: CGFloat = kind == .codeMiddle ? 0 : 7
        context.setFillColor(PlatformColor.bnCodeFill.cgColor)
        guard radius > 0 else { return context.fill(band) }
        let path = CGMutablePath()
        let rounded = kind == .codeFirst
            ? CGRect(x: band.minX, y: band.minY, width: band.width, height: band.height + radius)
            : CGRect(x: band.minX, y: band.minY - radius, width: band.width, height: band.height + radius)
        let cw = min(radius, rounded.width / 2)
        let ch = min(radius, rounded.height / 2)
        path.addRoundedRect(in: rounded, cornerWidth: cw, cornerHeight: ch)
        context.saveGState()
        context.clip(to: band)
        context.addPath(path)
        context.fillPath()
        context.restoreGState()
    }
}

/// Hands TextKit 2 the fragment above for every paragraph.
final class MarkdownFragmentProvider: NSObject, NSTextLayoutManagerDelegate {
    func textLayoutManager(_ textLayoutManager: NSTextLayoutManager, textLayoutFragmentFor location: any NSTextLocation, in textElement: NSTextElement) -> NSTextLayoutFragment {
        MarkdownLayoutFragment(textElement: textElement, range: textElement.elementRange)
    }
}

// MARK: - what is hidden, as the text and the caret move

/// One editor's styling state, the same on iPhone and Mac: the coordinators only tell it what happened. It sees every
/// change to the text through the storage, whatever made it: typing, the bar, undo, paste or dictation.
@MainActor
final class LivePreview: NSObject, NSTextStorageDelegate {
    let storage: NSTextStorage
    private let layoutManager: NSTextLayoutManager?
    private let fragments = MarkdownFragmentProvider()
    private(set) var context = MarkdownStyler.Context()
    /// Text edited since the last styling, and whether a fence line was among it.
    private var dirty: NSRange?
    private var touchedFence = false
    /// Last settled caret offset so arrowing across hidden inline delimiters snaps in the direction of travel.
    private var previousCaret: Int?
    /// How tall a table's grid is, given its place among the tables. Set by the editor's grid.
    var tableHeight: ((MarkdownTable, Int) -> CGFloat)?
    var attachmentHeight: ((AttachmentEmbed, Int) -> CGFloat)?
    var noteEmbedHeight: ((NoteEmbed, Int) -> CGFloat)?
    /// A table is being typed by hand, as the caret is on its lines: it stays text until the caret leaves them. `|---|-` is
    /// a valid delimiter row well before `|---|---|` is finished, and what comes next must go on being typed there.
    private var isTypingATable = false
    /// A caret on an embed's source line keeps that line editable Markdown instead of a native block.
    private var caretIsOnAnAttachment = false
    private var caretIsOnANoteEmbed = false
    /// The list of tables changed since the editor's grid last looked.
    private var tablesDidChange = false
    /// The list of standalone attachment embeds changed since the editor's overlay last looked.
    private var attachmentsDidChange = false
    /// The list of standalone note transclusions changed since their overlay last looked.
    private var noteEmbedsDidChange = false
    /// Whether this note has at least one collapsible section heading (`##`..`######`, or `#` below the title).
    var hasFoldableHeadings: Bool { context.hidesMarks && context.headingSections.contains(where: \.isFoldable) }
    var hasCollapsedHeadings: Bool { context.hidesMarks && !context.collapsedHeadings.isEmpty }
    var hasExpandedFoldableHeadings: Bool {
        context.hidesMarks && context.headingSections.contains { $0.isFoldable && !context.collapsedHeadings.contains($0.headingRange.location) }
    }

    func isFolded(location: Int) -> Bool {
        context.isFolded(location)
    }
    /// The text changed and, by the end of this turn of the run loop, no one has said so. A text view undoing an edit
    /// while a table's cell has the focus doesn't: it isn't the first responder. What is on screen and in the file must
    /// still follow.
    var editWentUnannounced: (() -> Void)?

    private var ns: NSString { storage.string as NSString }

    init(storage: NSTextStorage, layoutManager: NSTextLayoutManager?, hidesMarks: Bool, zoomScale: CGFloat = 1.0) {
        self.storage = storage
        self.layoutManager = layoutManager
        context.hidesMarks = hidesMarks
        context.zoomScale = min(2.5, max(0.75, zoomScale))
        super.init()
        storage.delegate = self
        layoutManager?.delegate = fragments
    }

    /// The whole text is new: on load, and when a sync replaced it.
    func reload(selection: NSRange, focused: Bool) {
        dirty = nil
        touchedFence = false
        context.fences = FencedCode(text: ns)
        context.headingSections = HeadingSections.scan(ns, fences: context.fences)
        context.collapsedHeadings.removeAll()
        context.foldedRanges = []
        context.revealed = wanted(selection, focused: focused)
        isTypingATable = false
        context.tables = scannedTables()
        let attachmentCaret = focused && selection.length == 0 ? selection.location : nil
        caretIsOnAnAttachment = caretIsInsideAttachmentEmbed(attachmentCaret)
        context.attachments = scannedAttachments(caret: attachmentCaret)
        caretIsOnANoteEmbed = caretIsInsideNoteEmbed(attachmentCaret)
        context.noteEmbeds = scannedNoteEmbeds(caret: attachmentCaret)
        context.calloutSections = CalloutSections.scan(ns, fences: context.fences)
        context.collapsedCallouts = Set(context.calloutSections.filter(\.startsCollapsed).map(\.range.location))
        context.mathBlocks = DisplayMathBlocks.scan(ns, fences: context.fences)
        recomputeFoldedRanges()
        restyleAll()
    }

    /// Every table of the note as it is now, but for one still being typed: new, with the caret on its lines. `caret` is
    /// nil if the note has no caret to type with, and `isTyping` says that a key just put it there.
    private func scannedTables(caret: Int? = nil, isTyping: Bool = false) -> [MarkdownStyler.TableSpan] {
        guard TableEdits.mayHoldTable(ns) else {
            isTypingATable = false
            return []
        }
        let known = context.tables
        var stillTyping = false
        var out: [MarkdownStyler.TableSpan] = []
        for span in TableEdits.spans(in: storage.string) {
            guard span.table.fitsInInteractiveGrid else { continue }
            if let caret, isTyping || isTypingATable, holdsCaret(span.range, caret),
               !known.contains(where: { $0.range.location == span.range.location }) {
                stillTyping = true
                continue
            }
            let rightToLeft = span.table.statedRightToLeft ?? isLineAboveRightToLeft(span.range.location)
            let height = tableHeight?(span.table, out.count) ?? MarkdownStyler.estimatedTableHeight(span.table, scale: context.zoomScale)
            out.append(MarkdownStyler.TableSpan(range: span.range, table: span.table, rightToLeft: rightToLeft, height: height))
        }
        isTypingATable = stillTyping
        return out
    }

    /// The caret is on the table's lines: past its last line ending is what follows.
    private func holdsCaret(_ table: NSRange, _ caret: Int) -> Bool {
        let end = NSMaxRange(table)
        guard table.location <= caret, caret <= end else { return false }
        if caret < end { return true }
        let last = end > 0 ? ns.character(at: end - 1) : 0
        return last != 0x0A && last != 0x0D
    }

    /// Whether the list of tables changed since this was last asked, and so the grids have to catch up.
    func takeTablesChange() -> Bool {
        defer { tablesDidChange = false }
        return tablesDidChange
    }

    /// The direction of the nearest line with text above this offset: a new table in a Hebrew note starts on the right.
    private func isLineAboveRightToLeft(_ location: Int) -> Bool {
        var at = location
        for _ in 0..<32 where at > 0 {
            var start = 0, contentsEnd = 0
            ns.getParagraphStart(&start, end: nil, contentsEnd: &contentsEnd, for: NSRange(location: at - 1, length: 0))
            let line = ns.substring(with: NSRange(location: start, length: contentsEnd - start))
            if line.contains(where: { !$0.isWhitespace }) { return MarkdownEdits.isRightToLeft(paragraph: line) }
            at = start
        }
        return false
    }

    /// Looks for tables again after an edit, and says which text has to be styled again because of that: what stopped
    /// being a table, what became one, and the first line of one whose grid changed height. A keystroke in a cell is
    /// only its own line.
    private func rescanTables(caret: Int?, isTyping: Bool) -> [NSRange] {
        let old = context.tables
        let fresh = scannedTables(caret: caret, isTyping: isTyping)
        context.tables = fresh
        guard old != fresh else { return [] }
        tablesDidChange = true
        var ranges: [NSRange] = []
        for table in old where !fresh.contains(where: { $0.range.location == table.range.location }) {
            ranges.append(table.range)
        }
        for table in fresh {
            guard let was = old.first(where: { $0.range.location == table.range.location }) else {
                ranges.append(table.range)
                continue
            }
            if was.table.rows.count != table.table.rows.count || was.table.columnCount != table.table.columnCount {
                ranges.append(NSUnionRange(was.range, table.range))
            } else if was.height != table.height {
                ranges.append(NSRange(location: table.range.location, length: 1))
            }
        }
        return ranges
    }

    /// Every standalone attachment embed in document order. Lines inside fenced code and interactive table source stay text;
    /// the one line holding the caret does too, so its target and width remain editable Markdown.
    private func scannedAttachments(caret: Int? = nil) -> [MarkdownStyler.AttachmentSpan] {
        var out: [MarkdownStyler.AttachmentSpan] = []
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: [.byParagraphs, .substringNotRequired]) { [self] _, contents, enclosing, _ in
            guard contents.length > 0, self.context.fences.role(ofParagraphAt: contents.location) == .none else { return }
            if self.context.tables.contains(where: { NSIntersectionRange($0.range, enclosing).length > 0 }) { return }
            var units = [UInt16](repeating: 0, count: contents.length)
            self.ns.getCharacters(&units, range: contents)
            let paragraph = String(decoding: units, as: UTF16.self)
            guard let embed = AttachmentMarkdown.standaloneEmbed(paragraph) else { return }
            if let caret, self.holdsCaret(enclosing, caret) { return }
            let height = self.attachmentHeight?(embed, out.count) ?? MarkdownStyler.estimatedAttachmentHeight(embed, scale: self.context.zoomScale)
            out.append(MarkdownStyler.AttachmentSpan(range: enclosing, embed: embed, height: height))
        }
        return out
    }

    /// Whether the caret's own paragraph is a standalone attachment embed, independent of whether it is currently hidden.
    private func caretIsInsideAttachmentEmbed(_ caret: Int?) -> Bool {
        guard let caret, caret <= ns.length else { return false }
        let paragraphRange = ns.paragraphRange(for: NSRange(location: min(caret, ns.length), length: 0))
        guard context.fences.role(ofParagraphAt: paragraphRange.location) == .none else { return false }
        var start = 0, contentsEnd = 0
        ns.getParagraphStart(&start, end: nil, contentsEnd: &contentsEnd, for: NSRange(location: min(caret, ns.length), length: 0))
        guard contentsEnd >= start else { return false }
        return AttachmentMarkdown.standaloneEmbed(ns.substring(with: NSRange(location: start, length: contentsEnd - start))) != nil
    }

    /// Every standalone note transclusion in document order, under the same caret/fence/table rules as attachments.
    private func scannedNoteEmbeds(caret: Int? = nil) -> [MarkdownStyler.NoteEmbedSpan] {
        var out: [MarkdownStyler.NoteEmbedSpan] = []
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: [.byParagraphs, .substringNotRequired]) { [self] _, contents, enclosing, _ in
            guard contents.length > 0, self.context.fences.role(ofParagraphAt: contents.location) == .none else { return }
            if self.context.tables.contains(where: { NSIntersectionRange($0.range, enclosing).length > 0 }) { return }
            var units = [UInt16](repeating: 0, count: contents.length)
            self.ns.getCharacters(&units, range: contents)
            let paragraph = String(decoding: units, as: UTF16.self)
            guard let embed = NoteEmbedMarkdown.standaloneEmbed(paragraph) else { return }
            if let caret, self.holdsCaret(enclosing, caret) { return }
            let height = self.noteEmbedHeight?(embed, out.count) ?? MarkdownStyler.estimatedNoteEmbedHeight(scale: self.context.zoomScale)
            out.append(MarkdownStyler.NoteEmbedSpan(range: enclosing, embed: embed, height: height))
        }
        return out
    }

    /// Whether the caret's own paragraph is a standalone note embed, independent of whether it is currently hidden.
    private func caretIsInsideNoteEmbed(_ caret: Int?) -> Bool {
        guard let caret, caret <= ns.length else { return false }
        let paragraphRange = ns.paragraphRange(for: NSRange(location: min(caret, ns.length), length: 0))
        guard context.fences.role(ofParagraphAt: paragraphRange.location) == .none else { return false }
        var start = 0, contentsEnd = 0
        ns.getParagraphStart(&start, end: nil, contentsEnd: &contentsEnd, for: NSRange(location: min(caret, ns.length), length: 0))
        guard contentsEnd >= start else { return false }
        return NoteEmbedMarkdown.standaloneEmbed(ns.substring(with: NSRange(location: start, length: contentsEnd - start))) != nil
    }

    /// Looks for note transclusions again after an edit.
    private func rescanNoteEmbeds(caret: Int? = nil) -> [NSRange] {
        let old = context.noteEmbeds
        let fresh = scannedNoteEmbeds(caret: caret)
        context.noteEmbeds = fresh
        guard old != fresh else { return [] }
        noteEmbedsDidChange = true
        var ranges: [NSRange] = []
        for embed in old where !fresh.contains(where: { $0.range.location == embed.range.location }) {
            ranges.append(embed.range)
        }
        for embed in fresh {
            guard let was = old.first(where: { $0.range.location == embed.range.location }) else {
                ranges.append(embed.range)
                continue
            }
            if was.embed != embed.embed {
                ranges.append(NSUnionRange(was.range, embed.range))
            } else if was.height != embed.height {
                ranges.append(NSRange(location: embed.range.location, length: 1))
            }
        }
        return ranges
    }

    /// Looks for embeds again after an edit. As with tables, only appearances, disappearances and height changes need a restyle.
    private func rescanAttachments(caret: Int? = nil) -> [NSRange] {
        let old = context.attachments
        let fresh = scannedAttachments(caret: caret)
        context.attachments = fresh
        guard old != fresh else { return [] }
        attachmentsDidChange = true
        var ranges: [NSRange] = []
        for attachment in old where !fresh.contains(where: { $0.range.location == attachment.range.location }) {
            ranges.append(attachment.range)
        }
        for attachment in fresh {
            guard let was = old.first(where: { $0.range.location == attachment.range.location }) else {
                ranges.append(attachment.range)
                continue
            }
            if was.embed != attachment.embed {
                ranges.append(NSUnionRange(was.range, attachment.range))
            } else if was.height != attachment.height {
                ranges.append(NSRange(location: attachment.range.location, length: 1))
            }
        }
        return ranges
    }

    /// Whether the list of embeds changed since this was last asked, and so the blocks have to catch up.
    func takeAttachmentsChange() -> Bool {
        defer { attachmentsDidChange = false }
        return attachmentsDidChange
    }

    /// Whether the list of transclusions changed since this was last asked.
    func takeNoteEmbedsChange() -> Bool {
        defer { noteEmbedsDidChange = false }
        return noteEmbedsDidChange
    }

    /// Attachment media changed size or availability, with no change to the text: their hidden lines take the new heights.
    func refreshAttachmentHeights() {
        var changed: [NSRange] = []
        for (index, span) in context.attachments.enumerated() {
            let height = attachmentHeight?(span.embed, index) ?? span.height
            guard height != span.height else { continue }
            context.attachments[index].height = height
            changed.append(NSRange(location: span.range.location, length: 1))
        }
        for range in changed { MarkdownStyler.style(storage, in: range, context: context) }
    }

    /// Transclusion content changed size or availability, with no change to the text.
    func refreshNoteEmbedHeights() {
        var changed: [NSRange] = []
        for (index, span) in context.noteEmbeds.enumerated() {
            let height = noteEmbedHeight?(span.embed, index) ?? span.height
            guard height != span.height else { continue }
            context.noteEmbeds[index].height = height
            changed.append(NSRange(location: span.range.location, length: 1))
        }
        for range in changed { MarkdownStyler.style(storage, in: range, context: context) }
    }

    /// file from this.
    func refreshTableHeights() {
        var changed: [NSRange] = []
        for (index, span) in context.tables.enumerated() {
            let height = tableHeight?(span.table, index) ?? span.height
            guard height != span.height else { continue }
            context.tables[index].height = height
            changed.append(NSRange(location: span.range.location, length: 1))
        }
        for range in changed { MarkdownStyler.style(storage, in: range, context: context) }
    }

    func restyleAll() {
        MarkdownStyler.style(storage, in: NSRange(location: 0, length: storage.length), context: context)
    }

    /// Heading and callout folds share one merged hidden-range index. Both are presentation-only device state.
    private func recomputeFoldedRanges() {
        guard context.hidesMarks else {
            context.foldedRanges = []
            return
        }
        var ranges = HeadingSections.foldedRanges(collapsedStarts: context.collapsedHeadings, in: context.headingSections)
        for span in context.calloutSections where span.isFoldable && context.collapsedCallouts.contains(span.range.location) {
            if span.bodyRange.length > 0 { ranges.append(span.bodyRange) }
        }
        context.foldedRanges = Self.merged(ranges, limit: storage.length)
    }

    /// VoiceOver went on or off.
    func setHidesMarks(_ hides: Bool) {
        guard hides != context.hidesMarks else { return }
        context.hidesMarks = hides
        recomputeFoldedRanges()
        if !context.tables.isEmpty { tablesDidChange = true }
        if !context.attachments.isEmpty { attachmentsDidChange = true }
        if !context.noteEmbeds.isEmpty { noteEmbedsDidChange = true }
        restyleAll()
    }

    /// Stable keys for currently collapsed headings so device-local fold state survives note switches and sync reloads.
    func collapsedHeadingKeys() -> Set<String> {
        guard !context.collapsedHeadings.isEmpty else { return [] }
        let keyMap = Self.headingKeyMap(in: ns, sections: context.headingSections)
        return Set(context.collapsedHeadings.compactMap { keyMap[$0] })
    }

    /// Restores previously collapsed heading keys after a note load or background sync reload without modifying note bytes.
    func restoreCollapsedHeadingKeys(_ keys: Set<String>, avoiding selection: NSRange) {
        guard context.hidesMarks, !keys.isEmpty, !context.headingSections.isEmpty else { return }
        let keyMap = Self.headingKeyMap(in: ns, sections: context.headingSections)
        var restored: Set<Int> = []
        for section in context.headingSections where section.isFoldable {
            if let key = keyMap[section.headingRange.location], keys.contains(key) {
                restored.insert(section.headingRange.location)
            }
        }
        // Never leave the active selection trapped inside a restored collapsed section.
        if selection.location != NSNotFound {
            let hits = HeadingSections.collapsedHeadingsContaining(selection: selection, collapsedStarts: restored, in: context.headingSections)
            restored.subtract(hits)
        }
        guard restored != context.collapsedHeadings else { return }
        context.collapsedHeadings = restored
        recomputeFoldedRanges()
        if !context.tables.isEmpty { tablesDidChange = true }
        if !context.attachments.isEmpty { attachmentsDidChange = true }
        if !context.noteEmbeds.isEmpty { noteEmbedsDidChange = true }
        restyleAll()
    }

    private static func headingKeyMap(in ns: NSString, sections: [HeadingSection]) -> [Int: String] {
        var counts: [String: Int] = [:]
        var out: [Int: String] = [:]
        out.reserveCapacity(sections.count)
        for section in sections where section.isFoldable {
            let safe = clamped(section.headingContentsRange, to: ns.length)
            let raw = ns.substring(with: safe).trimmingCharacters(in: .whitespacesAndNewlines)
            let base = "\(section.level):\(raw)"
            let occurrence = counts[base, default: 0]
            counts[base] = occurrence + 1
            out[section.headingRange.location] = "\(base)#\(occurrence)"
        }
        return out
    }

    /// Toggles the visual fold state of a foldable heading without touching a single byte of the note.
    /// Returns whether the fold changed and an optional adjusted caret selection if the caret was inside the newly collapsed body.
    @discardableResult
    func toggleHeadingFold(at headingStart: Int, currentSelection: NSRange) -> (toggled: Bool, adjustedSelection: NSRange?) {
        guard dirty == nil, context.hidesMarks,
              let section = HeadingSections.section(startingAt: headingStart, in: context.headingSections),
              section.isFoldable else {
            return (false, nil)
        }
        let willCollapse = !context.collapsedHeadings.contains(headingStart)
        if willCollapse {
            context.collapsedHeadings.insert(headingStart)
        } else {
            context.collapsedHeadings.remove(headingStart)
        }
        recomputeFoldedRanges()
        let affected = NSUnionRange(section.headingRange, section.bodyRange)
        MarkdownStyler.style(storage, in: affected, context: context)
        if !context.tables.isEmpty { tablesDidChange = true }
        if !context.attachments.isEmpty { attachmentsDidChange = true }
        if !context.noteEmbeds.isEmpty { noteEmbedsDidChange = true }

        var adjusted: NSRange?
        if willCollapse, section.bodyRange.length > 0, currentSelection.location != NSNotFound {
            let caretInside = currentSelection.length == 0
                ? (currentSelection.location >= section.bodyRange.location && currentSelection.location < NSMaxRange(section.bodyRange))
                : NSIntersectionRange(currentSelection, section.bodyRange).length > 0
            if caretInside {
                let target = min(NSMaxRange(section.headingContentsRange), storage.length)
                adjusted = NSRange(location: target, length: 0)
            }
        }
        return (true, adjusted)
    }

    /// Toggles one foldable Obsidian callout's visual body. The `+`/`-` byte in source is never changed; folding is
    /// session-local presentation state, exactly like heading folds.
    @discardableResult
    func toggleCalloutFold(at calloutStart: Int, currentSelection: NSRange) -> (toggled: Bool, adjustedSelection: NSRange?) {
        guard dirty == nil, context.hidesMarks,
              let span = context.calloutSections.first(where: { $0.range.location == calloutStart }),
              span.isFoldable else {
            return (false, nil)
        }
        let willCollapse = !context.collapsedCallouts.contains(calloutStart)
        if willCollapse {
            context.collapsedCallouts.insert(calloutStart)
        } else {
            context.collapsedCallouts.remove(calloutStart)
        }
        recomputeFoldedRanges()
        MarkdownStyler.style(storage, in: span.range, context: context)
        if !context.tables.isEmpty { tablesDidChange = true }
        if !context.attachments.isEmpty { attachmentsDidChange = true }
        if !context.noteEmbeds.isEmpty { noteEmbedsDidChange = true }

        var adjusted: NSRange?
        if willCollapse, span.bodyRange.length > 0, currentSelection.location != NSNotFound {
            let caretInside = currentSelection.length == 0
                ? (currentSelection.location >= span.bodyRange.location && currentSelection.location < NSMaxRange(span.bodyRange))
                : NSIntersectionRange(currentSelection, span.bodyRange).length > 0
            if caretInside {
                adjusted = NSRange(location: min(NSMaxRange(span.firstLineRange), storage.length), length: 0)
            }
        }
        return (true, adjusted)
    }

    /// Expands all currently collapsed sections without modifying note bytes.
    @discardableResult
    func expandAllHeadings() -> Bool {
        guard !context.collapsedHeadings.isEmpty else { return false }
        context.collapsedHeadings.removeAll()
        recomputeFoldedRanges()
        if !context.tables.isEmpty { tablesDidChange = true }
        if !context.attachments.isEmpty { attachmentsDidChange = true }
        if !context.noteEmbeds.isEmpty { noteEmbedsDidChange = true }
        restyleAll()
        return true
    }

    /// Collapses every foldable heading in the note without modifying note bytes.
    /// If the current selection sits inside a folded body, returns an adjusted caret at the end of its outermost heading.
    @discardableResult
    func collapseAllHeadings(currentSelection: NSRange) -> (changed: Bool, adjustedSelection: NSRange?) {
        guard dirty == nil, context.hidesMarks else { return (false, nil) }
        let all = Set(context.headingSections.filter(\.isFoldable).map(\.headingRange.location))
        guard !all.isEmpty, all != context.collapsedHeadings else { return (false, nil) }
        context.collapsedHeadings = all
        recomputeFoldedRanges()
        if !context.tables.isEmpty { tablesDidChange = true }
        if !context.attachments.isEmpty { attachmentsDidChange = true }
        if !context.noteEmbeds.isEmpty { noteEmbedsDidChange = true }

        var adjusted: NSRange?
        if currentSelection.location != NSNotFound {
            let hits = HeadingSections.collapsedHeadingsContaining(selection: currentSelection, collapsedStarts: all, in: context.headingSections)
            if let outermostStart = hits.min(),
               let section = HeadingSections.section(startingAt: outermostStart, in: context.headingSections) {
                let target = min(NSMaxRange(section.headingContentsRange), storage.length)
                adjusted = NSRange(location: target, length: 0)
            }
        }
        restyleAll()
        return (true, adjusted)
    }

    /// Updates editor zoom scale and restyles all paragraphs cleanly without touching note bytes.
    func setZoomScale(_ scale: CGFloat) {
        let clamped = min(2.5, max(0.75, scale))
        guard abs(clamped - context.zoomScale) >= 0.001 else { return }
        context.zoomScale = clamped
        restyleAll()
    }

    nonisolated func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: StorageEditActions, range editedRange: NSRange, changeInLength delta: Int) {
        guard editedMask.contains(.editedCharacters) else { return }
        MainActor.assumeIsolated { noteEdit(editedRange, delta: delta) }
    }

    private func noteEdit(_ edited: NSRange, delta: Int) {
        if dirty == nil {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.dirty != nil else { return }
                self.editWentUnannounced?()
            }
        }
        if context.fences.textChanged(edited: edited, delta: delta) { touchedFence = true }
        if !context.collapsedHeadings.isEmpty {
            context.collapsedHeadings = HeadingSections.remapCollapsedStarts(
                context.collapsedHeadings,
                oldSections: context.headingSections,
                edited: edited,
                delta: delta
            )
        }
        // Keep `foldedRanges` aligned with post-edit offsets so deleting a folded heading restyles its exact shifted body.
        for i in context.foldedRanges.indices {
            context.foldedRanges[i] = Self.clamped(Self.moved(context.foldedRanges[i], edited: edited, delta: delta), to: storage.length)
        }
        if let revealed = context.revealed { context.revealed = Self.moved(revealed, edited: edited, delta: delta) }
        for i in context.tables.indices { context.tables[i].range = Self.moved(context.tables[i].range, edited: edited, delta: delta) }
        for i in context.attachments.indices { context.attachments[i].range = Self.moved(context.attachments[i].range, edited: edited, delta: delta) }
        for i in context.noteEmbeds.indices { context.noteEmbeds[i].range = Self.moved(context.noteEmbeds[i].range, edited: edited, delta: delta) }
        for i in context.calloutSections.indices {
            context.calloutSections[i].range = Self.moved(context.calloutSections[i].range, edited: edited, delta: delta)
            context.calloutSections[i].firstLineRange = Self.moved(context.calloutSections[i].firstLineRange, edited: edited, delta: delta)
            context.calloutSections[i].bodyRange = Self.moved(context.calloutSections[i].bodyRange, edited: edited, delta: delta)
            context.calloutSections[i].titleSourceRange = Self.moved(context.calloutSections[i].titleSourceRange, edited: edited, delta: delta)
        }
        for i in context.mathBlocks.indices {
            context.mathBlocks[i].range = Self.moved(context.mathBlocks[i].range, edited: edited, delta: delta)
            context.mathBlocks[i].openingRange = Self.moved(context.mathBlocks[i].openingRange, edited: edited, delta: delta)
            context.mathBlocks[i].contentRange = Self.moved(context.mathBlocks[i].contentRange, edited: edited, delta: delta)
            if let closing = context.mathBlocks[i].closingRange {
                context.mathBlocks[i].closingRange = Self.moved(closing, edited: edited, delta: delta)
            }
        }
        if !context.collapsedCallouts.isEmpty {
            context.collapsedCallouts = Set(context.collapsedCallouts.map {
                Self.moved(NSRange(location: $0, length: 1), edited: edited, delta: delta).location
            }.filter { $0 >= 0 && $0 <= storage.length })
        }
        dirty = dirty.map { Self.moved($0, edited: edited, delta: delta) }.map { NSUnionRange($0, edited) } ?? edited
    }

    /// A range of text after an edit: moved along, and grown to hold the edit if it touches it.
    private static func moved(_ range: NSRange, edited: NSRange, delta: Int) -> NSRange {
        let oldEnd = NSMaxRange(edited) - delta
        if NSMaxRange(range) < edited.location { return range }
        if range.location > oldEnd { return NSRange(location: range.location + delta, length: range.length) }
        let start = min(range.location, edited.location)
        return NSRange(location: start, length: max(NSMaxRange(range) + delta, NSMaxRange(edited)) - start)
    }

    private func wanted(_ selection: NSRange, focused: Bool) -> NSRange? {
        guard focused else { return nil }
        let length = storage.length
        let location = min(selection.location, length)
        return ns.paragraphRange(for: NSRange(location: location, length: min(selection.length, length - location)))
    }

    /// Text changed and hasn't been styled yet. A selection change that arrives now is part of that edit: the text view
    /// isn't done with the text's attributes (UIKit resets the writing direction after this point), so styling waits for
    /// the text-did-change that comes next.
    var isEditPending: Bool { dirty != nil }

    /// The text, the selection or the focus changed. Never call during a composition: its text isn't final.
    func update(selection: NSRange, focused: Bool) {
        let edited = dirty
        dirty = nil
        var all = false
        if let edited, touchedFence || FencedCode.hasFenceLine(ns, in: Self.clamped(edited, to: storage.length)) {
            let fresh = FencedCode(text: ns)
            all = fresh != context.fences
            context.fences = fresh
        }
        touchedFence = false
        let old = context.revealed
        let new = wanted(selection, focused: focused)
        context.revealed = new
        let caret = focused && selection.length == 0 ? selection.location : nil
        defer { previousCaret = caret }
        // A key at the caret, as against a paste or an undo: those put down a whole table, finished.
        let isTyping = edited.map { $0.length <= 2 && NSMaxRange($0) == selection.location } ?? false
        let oldFolded = context.foldedRanges
        var headingChangeRanges: [NSRange] = []
        if edited != nil || all {
            let oldFoldableStarts = Set(context.headingSections.filter(\.isFoldable).map(\.headingRange.location))
            let newSections = HeadingSections.scan(ns, fences: context.fences)
            context.headingSections = newSections
            let newFoldableStarts = Set(newSections.filter(\.isFoldable).map(\.headingRange.location))
            context.collapsedHeadings.formIntersection(newFoldableStarts)
            for section in newSections where section.isFoldable != oldFoldableStarts.contains(section.headingRange.location) {
                headingChangeRanges.append(section.headingRange)
            }
            for oldStart in oldFoldableStarts where !newFoldableStarts.contains(oldStart) && oldStart < storage.length {
                headingChangeRanges.append(NSRange(location: oldStart, length: 1))
            }
            let newCallouts = CalloutSections.scan(ns, fences: context.fences)
            let oldCallouts = context.calloutSections
            let previouslyCollapsedCallouts = context.collapsedCallouts
            let expandedDefaultCollapsedStarts = Set(oldCallouts.filter { $0.startsCollapsed && !previouslyCollapsedCallouts.contains($0.range.location) }.map(\.range.location))
            context.calloutSections = newCallouts
            let validStarts = Set(newCallouts.filter(\.isFoldable).map(\.range.location))
            context.collapsedCallouts.formIntersection(validStarts)
            for span in newCallouts where span.startsCollapsed && !expandedDefaultCollapsedStarts.contains(span.range.location) {
                context.collapsedCallouts.insert(span.range.location)
            }
            if oldCallouts != newCallouts {
                for span in oldCallouts + newCallouts { headingChangeRanges.append(span.range) }
            }
            let oldMathBlocks = context.mathBlocks
            let newMathBlocks = DisplayMathBlocks.scan(ns, fences: context.fences)
            context.mathBlocks = newMathBlocks
            // Opening or closing a display block restyles every line between the delimiters, not only the edited one.
            if oldMathBlocks != newMathBlocks {
                for block in oldMathBlocks + newMathBlocks { headingChangeRanges.append(block.range) }
            }
        }
        // Auto-unfold whenever the selection enters a folded body — including when Find-in-Note moves selection while
        // the Find bar owns first responder (`focused == false`).
        if context.hidesMarks, !context.collapsedHeadings.isEmpty, selection.location != NSNotFound {
            let safeSelection = Self.clamped(selection, to: storage.length)
            let hits = HeadingSections.collapsedHeadingsContaining(
                selection: safeSelection,
                collapsedStarts: context.collapsedHeadings,
                in: context.headingSections
            )
            if !hits.isEmpty {
                for start in hits {
                    context.collapsedHeadings.remove(start)
                    if let section = HeadingSections.section(startingAt: start, in: context.headingSections) {
                        headingChangeRanges.append(NSUnionRange(section.headingRange, section.bodyRange))
                    }
                }
            }
        }
        // A selection that lands inside a folded callout (for example through Find) unfolds that callout too;
        // unlike a `-` marker's initial state, this is the user's explicit current position.
        if context.hidesMarks, !context.collapsedCallouts.isEmpty, selection.location != NSNotFound {
            let safeSelection = Self.clamped(selection, to: storage.length)
            for span in context.calloutSections where context.collapsedCallouts.contains(span.range.location) && span.bodyRange.length > 0 {
                let caretInside = safeSelection.length == 0
                    ? (safeSelection.location >= span.bodyRange.location && safeSelection.location < NSMaxRange(span.bodyRange))
                    : NSIntersectionRange(safeSelection, span.bodyRange).length > 0
                if caretInside {
                    context.collapsedCallouts.remove(span.range.location)
                    headingChangeRanges.append(NSUnionRange(span.firstLineRange, span.bodyRange))
                }
            }
        }
        recomputeFoldedRanges()
        let newFolded = context.foldedRanges
        if newFolded != oldFolded {
            headingChangeRanges.append(contentsOf: oldFolded)
            headingChangeRanges.append(contentsOf: newFolded)
            if !context.tables.isEmpty { tablesDidChange = true }
            if !context.attachments.isEmpty { attachmentsDidChange = true }
            if !context.noteEmbeds.isEmpty { noteEmbedsDidChange = true }
        }
        if all {
            context.tables = scannedTables(caret: caret, isTyping: isTyping)
            caretIsOnAnAttachment = caretIsInsideAttachmentEmbed(caret)
            context.attachments = scannedAttachments(caret: caret)
            caretIsOnANoteEmbed = caretIsInsideNoteEmbed(caret)
            context.noteEmbeds = scannedNoteEmbeds(caret: caret)
            context.calloutSections = CalloutSections.scan(ns, fences: context.fences)
            context.mathBlocks = DisplayMathBlocks.scan(ns, fences: context.fences)
            tablesDidChange = true
            attachmentsDidChange = true
            noteEmbedsDidChange = true
            return restyleAll()
        }
        var ranges: [NSRange] = edited != nil || isTypingATable ? rescanTables(caret: caret, isTyping: isTyping) : []
        let attachmentCaret = caretIsInsideAttachmentEmbed(caret)
        if edited != nil || isTypingATable || attachmentCaret != caretIsOnAnAttachment || attachmentCaret {
            ranges.append(contentsOf: rescanAttachments(caret: caret))
        }
        caretIsOnAnAttachment = attachmentCaret
        let noteEmbedCaret = caretIsInsideNoteEmbed(caret)
        if edited != nil || isTypingATable || noteEmbedCaret != caretIsOnANoteEmbed || noteEmbedCaret {
            ranges.append(contentsOf: rescanNoteEmbeds(caret: caret))
        }
        caretIsOnANoteEmbed = noteEmbedCaret
        ranges.append(contentsOf: headingChangeRanges)
        // One character more: a line ending typed into a line leaves the rest of it on a new line, with its old look.
        if let edited { ranges.append(NSRange(location: edited.location, length: edited.length + 1)) }
        if !context.hidesMarks, old != new {
            if let old { ranges.append(old) }
            if let new { ranges.append(new) }
        }
        for range in Self.merged(ranges, limit: storage.length) {
            MarkdownStyler.style(storage, in: range, context: context)
        }
    }

    private static func clamped(_ range: NSRange, to length: Int) -> NSRange {
        let location = min(range.location, length)
        return NSRange(location: location, length: min(range.length, length - location))
    }

    /// Overlapping ranges as one, so that a keystroke styles its paragraph once.
    private static func merged(_ ranges: [NSRange], limit: Int) -> [NSRange] {
        var out: [NSRange] = []
        for range in ranges.map({ clamped($0, to: limit) }).sorted(by: { $0.location < $1.location }) {
            if let last = out.last, range.location <= NSMaxRange(last) {
                out[out.count - 1] = NSUnionRange(last, range)
            } else {
                out.append(range)
            }
        }
        return out
    }

    /// Keeps the caret out of zero-width hidden block prefixes, direction marks, collapsed fence lines, and multi-byte
    /// hidden inline delimiters (`**`, `~~`, `<u>`, `<mark...>`, `[[...]]`, `](...)`) whenever `hidesMarks` is active.
    func caretBehindMarker(selection: NSRange, focused: Bool) -> Int? {
        guard focused, context.hidesMarks, selection.length == 0, dirty == nil, selection.location < storage.length else { return nil }
        var start = 0, contentsEnd = 0, end = 0
        ns.getParagraphStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: selection.location, length: 0))
        guard !context.shows(NSRange(location: start, length: end - start)) else { return nil }
        let role = context.fences.role(ofParagraphAt: start)
        let movingLeft = previousCaret.map { $0 > selection.location } ?? false
        if role == .opening {
            if movingLeft, start > 0 { return start - 1 }
            if end < storage.length { return end }
        } else if role == .closing {
            if movingLeft, start > 0 { return start - 1 }
            if end <= storage.length, selection.location < contentsEnd { return min(storage.length, end) }
        }
        var units = [UInt16](repeating: 0, count: contentsEnd - start)
        ns.getCharacters(&units, range: NSRange(location: start, length: contentsEnd - start))
        let mono = context.fences.isMonostyled(at: start)
        let line = MarkdownInline.line(units: units, fence: role, monostyled: mono)
        if line.hasBlockMarker, selection.location < start + line.textStart { return start + line.textStart }
        if let mark = line.directionMark, selection.location == start + mark { return start + mark + 1 }
        let rel = selection.location - start
        for span in line.spans {
            if span.open.length > 0, span.open.location < rel, rel < NSMaxRange(span.open) {
                return start + (movingLeft ? span.open.location : NSMaxRange(span.open))
            }
            if span.close.length > 0, span.close.location < rel, rel < NSMaxRange(span.close) {
                return start + (movingLeft ? span.close.location : NSMaxRange(span.close))
            }
        }
        // Keep the caret out of half-way offsets inside hidden empty pairs (`*‸***`), while allowing the
        // exact inner midpoint (`**‸**`, `<u>‸</u>`, `<mark...>‸</mark>`) so typing immediately after Bold works.
        for em in line.emptyMarks where em.location < rel && rel < NSMaxRange(em) {
            let innerSplit: Int?
            if em.length == 4 {
                innerSplit = em.location + 2
            } else if em.length == 7, units[em.location] == 0x3C { // <u></u>
                innerSplit = em.location + 3
            } else if em.length >= 13, units[em.location] == 0x3C { // <mark...></mark>
                innerSplit = NSMaxRange(em) - 7
            } else {
                innerSplit = nil
            }
            if rel == innerSplit { continue }
            return start + (movingLeft ? em.location : NSMaxRange(em))
        }
        return nil
    }

    /// Fenced code is only text: a line there that looks like a task is not one.
    func isInCode(_ location: Int) -> Bool {
        context.fences.role(ofParagraphAt: location) != .none
    }

    func typingAttributes(at location: Int) -> [NSAttributedString.Key: Any] {
        let length = storage.length
        guard length > 0 else { return MarkdownStyler.typing(scale: context.zoomScale) }
        let at = min(location, length)
        var start = 0, contentsEnd = 0
        ns.getParagraphStart(&start, end: nil, contentsEnd: &contentsEnd, for: NSRange(location: at, length: 0))
        var units = [UInt16](repeating: 0, count: contentsEnd - start)
        ns.getCharacters(&units, range: NSRange(location: start, length: contentsEnd - start))
        let role = context.fences.role(ofParagraphAt: start)
        let mono = context.fences.isMonostyled(at: start)
        let line = MarkdownInline.line(units: units, fence: role, monostyled: mono)
        let headingCollapsed: Bool?
        if case .heading = line.block {
            headingCollapsed = context.foldableHeadingState(at: start)
        } else {
            headingCollapsed = nil
        }
        return MarkdownStyler.typing(
            forParagraph: units,
            role: role,
            monostyled: mono,
            rightToLeft: MarkdownStyler.isRightToLeft(units, line: line, role: role, monostyled: mono, at: start, in: ns),
            shown: !context.hidesMarks,
            headingCollapsed: headingCollapsed,
            scale: context.zoomScale
        )
    }

    // MARK: finding a checkbox or link

    /// Document UTF-16 offset and active inline format at a point in the text container's coordinates,
    /// or nil in margins, folded text, code, or trailing whitespace.
    private func inlineProbe(atContainerPoint point: CGPoint) -> (offset: Int, format: MarkdownEdits.ActiveFormat)? {
        guard let layoutManager, let contentManager = layoutManager.textContentManager else { return nil }
        var found: MarkdownLayoutFragment?
        let docStart = contentManager.documentRange.location
        let first = layoutManager.textViewportLayoutController.viewportRange?.location ?? docStart
        layoutManager.enumerateTextLayoutFragments(from: first, options: []) { fragment in
            if fragment.layoutFragmentFrame.minY > point.y { return false }
            let fragStart = contentManager.offset(from: docStart, to: fragment.rangeInElement.location)
            if fragStart != NSNotFound, context.isFolded(fragStart) { return true }
            if point.y < fragment.layoutFragmentFrame.maxY {
                found = fragment as? MarkdownLayoutFragment
                return false
            }
            return true
        }
        guard let fragment = found else { return nil }
        let start = contentManager.offset(from: docStart, to: fragment.rangeInElement.location)
        guard start != NSNotFound, start >= 0, start < storage.length, !context.isFolded(start), context.fences.allowsInlineFormatting(at: start) else { return nil }
        let local = CGPoint(x: point.x - fragment.layoutFragmentFrame.minX, y: point.y - fragment.layoutFragmentFrame.minY)
        guard let lineFrag = fragment.textLineFragments.first(where: { $0.typographicBounds.contains(local) }) else {
            return nil
        }
        let linePoint = CGPoint(x: local.x - lineFrag.typographicBounds.minX, y: local.y - lineFrag.typographicBounds.minY)
        let charIndex = lineFrag.characterIndex(for: linePoint)
        guard charIndex != NSNotFound,
              charIndex >= lineFrag.characterRange.location,
              charIndex < NSMaxRange(lineFrag.characterRange),
              charIndex <= storage.length - start else {
            return nil
        }
        let docOffset = start + charIndex
        let format = MarkdownEdits.activeFormat(in: storage.string, selection: NSRange(location: docOffset, length: 0), fences: context.fences)
        return (docOffset, format)
    }

    /// Hit-tests rendered link text at a point in the text container's coordinates, returning nil in margins or trailing whitespace.
    func linkMatch(atContainerPoint point: CGPoint) -> MarkdownEdits.LinkMatch? {
        guard let probe = inlineProbe(atContainerPoint: point), let match = probe.format.link,
              probe.offset >= match.wholeRange.location,
              probe.offset < NSMaxRange(match.wholeRange) else {
            return nil
        }
        return match
    }

    /// Hit-tests a rendered tag or footnote reference. These are intentionally not editable links, but they use the
    /// same precise text-layout hit rules.
    func inlineTapMatch(atContainerPoint point: CGPoint) -> MarkdownEdits.InlineTap? {
        guard let probe = inlineProbe(atContainerPoint: point), let match = probe.format.inlineTap,
              probe.offset >= match.wholeRange.location,
              probe.offset < NSMaxRange(match.wholeRange) else {
            return nil
        }
        return match
    }

    /// The foldable callout paragraph whose trailing disclosure chevron is at this point in text-container coordinates.
    func calloutDisclosure(atContainerPoint point: CGPoint) -> Int? {
        guard context.hidesMarks, !context.calloutSections.isEmpty,
              let layoutManager, let contentManager = layoutManager.textContentManager else { return nil }
        var found: MarkdownLayoutFragment?
        let docStart = contentManager.documentRange.location
        let first = layoutManager.textViewportLayoutController.viewportRange?.location ?? docStart
        layoutManager.enumerateTextLayoutFragments(from: first, options: []) { fragment in
            if fragment.layoutFragmentFrame.minY > point.y { return false }
            let fragStart = contentManager.offset(from: docStart, to: fragment.rangeInElement.location)
            if fragStart != NSNotFound, context.isFolded(fragStart) { return true }
            if point.y < fragment.layoutFragmentFrame.maxY {
                found = fragment as? MarkdownLayoutFragment
                return false
            }
            return true
        }
        guard let fragment = found else { return nil }
        let start = contentManager.offset(from: docStart, to: fragment.rangeInElement.location)
        guard start != NSNotFound, start >= 0, start < storage.length, !context.isFolded(start) else { return nil }
        var paragraphStart = 0, contentsEnd = 0
        ns.getParagraphStart(&paragraphStart, end: nil, contentsEnd: &contentsEnd, for: NSRange(location: start, length: 0))
        guard let hit = context.callout(at: paragraphStart, paragraphEnd: contentsEnd), hit.part == .first,
              hit.span.isFoldable else { return nil }
        var units = [UInt16](repeating: 0, count: max(0, contentsEnd - paragraphStart))
        ns.getCharacters(&units, range: NSRange(location: paragraphStart, length: max(0, contentsEnd - paragraphStart)))
        let line = MarkdownInline.line(units: units)
        let rtl = MarkdownStyler.isRightToLeft(units, line: line, role: .none, at: paragraphStart, in: ns)
        let frame = fragment.layoutFragmentFrame
        let container = layoutManager.textContainer
        let padding = container?.lineFragmentPadding ?? 0
        let containerWidth = container?.size.width ?? frame.maxX
        let bandMinX = padding - 4
        let bandMaxX = containerWidth - padding + 4
        let hotWidth = 42 * context.zoomScale
        let inX = rtl ? point.x >= bandMinX && point.x <= bandMinX + hotWidth
                      : point.x <= bandMaxX && point.x >= bandMaxX - hotWidth
        guard inX, point.y >= frame.minY, point.y <= frame.maxY else { return nil }
        return paragraphStart
    }

    /// The foldable heading paragraph whose disclosure chevron is at this point in text-container coordinates.
    func headingDisclosure(atContainerPoint point: CGPoint) -> Int? {
        guard context.hidesMarks, !context.headingSections.isEmpty,
              let layoutManager, let contentManager = layoutManager.textContentManager else { return nil }
        var found: MarkdownLayoutFragment?
        let docStart = contentManager.documentRange.location
        let first = layoutManager.textViewportLayoutController.viewportRange?.location ?? docStart
        layoutManager.enumerateTextLayoutFragments(from: first, options: []) { fragment in
            if fragment.layoutFragmentFrame.minY > point.y { return false }
            let fragStart = contentManager.offset(from: docStart, to: fragment.rangeInElement.location)
            if fragStart != NSNotFound, context.isFolded(fragStart) { return true }
            if point.y < fragment.layoutFragmentFrame.maxY {
                found = fragment as? MarkdownLayoutFragment
                return false
            }
            return true
        }
        guard let fragment = found else { return nil }
        let start = contentManager.offset(from: docStart, to: fragment.rangeInElement.location)
        guard start != NSNotFound, start >= 0, start < storage.length, !context.isFolded(start) else { return nil }
        var contentsEnd = 0
        var paragraphStart = 0
        ns.getParagraphStart(&paragraphStart, end: nil, contentsEnd: &contentsEnd, for: NSRange(location: start, length: 0))
        guard context.foldableHeadingState(at: paragraphStart) != nil else { return nil }
        var units = [UInt16](repeating: 0, count: contentsEnd - paragraphStart)
        ns.getCharacters(&units, range: NSRange(location: paragraphStart, length: contentsEnd - paragraphStart))
        let line = MarkdownInline.line(units: units)
        let rtl = MarkdownStyler.isRightToLeft(units, line: line, role: .none, at: paragraphStart, in: ns)
        let scale = context.zoomScale
        let slotWidth = LivePreviewMetrics.headingDisclosureSlot(scale: scale)
        let slot = fragment.markerSlot(lead: 0, rightToLeft: rtl, scale: scale, slotWidth: slotWidth)
            .offsetBy(dx: fragment.layoutFragmentFrame.minX, dy: fragment.layoutFragmentFrame.minY)
        if point.y >= slot.minY, point.y < slot.maxY {
            let outside: CGFloat = 12, inside: CGFloat = 6
            let from = slot.minX - (rtl ? inside : outside), to = slot.maxX + (rtl ? outside : inside)
            if point.x >= from && point.x <= to { return paragraphStart }
        }
        return nil
    }

    /// The task paragraph whose checkbox is at this point in the text container's coordinates, if any: the drawn one,
    /// or the same place on a line that shows its marks.
    func taskParagraph(atContainerPoint point: CGPoint) -> Int? {
        guard let layoutManager, let contentManager = layoutManager.textContentManager else { return nil }
        // By height alone: a fragment's frame hugs its text, and a checkbox is outside that, so asking the layout
        // manager for the fragment at this point finds none. A tap is always in what is laid out on screen.
        var found: MarkdownLayoutFragment?
        let docStart = contentManager.documentRange.location
        let first = layoutManager.textViewportLayoutController.viewportRange?.location ?? docStart
        layoutManager.enumerateTextLayoutFragments(from: first, options: []) { fragment in
            if fragment.layoutFragmentFrame.minY > point.y { return false }
            let fragStart = contentManager.offset(from: docStart, to: fragment.rangeInElement.location)
            if fragStart != NSNotFound, context.isFolded(fragStart) { return true }
            if point.y < fragment.layoutFragmentFrame.maxY {
                found = fragment as? MarkdownLayoutFragment
                return false
            }
            return true
        }
        guard let fragment = found else { return nil }
        let start = contentManager.offset(from: docStart, to: fragment.rangeInElement.location)
        guard start != NSNotFound, start >= 0, start < storage.length, !context.isFolded(start), context.fences.role(ofParagraphAt: start) == .none else { return nil }
        var contentsEnd = 0
        var paragraphStart = 0
        ns.getParagraphStart(&paragraphStart, end: nil, contentsEnd: &contentsEnd, for: NSRange(location: start, length: 0))
        var units = [UInt16](repeating: 0, count: contentsEnd - paragraphStart)
        ns.getCharacters(&units, range: NSRange(location: paragraphStart, length: contentsEnd - paragraphStart))
        let line = MarkdownInline.line(units: units)
        guard case let .task(_, level, _) = line.block else { return nil }
        let rtl = MarkdownStyler.isRightToLeft(units, line: line, role: .none, at: paragraphStart, in: ns)
        let scale = context.zoomScale
        let lead = CGFloat(level) * LivePreviewMetrics.levelIndent(scale: scale)
        let slot = fragment.markerSlot(lead: lead, rightToLeft: rtl, scale: scale)
            .offsetBy(dx: fragment.layoutFragmentFrame.minX, dy: fragment.layoutFragmentFrame.minY)
        // On the first line, and a little over the slot on each side. Further out is a margin: a press there starts a
        // selection, and on a nested item it is the line's own indent.
        guard point.y >= slot.minY, point.y < slot.maxY else { return nil }
        let outside: CGFloat = 12, inside: CGFloat = 4
        let from = slot.minX - (rtl ? inside : outside), to = slot.maxX + (rtl ? outside : inside)
        return point.x >= from && point.x <= to ? paragraphStart : nil
    }

    /// Exact checkbox circle frame in text-container coordinates and its current `done` state, for press & tick micro-animations.
    func checkboxCircleRect(forParagraphAt location: Int) -> (rect: CGRect, done: Bool)? {
        guard let layoutManager, let contentManager = layoutManager.textContentManager else { return nil }
        guard location >= 0, location <= storage.length, context.fences.role(ofParagraphAt: location) == .none else { return nil }
        var paragraphStart = 0
        var contentsEnd = 0
        ns.getParagraphStart(&paragraphStart, end: nil, contentsEnd: &contentsEnd, for: NSRange(location: min(location, storage.length), length: 0))
        guard !context.isFolded(paragraphStart) else { return nil }
        var units = [UInt16](repeating: 0, count: contentsEnd - paragraphStart)
        ns.getCharacters(&units, range: NSRange(location: paragraphStart, length: contentsEnd - paragraphStart))
        let line = MarkdownInline.line(units: units)
        guard case let .task(done, level, _) = line.block else { return nil }
        guard let docLoc = contentManager.location(contentManager.documentRange.location, offsetBy: paragraphStart),
              let fragment = layoutManager.textLayoutFragment(for: docLoc) as? MarkdownLayoutFragment else { return nil }
        let rtl = MarkdownStyler.isRightToLeft(units, line: line, role: .none, at: paragraphStart, in: ns)
        let scale = context.zoomScale
        let lead = CGFloat(level) * LivePreviewMetrics.levelIndent(scale: scale)
        let slot = fragment.markerSlot(lead: lead, rightToLeft: rtl, scale: scale)
            .offsetBy(dx: fragment.layoutFragmentFrame.minX, dy: fragment.layoutFragmentFrame.minY)
        let size = ceil(PlatformFont.preferredFont(forTextStyle: .body).pointSize * scale * 1.05)
        let inset = size / 2 + 6 * scale
        let center = CGPoint(x: rtl ? slot.minX + inset : slot.maxX - inset, y: slot.midY)
        let circle = CGRect(x: center.x - size / 2, y: center.y - size / 2, width: size, height: size)
        return (circle, done)
    }
}

// MARK: - Apple Notes Checkbox Press & Stroke-Draw Micro-Animation

#if os(iOS)
typealias CheckboxHostBaseView = UIView
#else
typealias CheckboxHostBaseView = NSView
#endif

/// Transient, non-interactive vector overlay rendered over a task's checkbox circle during press-down and tick/untick.
/// Driven at native ProMotion frame rate via `CADisplayLink` without mutating `NSTextStorage` or invalidating TextKit 2 fragments.
@MainActor
final class CheckboxOverlayView: CheckboxHostBaseView {
    enum Mode {
        case pressed(done: Bool)
        case checking
        case unchecking
    }

    private let circleSize: CGFloat
    private let backdropColor: PlatformColor
    private var mode: Mode
    private var startTime: CFTimeInterval = 0
    private var progress: CGFloat = 0
    private var displayLink: CADisplayLink?

    @MainActor
    private final class LinkProxy: NSObject {
        weak var owner: CheckboxOverlayView?
        init(_ owner: CheckboxOverlayView) { self.owner = owner }
        @objc func tick(_ link: CADisplayLink) {
            owner?.step()
        }
    }

    init(circleRectInView: CGRect, backdropColor: PlatformColor, mode: Mode) {
        self.circleSize = circleRectInView.width
        self.backdropColor = backdropColor
        self.mode = mode
        super.init(frame: circleRectInView.insetBy(dx: -5, dy: -5))
        #if os(iOS)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        isOpaque = false
        #else
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        #endif

        switch mode {
        case .pressed:
            break
        case .checking, .unchecking:
            #if os(iOS)
            startAnimation()
            #endif
        }
    }

    isolated deinit {
        displayLink?.invalidate()
        displayLink = nil
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("made in code") }

    #if os(iOS)
    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil { stopDisplayLink() }
    }
    #else
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { stopDisplayLink() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil, displayLink == nil {
            switch mode {
            case .pressed:
                break
            case .checking, .unchecking:
                startAnimation()
            }
        }
    }
    #endif

    func transitionToToggle(nowDone: Bool) {
        stopDisplayLink()
        mode = nowDone ? .checking : .unchecking
        startAnimation()
    }

    func dismissImmediately() {
        stopDisplayLink()
        removeFromSuperview()
    }

    private var duration: CFTimeInterval {
        switch mode {
        case .pressed: 0
        case .checking: 0.24
        case .unchecking: 0.15
        }
    }

    private func startAnimation() {
        startTime = CACurrentMediaTime()
        progress = 0
        let proxy = LinkProxy(self)
        #if os(iOS)
        let link = CADisplayLink(target: proxy, selector: #selector(LinkProxy.tick(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
        setNeedsDisplay()
        #else
        let link = self.displayLink(target: proxy, selector: #selector(LinkProxy.tick(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
        needsDisplay = true
        #endif
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
    }

    private func step() {
        guard duration > 0 else { return }
        let elapsed = CACurrentMediaTime() - startTime
        if elapsed >= duration {
            stopDisplayLink()
            removeFromSuperview()
            return
        }
        progress = CGFloat(min(max(elapsed / duration, 0), 1))
        #if os(iOS)
        setNeedsDisplay()
        #else
        needsDisplay = true
        #endif
    }

    override func draw(_ rect: CGRect) {
        #if os(iOS)
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        #else
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        #endif

        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        let maskSize = circleSize + 4
        ctx.setFillColor(backdropColor.cgColor)
        ctx.fillEllipse(in: CGRect(x: center.x - maskSize / 2, y: center.y - maskSize / 2, width: maskSize, height: maskSize))

        switch mode {
        case let .pressed(done):
            let s = circleSize * 0.94
            let circle = CGRect(x: center.x - s / 2, y: center.y - s / 2, width: s, height: s)
            if done {
                ctx.setFillColor(PlatformColor.bnAccent.withAlphaComponent(0.78).cgColor)
                ctx.fillEllipse(in: circle)
                drawCheckmark(in: ctx, center: center, size: s, fraction: 1.0)
            } else {
                ctx.setFillColor(PlatformColor.bnAccent.withAlphaComponent(0.24).cgColor)
                ctx.fillEllipse(in: circle)
                ctx.setStrokeColor(PlatformColor.bnAccent.withAlphaComponent(0.92).cgColor)
                ctx.setLineWidth(1.35)
                ctx.strokeEllipse(in: circle.insetBy(dx: 0.65, dy: 0.65))
            }

        case .checking:
            let p = progress
            let scale: CGFloat
            if p < 0.44 {
                let u = p / 0.44
                let eased = 1 - pow(1 - u, 3)
                scale = 0.88 + 0.18 * eased
            } else {
                let u = (p - 0.44) / 0.56
                let eased = 1 - pow(1 - u, 2)
                scale = 1.06 - 0.06 * eased
            }
            let s = circleSize * scale
            let circle = CGRect(x: center.x - s / 2, y: center.y - s / 2, width: s, height: s)
            let fillAlpha = min(1, 0.36 + 0.64 * (p / 0.28))
            ctx.setFillColor(PlatformColor.bnAccent.withAlphaComponent(fillAlpha).cgColor)
            ctx.fillEllipse(in: circle)

            if p > 0.15 {
                let rawStroke = min(max((p - 0.15) / 0.85, 0), 1)
                let drawFraction = 1 - pow(1 - rawStroke, 2.6)
                drawCheckmark(in: ctx, center: center, size: s, fraction: drawFraction)
            }

        case .unchecking:
            let p = progress
            let baseCircle = CGRect(x: center.x - circleSize / 2, y: center.y - circleSize / 2, width: circleSize, height: circleSize)
            ctx.setStrokeColor(PlatformColor.bnSecondary.cgColor)
            ctx.setLineWidth(1.2)
            ctx.strokeEllipse(in: baseCircle.insetBy(dx: 0.6, dy: 0.6))

            let fade = pow(1 - p, 2)
            let shrink = circleSize * (1 - 0.16 * p)
            let shrinkingCircle = CGRect(x: center.x - shrink / 2, y: center.y - shrink / 2, width: shrink, height: shrink)
            ctx.setFillColor(PlatformColor.bnAccent.withAlphaComponent(fade).cgColor)
            ctx.fillEllipse(in: shrinkingCircle)
        }
    }

    private func drawCheckmark(in ctx: CGContext, center: CGPoint, size: CGFloat, fraction: CGFloat) {
        guard size > 0, fraction > 0.001 else { return }
        let p0 = CGPoint(x: center.x - size * 0.24, y: center.y + size * 0.02)
        let p1 = CGPoint(x: center.x - size * 0.06, y: center.y + size * 0.20)
        let p2 = CGPoint(x: center.x + size * 0.26, y: center.y - size * 0.20)
        let seg1Len = hypot(p1.x - p0.x, p1.y - p0.y)
        let seg2Len = hypot(p2.x - p1.x, p2.y - p1.y)
        let totalLen = seg1Len + seg2Len
        guard totalLen > 0 else { return }
        let split = seg1Len / totalLen

        ctx.setStrokeColor(PlatformColor.white.cgColor)
        ctx.setLineWidth(max(1.5, size * 0.11))
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.move(to: p0)

        if fraction <= split {
            let t = fraction / split
            ctx.addLine(to: CGPoint(x: p0.x + (p1.x - p0.x) * t, y: p0.y + (p1.y - p0.y) * t))
        } else {
            ctx.addLine(to: p1)
            let t = min(1, (fraction - split) / (1 - split))
            ctx.addLine(to: CGPoint(x: p1.x + (p2.x - p1.x) * t, y: p1.y + (p2.y - p1.y) * t))
        }
        ctx.strokePath()
    }
}
