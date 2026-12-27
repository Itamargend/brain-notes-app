import BrainNotesKit
import Foundation

#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// Sizes of one visual attachment block. The hidden Markdown line reserves exactly `height`; the native view inside it
/// uses the same numbers, so scrolling text and media can never drift apart.
enum AttachmentBlockMetrics {
    static let marginAbove: CGFloat = 8
    static let marginBelow: CGFloat = 14
    static let caption: CGFloat = 26
    static let cornerRadius: CGFloat = 12

    static func height(for embed: AttachmentEmbed, media: AttachmentMediaState, width: CGFloat, scale: CGFloat) -> CGFloat {
        let width = max(160, width)
        let mediaHeight: CGFloat
        switch media {
        case .loading, .missing, .unsupported:
            return ceil(64 * scale + marginAbove + marginBelow)
        case let .image(image):
            let aspect = image.pixelSize.height / max(1, image.pixelSize.width)
            let naturalWidth = max(1, image.pixelSize.width)
            let wantedWidth = embed.width.map { min(CGFloat($0) * scale, width) } ?? min(width, naturalWidth)
            let uncapped = wantedWidth * aspect
            mediaHeight = min(uncapped, 430 * scale)
        case let .svg(svg):
            let aspect = svg.pixelSize.height / max(1, svg.pixelSize.width)
            let naturalWidth = max(1, svg.pixelSize.width)
            let wantedWidth = embed.width.map { min(CGFloat($0) * scale, width) } ?? min(width, naturalWidth)
            mediaHeight = min(wantedWidth * aspect, 430 * scale)
        case let .pdf(pdf):
            let aspect = pdf.firstPageSize.height / max(1, pdf.firstPageSize.width)
            let wantedWidth = embed.width.map { min(CGFloat($0) * scale, width) } ?? width
            let uncapped = wantedWidth * aspect
            mediaHeight = min(max(180 * scale, uncapped), 500 * scale)
        }
        return ceil(mediaHeight + caption + marginAbove + marginBelow)
    }

    static func mediaRect(in bounds: CGRect, embed: AttachmentEmbed, media: AttachmentMediaState, scale: CGFloat) -> CGRect {
        let captionY = bounds.maxY - marginBelow - caption
        let area = CGRect(x: 0, y: marginAbove, width: bounds.width, height: max(0, captionY - marginAbove))
        let aspect: CGFloat?
        switch media {
        case let .image(image): aspect = image.pixelSize.width / max(1, image.pixelSize.height)
        case let .svg(svg): aspect = svg.pixelSize.width / max(1, svg.pixelSize.height)
        case let .pdf(pdf): aspect = pdf.firstPageSize.width / max(1, pdf.firstPageSize.height)
        default: aspect = nil
        }
        guard let aspect, aspect > 0, area.height > 0 else { return area }
        var width = min(area.width, area.height * aspect)
        if let explicit = embed.width { width = min(width, CGFloat(explicit) * scale, area.width) }
        let height = min(area.height, width / aspect)
        return CGRect(x: area.midX - width / 2, y: area.minY, width: width, height: height)
    }
}

/// Everything an attachment block view needs for one render pass.
struct AttachmentBlockState {
    var embed: AttachmentEmbed
    var target: String
    var path: String?
    var media: AttachmentMediaState
    var width: CGFloat
    var scale: CGFloat

    var title: String {
        Self.lastSegment(path ?? embed.target)
    }

    private static func lastSegment(_ path: String) -> String {
        path.split(separator: "/", omittingEmptySubsequences: false).last.map(String.init) ?? path
    }

    var subtitle: String {
        switch media {
        case .loading: String(localized: "Loading…")
        case .missing: String(localized: "Attachment not found")
        case .unsupported: String(localized: "This file cannot be shown")
        case let .image(image):
            String(localized: "\(Int(image.pixelSize.width)) × \(Int(image.pixelSize.height))")
        case let .svg(svg):
            String(localized: "\(Int(svg.pixelSize.width)) × \(Int(svg.pixelSize.height))")
        case let .pdf(pdf):
            pdf.pageCount == 1 ? String(localized: "1 page") : String(localized: "\(pdf.pageCount) pages")
        }
    }

    var accessibilityLabel: String {
        switch embed.kind {
        case .image, .svg: String(localized: "Image attachment \(title)")
        case .pdf: String(localized: "PDF attachment \(title)")
        }
    }
}

/// Keeps native image/PDF blocks in step with standalone embeds in the text. This is deliberately the same architecture
/// as tables: bytes stay plain Markdown, one hidden paragraph reserves room, and a native subview scrolls with the note.
@MainActor
final class AttachmentOverlay: NSObject {
    private(set) weak var textView: EditorTextView?
    let preview: LivePreview
    var store: NoteStore?
    var sourceNotePath: String? {
        didSet { resolvedTargets.removeAll() }
    }
    var openAttachment: ((String) -> Void)?

    private(set) var blocks: [AttachmentBlockView] = []
    private let cache = AttachmentMediaCache()
    private var resolvedTargets: [String: String?] = [:]
    private var isLayingOut = false
    private var knownTextWidth: CGFloat = 0

    var spans: [MarkdownStyler.AttachmentSpan] { preview.context.attachments }

