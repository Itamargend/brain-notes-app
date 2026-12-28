import BrainNotesKit
import Foundation
import CoreGraphics

#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// Resolved content for one note transclusion card. This is presentation data only; the source line in the editor and
/// the target note's bytes are never rewritten.
struct NoteEmbedCardContent: Sendable, Equatable {
    var path: String
    var title: String
    var body: String
    var isSection: Bool
}

enum NoteEmbedCardState: Sendable, Equatable {
    case loading
    case missing
    case circular
    case ready(NoteEmbedCardContent)
}

private func noteEmbedRawTarget(_ embed: NoteEmbed) -> String {
    embed.target + (embed.anchor.map { "#" + $0 } ?? "")
}

private func noteEmbedTitle(_ path: String) -> String {
    var name = path.split(separator: "/", omittingEmptySubsequences: false).last.map(String.init) ?? path
    if name.lowercased().hasSuffix(".md") { name.removeLast(3) }
    return name
}


/// Reader text for a card: markup is presentation only here, so headings lose `#`, emphasis loses its marks,
/// footnotes/math keep their visible content, and empty scaffolding lines collapse. The stored Markdown is untouched.
private func noteEmbedPresentation(_ markdown: String) -> String {
    var out: [String] = []
    var inFence = false
    for raw in NoteText.lines(markdown) {
        var line = raw.trimmingCharacters(in: .whitespaces)
        if line.hasPrefix("```") || line.hasPrefix("~~~") {
            inFence.toggle()
            continue
        }
        if line.isEmpty {
            if !inFence, out.last != "" { out.append("") }
            continue
        }
        if !inFence {
            while line.first == ">" { line = String(line.dropFirst()).trimmingCharacters(in: .whitespaces) }
            var hashes = 0
            for ch in line {
                if ch == "#" { hashes += 1 } else { break }
            }
            if (1...6).contains(hashes), line.dropFirst(hashes).first == " " {
                line = String(line.dropFirst(hashes + 1))
            }
        }
        let plain = inFence ? line : MarkdownInline.plainText(line).trimmingCharacters(in: .whitespaces)
        if !plain.isEmpty { out.append(plain) }
        if out.joined(separator: "\n").count > 2_200 { break }
    }
    while out.last == "" { out.removeLast() }
    var text = out.joined(separator: "\n")
    if text.count > 2_200 { text = String(text.prefix(2_200)) + "…" }
    return text
}

/// Cache of transcluded note text. Nested transclusions are expanded to a depth of three; a visited-path
/// stack cuts self- and mutual recursion before it can grow without bound.
@MainActor
final class NoteEmbedContentCache {
    private struct Entry {
        var token: Int
        var state: NoteEmbedCardState
    }

    private var entries: [String: Entry] = [:]
    private var nextLoadToken = 0
    var onUpdate: (() -> Void)?

    func state(for embed: NoteEmbed, sourceNotePath: String?, store: NoteStore?) -> NoteEmbedCardState {
        guard let store, let target = resolve(embed, from: sourceNotePath, store: store) else { return .missing }
        let key = cacheKey(embed: embed, target: target, source: sourceNotePath)
        if let entry = entries[key] {
            return entry.state
        }
        nextLoadToken += 1
        let token = nextLoadToken
        entries[key] = Entry(token: token, state: .loading)
        let work = Task.detached {
            Self.loadState(store: store, target: target, embed: embed)
        }
        Task { @MainActor [weak self] in
            let state = await work.value
            guard let self else { return }
            guard self.entries[key]?.token == token else { return }
            self.entries[key] = Entry(token: token, state: state)
            self.onUpdate?()
        }
        return .loading
    }

    func invalidate() {
        entries.removeAll()
        nextLoadToken += 1
    }

    private func cacheKey(embed: NoteEmbed, target: String, source: String?) -> String {
        "\(source ?? "")::\(target)::\(noteEmbedRawTarget(embed).lowercased())"
    }

    private func resolve(_ embed: NoteEmbed, from source: String?, store: NoteStore) -> String? {
        NoteEmbedMarkdown.resolve(embed, from: source, paths: store.journal.activeLocalPaths())
    }

    nonisolated private static func loadState(store: NoteStore, target: String, embed: NoteEmbed) -> NoteEmbedCardState {
        guard let raw = try? store.read(target) else { return .missing }
        let paths = store.journal.activeLocalPaths()
        let body = NoteEmbedMarkdown.expandedContent(
            of: raw,
            embed: embed,
            rootPath: target,
            read: { path in
                do { return try store.read(path) } catch { return nil }
            },
            resolve: { nested, from in NoteEmbedMarkdown.resolve(nested, from: from, paths: paths) },
            visited: [target.lowercased()]
        )
        return .ready(NoteEmbedCardContent(path: target, title: noteEmbedTitle(target), body: noteEmbedPresentation(body), isSection: embed.anchor != nil))
    }
}

