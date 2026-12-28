import BrainNotesKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers

#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Exportable paginated PDF wrapper for `ShareLink` on iOS/iPadOS and macOS.
struct PDFNoteDocument: Transferable {
    var title: String
    var content: String

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .pdf) { doc in
            await MainActor.run {
                NotePDFExporter.pdfData(markdown: doc.content, title: doc.title)
            }
        }
        .suggestedFileName { doc in
            PathPolicy.fileName(fromFirstLine: doc.title) + ".pdf"
        }
    }
}

/// Renders Brain Notes Markdown (headings, inline styling, highlights, checklists, code blocks, GFM pipe tables,
/// and per-paragraph LTR/RTL Hebrew text) to paginated PDF and native system print dialogs — 100% offline.
@MainActor
enum NotePDFExporter {

    // MARK: - Paginated PDF generation

    static func pdfData(markdown: String, title: String) -> Data {
        #if os(macOS)
        let printInfo = makeMacPrintInfo()
        let view = makeMacPrintTextView(markdown: markdown, printInfo: printInfo)
        let data = NSMutableData()
        let op = NSPrintOperation.pdfOperation(with: view, inside: view.bounds, to: data, printInfo: printInfo)
        op.showsPrintPanel = false
        op.showsProgressPanel = false
        op.run()
        return data as Data
        #else
        let html = renderHTML(markdown: markdown, title: title)
        let formatter = UIMarkupTextPrintFormatter(markupText: html)
        let renderer = UIPrintPageRenderer()
        renderer.addPrintFormatter(formatter, startingAtPageAt: 0)
        let paperRect = CGRect(x: 0, y: 0, width: 612, height: 792)
        let printableRect = paperRect.insetBy(dx: 48, dy: 54)
        renderer.setValue(NSValue(cgRect: paperRect), forKey: "paperRect")
        renderer.setValue(NSValue(cgRect: printableRect), forKey: "printableRect")
        renderer.prepare(forDrawingPages: NSRange(location: 0, length: max(1, renderer.numberOfPages)))
        let pdf = UIGraphicsPDFRenderer(bounds: paperRect)
        return pdf.pdfData { ctx in
            let pageCount = max(1, renderer.numberOfPages)
            for page in 0..<pageCount {
                ctx.beginPage()
                renderer.drawPage(at: page, in: ctx.pdfContextBounds)
            }
        }
        #endif
    }

    // MARK: - Native Print & Export actions

    static func printNote(markdown: String, title: String) {
        #if os(macOS)
        let printInfo = makeMacPrintInfo()
        let view = makeMacPrintTextView(markdown: markdown, printInfo: printInfo)
        let op = NSPrintOperation(view: view, printInfo: printInfo)
        op.jobTitle = title
        op.showsPrintPanel = true
        op.showsProgressPanel = true
        if let window = NSApp.keyWindow {
            op.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
        } else {
            op.run()
        }
        #else
        let controller = UIPrintInteractionController.shared
        let info = UIPrintInfo(dictionary: nil)
        info.outputType = .general
        info.jobName = title
        controller.printInfo = info
        let html = renderHTML(markdown: markdown, title: title)
        controller.printFormatter = UIMarkupTextPrintFormatter(markupText: html)
        controller.present(animated: true)
        #endif
    }