    init(textView: EditorTextView, preview: LivePreview, store: NoteStore?, sourceNotePath: String?, openAttachment: ((String) -> Void)?) {
        self.textView = textView
        self.preview = preview
        self.store = store
        self.sourceNotePath = sourceNotePath
        self.openAttachment = openAttachment
        super.init()
        preview.attachmentHeight = { [weak self] embed, _ in
            guard let self else { return MarkdownStyler.estimatedAttachmentHeight(embed) }
            return self.height(for: embed)
        }
        cache.onChange = { [weak self] in
            Task { @MainActor [weak self] in
                self?.mediaChanged()
            }
        }
    }

    private var textWidth: CGFloat {
        guard let container = textView?.noteContainer else { return 320 }
        let width = container.size.width - 2 * container.lineFragmentPadding
        return width > 1 && width < 100_000 ? width : 320
    }

    private func resolvedPath(for target: String) -> String? {
        if let cached = resolvedTargets[target] { return cached }
        guard let store else {
            resolvedTargets[target] = nil
            return nil
        }
        let path = AttachmentMarkdown.resolveAttachment(target, from: sourceNotePath, paths: store.journal.activeLocalPaths())
        resolvedTargets[target] = path
        return path
    }

    private func media(for embed: AttachmentEmbed) -> AttachmentMediaCache.Snapshot {
        guard let store, let path = resolvedPath(for: embed.target) else {
            return AttachmentMediaCache.Snapshot(state: .missing, path: nil)
        }
        return cache.snapshot(for: path, kind: embed.kind, store: store)
    }

    private func height(for embed: AttachmentEmbed) -> CGFloat {
        let snapshot = media(for: embed)
        return AttachmentBlockMetrics.height(for: embed, media: snapshot.state, width: textWidth, scale: preview.context.zoomScale)
    }

    private func state(for span: MarkdownStyler.AttachmentSpan) -> AttachmentBlockState {
        let snapshot = media(for: span.embed)
        return AttachmentBlockState(
            embed: span.embed,
            target: span.embed.target,
            path: snapshot.path,
            media: snapshot.state,
            width: textWidth,
            scale: preview.context.zoomScale
        )
    }

    /// The note's text changed, or was loaded. Call after `LivePreview` has seen it.
    func attachmentsChanged() {
        let count = spans.count
        while blocks.count > count { blocks.removeLast().removeFromSuperview() }
        while blocks.count < count {
            guard let view = textView else { return }
            let block = AttachmentBlockView()
            block.onOpen = { [weak self] path in
                self?.openAttachment?(path)
            }
            view.addAttachmentBlockView(block)
            blocks.append(block)
        }
        layoutAttachments()
        textView?.gridsNeedLayout()
    }

    /// New bytes or dimensions are known. Only attributes change; no character of the note is touched.
    func mediaChanged() {
        preview.refreshAttachmentHeights()
        layoutAttachments()
        textView?.gridsNeedLayout()
    }

    /// External sync may have changed either the bytes or which path a bare Obsidian target resolves to.
    func externalContentChanged() {
        resolvedTargets.removeAll()
        guard let store else { return }
        cache.refresh(store: store)
        mediaChanged()
    }

    /// Fonts and editor zoom changed: media blocks are measured again.
    func fontsChanged() {
        preview.refreshAttachmentHeights()
        layoutAttachments()
        textView?.gridsNeedLayout()
    }

    /// Puts each block over its embed's hidden paragraph. Like the table grids, far-away blocks wait until they come near.
    func layoutAttachments() {
        guard !isLayingOut, let view = textView, let manager = view.textLayoutManager, let content = manager.textContentManager else { return }
        guard !spans.isEmpty, view.bounds.width > 0 else {
            for block in blocks { block.isHidden = true }
            return
        }
        isLayingOut = true
        defer { isLayingOut = false }
        let width = textWidth
        if abs(width - knownTextWidth) > 0.5 {
            knownTextWidth = width
            DispatchQueue.main.async { [weak self] in
                guard let self, let view = self.textView, !view.isNoteComposing else { return }
                self.preview.refreshAttachmentHeights()
                self.layoutAttachments()
                view.gridsNeedLayout()
            }
        }
        let start = content.documentRange.location
        var visible = 0..<20_000
        if let viewport = manager.textViewportLayoutController.viewportRange {
            let from = content.offset(from: start, to: viewport.location)
            let to = content.offset(from: start, to: viewport.endLocation)
            if from != NSNotFound, to != NSNotFound, from >= 0, to >= from {
                visible = max(0, from - 2_000)..<(min(Int.max - 2_000, to) + 2_000)
            }
        }
        for index in spans.indices where index < blocks.count {
            let span = spans[index]
            let block = blocks[index]
            if preview.isFolded(location: span.range.location) {
                block.isHidden = true
                continue
            }
            let isNear = span.range.location < visible.upperBound && NSMaxRange(span.range) > visible.lowerBound
            guard isNear, let location = content.location(start, offsetBy: span.range.location) else {
                block.isHidden = true
                continue
            }
            var fragment: CGRect?
            manager.enumerateTextLayoutFragments(from: location, options: [.ensuresLayout]) { found in
                fragment = found.layoutFragmentFrame
                return false
            }
            guard let fragment else { continue }
            let state = state(for: span)
            block.isHidden = false
            block.frame = CGRect(
                x: view.textLeftEdge,
                y: view.textTopEdge + fragment.minY,
                width: width,
                height: max(1, span.height)
            )
            block.render(state)
        }
    }
}

#if os(iOS)
extension EditorTextView {
    func addAttachmentBlockView(_ block: AttachmentBlockView) { addSubview(block) }
}
#else
extension EditorTextView {
    func addAttachmentBlockView(_ block: AttachmentBlockView) { addSubview(block, positioned: .above, relativeTo: nil) }
}
#endif