/// Native note-transclusion cards laid out over their hidden Markdown source lines, parallel to the attachment overlay.
@MainActor
final class NoteEmbedOverlay {
    private weak var textView: EditorTextView?
    private weak var preview: LivePreview?
    private let cache = NoteEmbedContentCache()
    var store: NoteStore? {
        didSet {
            cache.invalidate()
            noteEmbedsChanged()
        }
    }
    var sourceNotePath: String? {
        didSet {
            cache.invalidate()
            noteEmbedsChanged()
        }
    }
    var openNote: ((String) -> Void)?
    private var cards: [NoteEmbedBlockView] = []
    private var states: [String: NoteEmbedCardState] = [:]
    private var isLayingOut = false
    private var knownTextWidth: CGFloat = 0

    private var textWidth: CGFloat {
        guard let container = textView?.noteContainer else { return 320 }
        let width = container.size.width - 2 * container.lineFragmentPadding
        return width > 1 && width < 100_000 ? width : 320
    }

    init(textView: EditorTextView, preview: LivePreview, store: NoteStore?, sourceNotePath: String?, openNote: @escaping (String) -> Void) {
        self.textView = textView
        self.preview = preview
        self.store = store
        self.sourceNotePath = sourceNotePath
        self.openNote = openNote
        cache.onUpdate = { [weak self] in
            self?.noteEmbedsChanged()
        }
        let initialScale = preview.context.zoomScale
        preview.noteEmbedHeight = { [weak self] embed, _ in
            guard let self, let preview = self.preview else { return MarkdownStyler.estimatedNoteEmbedHeight(scale: initialScale) }
            let state = self.states[noteEmbedRawTarget(embed)] ?? .loading
            return Self.height(for: state, width: self.textWidth, scale: preview.context.zoomScale)
        }
    }

    func noteEmbedsChanged() {
        updateCards()
        layoutNoteEmbeds()
    }

    func externalContentChanged() {
        cache.invalidate()
        updateCards()
        layoutNoteEmbeds()
    }

    func fontsChanged() {
        preview?.refreshNoteEmbedHeights()
        updateCards()
        layoutNoteEmbeds()
    }

    private func updateCards() {
        guard let textView, let preview else { return }
        let embeds = preview.context.noteEmbeds
        while cards.count < embeds.count {
            let card = NoteEmbedBlockView()
            card.isHidden = true
            card.onOpen = { [weak self] path in self?.openNote?(path) }
            #if os(iOS)
            textView.addSubview(card)
            #else
            textView.addSubview(card, positioned: .above, relativeTo: nil)
            #endif
            cards.append(card)
        }
        while cards.count > embeds.count {
            cards.removeLast().removeFromSuperview()
        }
        states.removeAll()
        for (index, card) in cards.enumerated() {
            let embed = embeds[index].embed
            let state = cache.state(for: embed, sourceNotePath: sourceNotePath, store: store)
            states[noteEmbedRawTarget(embed)] = state
            let scale = preview.context.zoomScale
            card.render(NoteEmbedBlockState(embed: embed, state: state, scale: scale))
        }
        preview.refreshNoteEmbedHeights()
    }

    func layoutNoteEmbeds() {
        guard !isLayingOut, let view = textView, let manager = view.textLayoutManager, let content = manager.textContentManager else { return }
        let spans = preview?.context.noteEmbeds ?? []
        guard !spans.isEmpty, view.bounds.width > 0 else {
            for card in cards { card.isHidden = true }
            return
        }
        isLayingOut = true
        defer { isLayingOut = false }
        let width = textWidth
        if abs(width - knownTextWidth) > 0.5 {
            knownTextWidth = width
            DispatchQueue.main.async { [weak self] in
                guard let self, let view = self.textView, !view.isNoteComposing else { return }
                self.preview?.refreshNoteEmbedHeights()
                self.layoutNoteEmbeds()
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
        for index in spans.indices where index < cards.count {
            let span = spans[index]
            let card = cards[index]
            if preview?.isFolded(location: span.range.location) == true {
                card.isHidden = true
                continue
            }
            let isNear = span.range.location < visible.upperBound && NSMaxRange(span.range) > visible.lowerBound
            guard isNear, let location = content.location(start, offsetBy: span.range.location) else {
                card.isHidden = true
                continue
            }
            var fragment: CGRect?
            manager.enumerateTextLayoutFragments(from: location, options: [.ensuresLayout]) { found in
                fragment = found.layoutFragmentFrame
                return false
            }
            guard let fragment else { continue }
            card.isHidden = false
            card.frame = CGRect(
                x: view.textLeftEdge,
                y: view.textTopEdge + fragment.minY,
                width: width,
                height: max(40, fragment.height - 7)
            )
            #if os(macOS)
            card.needsDisplay = true
            #endif
        }
    }

    /// Height estimation mirrors the card layout closely enough for TextKit; the actual labels clip inside it.
    static func height(for state: NoteEmbedCardState, width: CGFloat, scale: CGFloat) -> CGFloat {
        switch state {
        case .loading, .missing, .circular:
            return ceil(86 * scale + 20)
        case let .ready(content):
            let font = PlatformFont.systemFont(ofSize: PlatformFont.preferredFont(forTextStyle: .body).pointSize * scale * 0.82)
            let textWidth = max(40, width - 36 * scale)
            let rect = (content.body as NSString).boundingRect(
                with: CGSize(width: textWidth, height: 260 * scale),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: font],
                context: nil
            )
            let bodyHeight = min(ceil(rect.height), 150 * scale)
            return ceil(38 * scale + bodyHeight + 28 * scale)
        }
    }
}