    #if os(macOS)
    static func exportPDF(markdown: String, title: String) {
        let data = pdfData(markdown: markdown, title: title)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = PathPolicy.fileName(fromFirstLine: title) + ".pdf"
        panel.canCreateDirectories = true
        let writeToURL: (URL) -> Void = { url in
            try? data.write(to: url, options: .atomic)
        }
        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window) { response in
                if response == .OK, let url = panel.url {
                    writeToURL(url)
                }
            }
        } else if panel.runModal() == .OK, let url = panel.url {
            writeToURL(url)
        }
    }
    #endif

    // MARK: - Pure HTML renderer (offline, strictly HTML-escaped, LTR + RTL Hebrew + GFM tables)

    nonisolated static func renderHTML(markdown: String, title: String) -> String {
        let (_, body) = NoteText.split(markdown)
        let pieces = TableDocument(parsing: body).pieces
        var htmlParts: [String] = []
        htmlParts.append("""
        <!doctype html>
        <html>
        <head>
        <meta charset="utf-8">
        <title>\(escapeHTML(title))</title>
        <style>
          body { font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Helvetica Neue", sans-serif; font-size: 12pt; line-height: 1.5; color: #111111; margin: 0; }
          h1 { font-size: 21pt; font-weight: 700; margin: 0 0 10pt 0; line-height: 1.25; }
          h2 { font-size: 16pt; font-weight: 700; margin: 14pt 0 6pt 0; line-height: 1.3; }
          h3, h4, h5, h6 { font-size: 13pt; font-weight: 600; margin: 12pt 0 4pt 0; line-height: 1.35; }
          p { margin: 0 0 7pt 0; }
          .list-item { margin: 2pt 0; }
          .done { color: #666666; text-decoration: line-through; }
          blockquote { margin: 8pt 0; padding: 4pt 12pt; border-inline-start: 3pt solid #CCCCCC; color: #444444; }
          pre { font-family: ui-monospace, Menlo, monospace; font-size: 10pt; background: #F4F4F6; padding: 9pt 11pt; border-radius: 6pt; white-space: pre-wrap; word-wrap: break-word; margin: 8pt 0; }
          code { font-family: ui-monospace, Menlo, monospace; font-size: 10.5pt; background: #F0F0F4; padding: 1pt 3pt; border-radius: 3pt; }
          hr { border: none; border-top: 1pt solid #D4D4D8; margin: 12pt 0; }
          table { width: 100%; border-collapse: collapse; margin: 10pt 0; font-size: 10.5pt; }
          th, td { border: 0.75pt solid #C8C8CE; padding: 6pt 8pt; vertical-align: top; }
          th { background: #F2F2F7; font-weight: 600; }
          a { color: #0066CC; text-decoration: underline; }
          mark { padding: 0 2pt; border-radius: 2pt; }
          .tag { color: #0057B8; background: #EAF1FB; padding: 0 2pt; border-radius: 3pt; }
          .math { font-family: "Times New Roman", STIXGeneral, serif; color: #0057B8; }
          sup { font-size: 8pt; color: #0057B8; }
        </style>
        </head>
        <body>
        """)

        for piece in pieces {
            switch piece {
            case let .table(table):
                htmlParts.append(renderTableHTML(table))
            case let .text(chunk):
                htmlParts.append(renderTextChunkHTML(chunk))
            }
        }

        htmlParts.append("</body></html>")
        return htmlParts.joined(separator: "\n")
    }

    private nonisolated static func renderTableHTML(_ table: MarkdownTable) -> String {
        let rtl = tableIsRightToLeft(table)
        var out = "<table dir=\"\(rtl ? "rtl" : "ltr")\">"
        let rows = table.gridRowCount
        let cols = table.gridColumnCount
        for r in 0..<rows {
            if r == 0 { out += "<thead>" }
            if r == 1 { out += "<tbody>" }
            out += "<tr>"
            let tag = r == 0 ? "th" : "td"
            for c in 0..<cols {
                let raw = table.gridText(row: r, column: c)
                let align = htmlAlignment(table.gridAlignment(column: c), rtl: rtl)
                out += "<\(tag) style=\"text-align:\(align);\" dir=\"auto\">\(renderInlineHTML(raw))</\(tag)>"
            }
            out += "</tr>"
            if r == 0 { out += "</thead>" }
        }
        if rows > 1 { out += "</tbody>" }
        out += "</table>"
        return out
    }

    private nonisolated static func renderTextChunkHTML(_ chunk: String) -> String {
        let lines = NoteText.lines(chunk)
        var out: [String] = []
        var fenceChar: Character?
        var fenceCount = 0
        var codeBuffer: [String] = []

        func flushCode() {
            guard !codeBuffer.isEmpty else { return }
            out.append("<pre dir=\"ltr\">\(escapeHTML(codeBuffer.joined(separator: "\n")))</pre>")
            codeBuffer.removeAll(keepingCapacity: true)
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let openChar = fenceChar {
                let count = trimmed.prefix(while: { $0 == openChar }).count
                if count >= fenceCount, trimmed.dropFirst(count).trimmingCharacters(in: .whitespaces).isEmpty {
                    flushCode()
                    fenceChar = nil
                    fenceCount = 0
                } else {
                    codeBuffer.append(line)
                }
                continue
            }
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                let ch = trimmed.first!
                let count = trimmed.prefix(while: { $0 == ch }).count
                if count >= 3 {
                    fenceChar = ch
                    fenceCount = count
                    continue
                }
            }
            if trimmed.isEmpty {
                continue
            }
            let parsed = MarkdownInline.line(line)
            let ns = line as NSString
            let contentStart = min(parsed.textStart, ns.length)
            let contentText = ns.substring(from: contentStart)
            let dir = NoteText.isRightToLeft(contentText) ? "rtl" : "ltr"

            switch parsed.block {
            case let .heading(level):
                let clamped = min(max(level, 1), 6)
                out.append("<h\(clamped) dir=\"\(dir)\">\(renderInlineHTML(line, from: contentStart, parsed: parsed))</h\(clamped)>")
            case .rule:
                out.append("<hr>")
            case let .bullet(level):
                let pad = level * 18
                out.append("<p class=\"list-item\" dir=\"\(dir)\" style=\"padding-inline-start:\(pad)pt;\">&bull;&nbsp;\(renderInlineHTML(line, from: contentStart, parsed: parsed))</p>")
            case let .task(done, level, _):
                let pad = level * 18
                let box = done ? "&#9745;" : "&#9744;"
                let inner = renderInlineHTML(line, from: contentStart, parsed: parsed)
                let bodyHTML = done ? "<span class=\"done\">\(inner)</span>" : inner
                out.append("<p class=\"list-item\" dir=\"\(dir)\" style=\"padding-inline-start:\(pad)pt;\">\(box)&nbsp;\(bodyHTML)</p>")
            case let .numbered(markerRange, level):
                let pad = level * 18
                let marker = NSMaxRange(markerRange) <= ns.length ? ns.substring(with: markerRange).trimmingCharacters(in: .whitespaces) : "1."
                out.append("<p class=\"list-item\" dir=\"\(dir)\" style=\"padding-inline-start:\(pad)pt;\">\(escapeHTML(marker))&nbsp;\(renderInlineHTML(line, from: contentStart, parsed: parsed))</p>")
            case .quote:
                out.append("<blockquote dir=\"\(dir)\">\(renderInlineHTML(line, from: contentStart, parsed: parsed))</blockquote>")
            case .plain, .fence, .code:
                out.append("<p dir=\"\(dir)\">\(renderInlineHTML(line, from: 0, parsed: parsed))</p>")
            }
        }
        flushCode()
        return out.joined(separator: "\n")
    }

    private nonisolated static func renderInlineHTML(_ raw: String) -> String {
        let parsed = MarkdownInline.line(raw)
        return renderInlineHTML(raw, from: 0, parsed: parsed)
    }

    private nonisolated static func renderInlineHTML(_ line: String, from startOffset: Int, parsed: MarkdownInline.Line) -> String {
        let ns = line as NSString
        guard startOffset < ns.length else { return "" }
        // Render non-overlapping top-level spans cleanly in order.
        let sortedSpans = parsed.spans
            .filter { $0.whole.location >= startOffset && NSMaxRange($0.whole) <= ns.length }
            .sorted { a, b in
                if a.whole.location != b.whole.location { return a.whole.location < b.whole.location }
                return a.whole.length > b.whole.length
            }
        var out = ""
        var cursor = startOffset
        for span in sortedSpans {
            guard span.whole.location >= cursor else { continue }
            if span.whole.location > cursor {
                out += escapeHTML(ns.substring(with: NSRange(location: cursor, length: span.whole.location - cursor)))
            }
            let content = NSMaxRange(span.content) <= ns.length ? ns.substring(with: span.content) : ""
            switch span.kind {
            case .bold:
                out += "<strong>\(escapeHTML(content))</strong>"
            case .italic:
                out += "<em>\(escapeHTML(content))</em>"
            case .underline:
                out += "<u>\(escapeHTML(content))</u>"
            case .strikethrough:
                out += "<s>\(escapeHTML(content))</s>"
            case .code:
                out += "<code>\(escapeHTML(content))</code>"
            case let .highlight(color):
                out += "<mark style=\"background:\(cssHighlight(color));\">\(escapeHTML(content))</mark>"
            case .wikiLink:
                out += "<span style=\"color:#0066CC;\">\(escapeHTML(content))</span>"
            case let .link(url):
                if let safe = PathPolicy.safeExternalURL(url) {
                    out += "<a href=\"\(escapeHTML(safe.absoluteString))\">\(escapeHTML(content))</a>"
                } else {
                    out += escapeHTML(content)
                }
            case .bareURL:
                if let safe = PathPolicy.safeExternalURL(content) {
                    out += "<a href=\"\(escapeHTML(safe.absoluteString))\">\(escapeHTML(content))</a>"
                } else {
                    out += escapeHTML(content)
                }
            case .tag:
                out += "<span class=\"tag\">\(escapeHTML(content))</span>"
            case .math:
                out += "<span class=\"math\">\(escapeHTML(content))</span>"
            case .footnoteReference:
                out += "<sup class=\"footnote-ref\">\(escapeHTML(content))</sup>"
            case .footnoteDefinition:
                out += "<sup class=\"footnote-def\">\(escapeHTML(content))</sup>:"
            }
            cursor = NSMaxRange(span.whole)
        }
        if cursor < ns.length {
            out += escapeHTML(ns.substring(from: cursor))
        }
        return out
    }

    private nonisolated static func cssHighlight(_ color: HighlightColor) -> String {
        switch color {
        case .mint: "rgba(46, 217, 194, 0.30)"
        case .purple: "rgba(184, 102, 245, 0.28)"
        case .pink: "rgba(250, 82, 158, 0.28)"
        case .orange: "rgba(255, 148, 41, 0.30)"
        case .amber: "rgba(245, 199, 51, 0.34)"
        }
    }

    private nonisolated static func htmlAlignment(_ alignment: MarkdownTable.Alignment, rtl: Bool) -> String {
        switch alignment {
        case .left: "left"
        case .center: "center"
        case .right: "right"
        case .none: rtl ? "right" : "left"
        }
    }

    private nonisolated static func tableIsRightToLeft(_ table: MarkdownTable) -> Bool {
        for r in 0..<table.gridRowCount {
            for c in 0..<table.gridColumnCount {
                let text = table.gridText(row: r, column: c)
                if NoteText.isRightToLeft(text) { return true }
                if text.unicodeScalars.contains(where: \.properties.isAlphabetic) { return false }
            }
        }
        return false
    }

    nonisolated static func escapeHTML(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        for ch in text {
            switch ch {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&#39;"
            default: out.append(ch)
            }
        }
        return out
    }

    // MARK: - macOS native NSAttributedString + NSTextTable print builder

    #if os(macOS)
    private static func makeMacPrintInfo() -> NSPrintInfo {
        let info = (NSPrintInfo.shared.copy() as? NSPrintInfo) ?? NSPrintInfo()
        info.topMargin = 54
        info.bottomMargin = 54
        info.leftMargin = 54
        info.rightMargin = 54
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isHorizontallyCentered = false
        info.isVerticallyCentered = false
        return info
    }

    private static func makeMacPrintTextView(markdown: String, printInfo: NSPrintInfo) -> NSTextView {
        let printableWidth = max(320, printInfo.paperSize.width - printInfo.leftMargin - printInfo.rightMargin)
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: printableWidth, height: 100))
        textView.isEditable = false
        textView.isSelectable = false
        textView.drawsBackground = true
        textView.backgroundColor = .white
        textView.textContainerInset = .zero
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: printableWidth, height: .greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false

        let attributed = buildMacAttributedDocument(markdown: markdown)
        textView.textStorage?.setAttributedString(attributed)
        if let container = textView.textContainer, let layout = textView.layoutManager {
            layout.ensureLayout(for: container)
            let used = layout.usedRect(for: container)
            textView.frame = NSRect(x: 0, y: 0, width: printableWidth, height: max(used.height + 24, 100))
        }
        return textView
    }

    static func buildMacAttributedDocument(markdown: String) -> NSAttributedString {
        let (_, body) = NoteText.split(markdown)
        let pieces = TableDocument(parsing: body).pieces
        let out = NSMutableAttributedString()

        for piece in pieces {
            switch piece {
            case let .table(table):
                out.append(buildMacTable(table))
            case let .text(chunk):
                appendMacTextChunk(chunk, to: out)
            }
        }
        return out
    }

    private static func buildMacTable(_ table: MarkdownTable) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let rows = table.gridRowCount
        let cols = table.gridColumnCount
        guard rows > 0, cols > 0 else { return out }

        let rtl = tableIsRightToLeft(table)
        let textTable = NSTextTable()
        textTable.numberOfColumns = cols
        textTable.collapsesBorders = true
        textTable.hidesEmptyCells = false
        textTable.layoutAlgorithm = .automaticLayoutAlgorithm

        let borderColor = NSColor(white: 0.78, alpha: 1)
        let headerBg = NSColor(white: 0.94, alpha: 1)

        for r in 0..<rows {
            for visualCol in 0..<cols {
                let logicalCol = rtl ? (cols - 1 - visualCol) : visualCol
                let block = NSTextTableBlock(table: textTable, startingRow: r, rowSpan: 1, startingColumn: visualCol, columnSpan: 1)
                block.setWidth(0.5, type: .absoluteValueType, for: .border)
                block.setBorderColor(borderColor)
                block.setWidth(6, type: .absoluteValueType, for: .padding, edge: .minX)
                block.setWidth(6, type: .absoluteValueType, for: .padding, edge: .maxX)
                block.setWidth(5, type: .absoluteValueType, for: .padding, edge: .minY)
                block.setWidth(5, type: .absoluteValueType, for: .padding, edge: .maxY)
                if r == 0 { block.backgroundColor = headerBg }

                let raw = table.gridText(row: r, column: logicalCol)
                let cellRTL = NoteText.isRightToLeft(raw) || (raw.isEmpty && rtl)
                let style = NSMutableParagraphStyle()
                style.textBlocks = [block]
                style.baseWritingDirection = cellRTL ? .rightToLeft : .leftToRight
                style.alignment = macAlignment(table.gridAlignment(column: logicalCol), rtl: cellRTL)
                style.lineSpacing = 2

                let baseFont = r == 0
                    ? NSFont.systemFont(ofSize: 10.5, weight: .semibold)
                    : NSFont.systemFont(ofSize: 10.5, weight: .regular)
                let cellText = buildMacInline(raw, from: 0, parsed: MarkdownInline.line(raw), baseFont: baseFont, baseColor: NSColor(white: 0.1, alpha: 1), paragraphStyle: style)
                cellText.append(NSAttributedString(string: "\n", attributes: [.font: baseFont, .paragraphStyle: style]))
                out.append(cellText)
            }
        }
        let spacerStyle = NSMutableParagraphStyle()
        spacerStyle.paragraphSpacing = 6
        out.append(NSAttributedString(string: "\n", attributes: [.font: NSFont.systemFont(ofSize: 6), .paragraphStyle: spacerStyle]))
        return out
    }

    private static func appendMacTextChunk(_ chunk: String, to out: NSMutableAttributedString) {
        let lines = NoteText.lines(chunk)
        var fenceChar: Character?
        var fenceCount = 0
        var codeBuffer: [String] = []
        let ink = NSColor(white: 0.08, alpha: 1)
        let secondaryInk = NSColor(white: 0.35, alpha: 1)

        func flushCode() {
            guard !codeBuffer.isEmpty else { return }
            let style = NSMutableParagraphStyle()
            style.baseWritingDirection = .leftToRight
            style.firstLineHeadIndent = 10
            style.headIndent = 10
            style.paragraphSpacing = 8
            style.lineSpacing = 2
            let font = NSFont.monospacedSystemFont(ofSize: 10, weight: .regular)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: ink,
                .backgroundColor: NSColor(white: 0.95, alpha: 1),
                .paragraphStyle: style,
            ]
            out.append(NSAttributedString(string: codeBuffer.joined(separator: "\n") + "\n", attributes: attrs))
            codeBuffer.removeAll(keepingCapacity: true)
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let openChar = fenceChar {
                let count = trimmed.prefix(while: { $0 == openChar }).count
                if count >= fenceCount, trimmed.dropFirst(count).trimmingCharacters(in: .whitespaces).isEmpty {
                    flushCode()
                    fenceChar = nil
                    fenceCount = 0
                } else {
                    codeBuffer.append(line)
                }
                continue
            }
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                let ch = trimmed.first!
                let count = trimmed.prefix(while: { $0 == ch }).count
                if count >= 3 {
                    fenceChar = ch
                    fenceCount = count
                    continue
                }
            }
            if trimmed.isEmpty {
                continue
            }

            let parsed = MarkdownInline.line(line)
            let ns = line as NSString
            let contentStart = min(parsed.textStart, ns.length)
            let contentText = ns.substring(from: contentStart)
            let rtl = NoteText.isRightToLeft(contentText)

            let style = NSMutableParagraphStyle()
            style.baseWritingDirection = rtl ? .rightToLeft : .leftToRight
            style.alignment = .natural
            style.lineSpacing = 3

            switch parsed.block {
            case let .heading(level):
                let fontSize: CGFloat = level == 1 ? 21 : (level == 2 ? 16 : 13.5)
                let font = NSFont.systemFont(ofSize: fontSize, weight: .bold)
                style.paragraphSpacingBefore = level == 1 ? 0 : 10
                style.paragraphSpacing = level == 1 ? 8 : 5
                let run = buildMacInline(line, from: contentStart, parsed: parsed, baseFont: font, baseColor: ink, paragraphStyle: style)
                run.append(NSAttributedString(string: "\n", attributes: [.font: font, .paragraphStyle: style]))
                out.append(run)
            case .rule:
                style.paragraphSpacing = 8
                out.append(NSAttributedString(string: "────────────────────────────\n", attributes: [
                    .font: NSFont.systemFont(ofSize: 10),
                    .foregroundColor: NSColor(white: 0.75, alpha: 1),
                    .paragraphStyle: style,
                ]))
            case let .bullet(level):
                let indent = CGFloat(level) * 18 + 14
                style.firstLineHeadIndent = CGFloat(level) * 18
                style.headIndent = indent
                style.paragraphSpacing = 3
                let font = NSFont.systemFont(ofSize: 11.5, weight: .regular)
                let row = NSMutableAttributedString(string: "• ", attributes: [.font: font, .foregroundColor: secondaryInk, .paragraphStyle: style])
                row.append(buildMacInline(line, from: contentStart, parsed: parsed, baseFont: font, baseColor: ink, paragraphStyle: style))
                row.append(NSAttributedString(string: "\n", attributes: [.font: font, .paragraphStyle: style]))
                out.append(row)
            case let .task(done, level, _):
                let indent = CGFloat(level) * 18 + 16
                style.firstLineHeadIndent = CGFloat(level) * 18
                style.headIndent = indent
                style.paragraphSpacing = 3
                let font = NSFont.systemFont(ofSize: 11.5, weight: .regular)
                let row = NSMutableAttributedString(string: done ? "☑ " : "☐ ", attributes: [.font: font, .foregroundColor: done ? secondaryInk : ink, .paragraphStyle: style])
                let inner = buildMacInline(line, from: contentStart, parsed: parsed, baseFont: font, baseColor: done ? secondaryInk : ink, paragraphStyle: style)
                if done {
                    inner.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: NSRange(location: 0, length: inner.length))
                }
                row.append(inner)
                row.append(NSAttributedString(string: "\n", attributes: [.font: font, .paragraphStyle: style]))
                out.append(row)
            case let .numbered(markerRange, level):
                let indent = CGFloat(level) * 18 + 18
                style.firstLineHeadIndent = CGFloat(level) * 18
                style.headIndent = indent
                style.paragraphSpacing = 3
                let font = NSFont.systemFont(ofSize: 11.5, weight: .regular)
                let marker = NSMaxRange(markerRange) <= ns.length ? ns.substring(with: markerRange).trimmingCharacters(in: .whitespaces) : "1."
                let row = NSMutableAttributedString(string: marker + " ", attributes: [.font: font, .foregroundColor: secondaryInk, .paragraphStyle: style])
                row.append(buildMacInline(line, from: contentStart, parsed: parsed, baseFont: font, baseColor: ink, paragraphStyle: style))
                row.append(NSAttributedString(string: "\n", attributes: [.font: font, .paragraphStyle: style]))
                out.append(row)
            case .quote:
                style.firstLineHeadIndent = 14
                style.headIndent = 14
                style.paragraphSpacing = 6
                let font = NSFont.systemFont(ofSize: 11.5, weight: .regular)
                let row = NSMutableAttributedString(string: "│ ", attributes: [.font: font, .foregroundColor: NSColor(white: 0.7, alpha: 1), .paragraphStyle: style])
                row.append(buildMacInline(line, from: contentStart, parsed: parsed, baseFont: font, baseColor: secondaryInk, paragraphStyle: style))
                row.append(NSAttributedString(string: "\n", attributes: [.font: font, .paragraphStyle: style]))
                out.append(row)
            case .plain, .fence, .code:
                style.paragraphSpacing = 6
                let font = NSFont.systemFont(ofSize: 11.5, weight: .regular)
                let row = buildMacInline(line, from: 0, parsed: parsed, baseFont: font, baseColor: ink, paragraphStyle: style)
                row.append(NSAttributedString(string: "\n", attributes: [.font: font, .paragraphStyle: style]))
                out.append(row)
            }
        }
        flushCode()
    }

    private static func buildMacInline(
        _ line: String,
        from startOffset: Int,
        parsed: MarkdownInline.Line,
        baseFont: NSFont,
        baseColor: NSColor,
        paragraphStyle: NSParagraphStyle
    ) -> NSMutableAttributedString {
        let ns = line as NSString
        let baseAttrs: [NSAttributedString.Key: Any] = [
            .font: baseFont,
            .foregroundColor: baseColor,
            .paragraphStyle: paragraphStyle,
        ]
        let out = NSMutableAttributedString()
        guard startOffset < ns.length else { return out }

        let sortedSpans = parsed.spans
            .filter { $0.whole.location >= startOffset && NSMaxRange($0.whole) <= ns.length }
            .sorted { a, b in
                if a.whole.location != b.whole.location { return a.whole.location < b.whole.location }
                return a.whole.length > b.whole.length
            }

        var cursor = startOffset
        for span in sortedSpans {
            guard span.whole.location >= cursor else { continue }
            if span.whole.location > cursor {
                out.append(NSAttributedString(string: ns.substring(with: NSRange(location: cursor, length: span.whole.location - cursor)), attributes: baseAttrs))
            }
            let content = NSMaxRange(span.content) <= ns.length ? ns.substring(with: span.content) : ""
            var visibleContent = content
            var attrs = baseAttrs
            switch span.kind {
            case .bold:
                attrs[.font] = NSFontManager.shared.convert(baseFont, toHaveTrait: .boldFontMask)
            case .italic:
                attrs[.font] = NSFontManager.shared.convert(baseFont, toHaveTrait: .italicFontMask)
            case .underline:
                attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
            case .strikethrough:
                attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            case .code:
                attrs[.font] = NSFont.monospacedSystemFont(ofSize: max(9.5, baseFont.pointSize - 1), weight: .regular)
                attrs[.backgroundColor] = NSColor(white: 0.93, alpha: 1)
            case let .highlight(color):
                attrs[.backgroundColor] = macHighlightColor(color)
            case .wikiLink:
                attrs[.foregroundColor] = NSColor(red: 0.0, green: 0.40, blue: 0.80, alpha: 1)
            case let .link(url):
                attrs[.foregroundColor] = NSColor(red: 0.0, green: 0.40, blue: 0.80, alpha: 1)
                attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
                if let safe = PathPolicy.safeExternalURL(url) {
                    attrs[.link] = safe
                }
            case .bareURL:
                attrs[.foregroundColor] = NSColor(red: 0.0, green: 0.40, blue: 0.80, alpha: 1)
                attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
                if let safe = PathPolicy.safeExternalURL(content) {
                    attrs[.link] = safe
                }
            case .tag:
                attrs[.foregroundColor] = NSColor(red: 0.0, green: 0.34, blue: 0.72, alpha: 1)
                attrs[.backgroundColor] = NSColor(red: 0.90, green: 0.94, blue: 1.0, alpha: 1)
            case .math:
                attrs[.font] = NSFont(name: "Times New Roman", size: baseFont.pointSize) ?? baseFont
                attrs[.foregroundColor] = NSColor(red: 0.0, green: 0.34, blue: 0.72, alpha: 1)
            case .footnoteReference:
                attrs[.font] = NSFont.systemFont(ofSize: max(8.0, baseFont.pointSize * 0.72), weight: .regular)
                attrs[.foregroundColor] = NSColor(red: 0.0, green: 0.34, blue: 0.72, alpha: 1)
                attrs[.baselineOffset] = NSNumber(value: Double(baseFont.pointSize * 0.34))
            case .footnoteDefinition:
                attrs[.font] = NSFont.systemFont(ofSize: max(8.0, baseFont.pointSize * 0.72), weight: .regular)
                attrs[.foregroundColor] = NSColor(red: 0.0, green: 0.34, blue: 0.72, alpha: 1)
                attrs[.baselineOffset] = NSNumber(value: Double(baseFont.pointSize * 0.30))
                visibleContent = content + ":"
            }
            out.append(NSAttributedString(string: visibleContent, attributes: attrs))
            cursor = NSMaxRange(span.whole)
        }
        if cursor < ns.length {
            out.append(NSAttributedString(string: ns.substring(from: cursor), attributes: baseAttrs))
        }
        return out
    }

    private static func macHighlightColor(_ color: HighlightColor) -> NSColor {
        switch color {
        case .mint: NSColor(red: 0.18, green: 0.85, blue: 0.76, alpha: 0.30)
        case .purple: NSColor(red: 0.72, green: 0.40, blue: 0.96, alpha: 0.28)
        case .pink: NSColor(red: 0.98, green: 0.32, blue: 0.62, alpha: 0.28)
        case .orange: NSColor(red: 1.00, green: 0.58, blue: 0.16, alpha: 0.30)
        case .amber: NSColor(red: 0.96, green: 0.78, blue: 0.20, alpha: 0.34)
        }
    }

    private static func macAlignment(_ alignment: MarkdownTable.Alignment, rtl: Bool) -> NSTextAlignment {
        switch alignment {
        case .left: .left
        case .center: .center
        case .right: .right
        case .none: rtl ? .right : .left
        }
    }
    #endif
}
