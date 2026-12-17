import BrainNotesKit
import SwiftUI

/// Pure, fast, Hebrew + English fuzzy matcher and ranker for the In-App Quick Switcher (`⌘O`).
enum QuickSwitcherMatcher {
    private static let maxQueryCharacters = 200
    private static let maxQueryTokens = 16
    private static let hebrewProclitics: Set<Unicode.Scalar> = ["ו", "ה", "ב", "כ", "ל", "מ", "ש"]

    private static func normalize(_ text: String) -> String {
        NoteText.foldForSearch(text).lowercased()
    }

    /// Returns the token itself followed by up to two Hebrew prefix-stripped stems (`ו ה ב כ ל מ ש`)
    /// so queries like `"הרעיונות"` or `"ברעיונות"` match notes titled `"רעיונות חדשים"`.
    private static func tokenVariants(_ token: String) -> [String] {
        var variants = [token]
        let scalars = Array(token.unicodeScalars)
        guard scalars.count > 2,
              scalars.allSatisfy({ (0x05D0...0x05EA).contains($0.value) }) else {
            return variants
        }
        var rest = scalars[...]
        for _ in 0..<2 {
            guard let first = rest.first, hebrewProclitics.contains(first), rest.count > 2 else { break }
            rest = rest.dropFirst()
            var view = String.UnicodeScalarView()
            view.append(contentsOf: rest)
            variants.append(String(view))
        }
        return variants
    }

    /// Ranks `notes` against `query` (returns most recently edited notes when `query` is empty).
    static func rank(query: String, notes: [IndexedNote], limit: Int = 40) -> [IndexedNote] {
        let visible = notes.filter { PathPolicy.isVisible($0.path) && !FolderPlaceholder.isPlaceholder($0.path) }
        let bounded = String(query.prefix(maxQueryCharacters))
        let trimmed = bounded.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return Array(visible.prefix(limit))
        }
        let tokens = Array(
            normalize(trimmed)
                .split(whereSeparator: { $0.isWhitespace })
                .map(String.init)
                .filter { !$0.isEmpty }
                .prefix(maxQueryTokens)
        )
        guard !tokens.isEmpty else {
            return Array(visible.prefix(limit))
        }

        struct Scored {
            let note: IndexedNote
            let score: Int
        }

        let joinedQuery = tokens.joined(separator: " ")
        let tokenVariantLists = tokens.map(tokenVariants)
        var scored: [Scored] = []
        scored.reserveCapacity(min(visible.count, limit * 2))

        for note in visible {
            let foldedTitle = normalize(note.title)
            let foldedPath = normalize(note.path)
            if let score = matchScore(tokenVariants: tokenVariantLists, joinedQuery: joinedQuery, title: foldedTitle, path: foldedPath) {
                scored.append(Scored(note: note, score: score))
            }
        }

        scored.sort { a, b in
            if a.score != b.score { return a.score > b.score }
            switch (a.note.modified, b.note.modified) {
            case let (da?, db?) where da != db:
                return da > db
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            default:
                if a.note.title.count != b.note.title.count {
                    return a.note.title.count < b.note.title.count
                }
                return a.note.path.localizedStandardCompare(b.note.path) == .orderedAscending
            }
        }

        return scored.prefix(limit).map(\.note)
    }

    private static func matchScore(tokenVariants: [[String]], joinedQuery: String, title: String, path: String) -> Int? {
        var total = 0
        if title == joinedQuery {
            total += 10_000
        } else if title.hasPrefix(joinedQuery) {
            total += 6_000
        }

        for variants in tokenVariants {
            var bestForToken: Int?
            for (index, token) in variants.enumerated() {
                let penalty = index == 0 ? 0 : 60
                let raw: Int?
                if title == token {
                    raw = 2_000
                } else if title.hasPrefix(token) {
                    raw = 1_200
                } else if title.contains(token) {
                    raw = 800
                } else if path.contains(token) {
                    raw = 500
                } else if let gapBonus = subsequenceScore(needle: token, haystack: title) {
                    raw = 300 + gapBonus
                } else if let gapBonus = subsequenceScore(needle: token, haystack: path) {
                    raw = 150 + gapBonus
                } else {
                    raw = nil
                }
                if let raw {
                    let adjusted = max(1, raw - penalty)
                    bestForToken = max(bestForToken ?? 0, adjusted)
                    if index == 0 { break }
                }
            }
            guard let best = bestForToken else { return nil }
            total += best
        }
        return total
    }

    /// Ordered fuzzy subsequence match (e.g., `"bnprd"` -> `"brain notes prd"`). Returns nil when not a subsequence.
    private static func subsequenceScore(needle: String, haystack: String) -> Int? {
        guard !needle.isEmpty, needle.count <= haystack.count else { return nil }
        var nIdx = needle.startIndex
        var hIdx = haystack.startIndex
        var consecutive = 0
        var bestConsecutive = 0
        var lastMatched = false
        while nIdx < needle.endIndex && hIdx < haystack.endIndex {
            if needle[nIdx] == haystack[hIdx] {
                consecutive = lastMatched ? (consecutive + 1) : 1
                bestConsecutive = max(bestConsecutive, consecutive)
                lastMatched = true
                nIdx = needle.index(after: nIdx)
            } else {
                lastMatched = false
            }
            hIdx = haystack.index(after: hIdx)
        }
        guard nIdx == needle.endIndex else { return nil }
        return min(120, bestConsecutive * 20)
    }
}

/// Instant Quick Switcher (`⌘O` on Mac & hardware keyboards; `••• → Quick Open…` on iPhone).
struct QuickSwitcherView: View {
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    @Environment(\.dismiss) private var dismiss

    @State private var query = ""
    @State private var allNotes: [IndexedNote] = []
    @State private var results: [IndexedNote] = []
    @State private var selectedIndex = 0
    @State private var isLoading = true
    @FocusState private var searchFieldFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            searchHeader
            Divider().opacity(0.6)
            resultsList
            #if os(macOS)
            Divider().opacity(0.6)
            footerHints
            #endif
        }
        #if os(macOS)
        .frame(width: 540, height: 390)
        #endif
        .onKeyPress(.downArrow) {
            moveSelection(by: 1)
            return .handled
        }
        .onKeyPress(.upArrow) {
            moveSelection(by: -1)
            return .handled
        }
        .onKeyPress(.return) {
            openSelected()
            return .handled
        }
        .onKeyPress(.escape) {
            dismiss()
            return .handled
        }
        .task {
            await loadNotes()
            searchFieldFocused = true
        }
        .onChange(of: query) { _, newQuery in
            Task { await updateResults(for: newQuery) }
        }
        .accessibilityIdentifier("quickSwitcher.view")
    }

    private var searchHeader: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.body.weight(.medium))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)

            TextField(String(localized: "Jump to any note…"), text: $query)
                .textFieldStyle(.plain)
                .font(.body)
                .focused($searchFieldFocused)
                .onSubmit { openSelected() }
                .accessibilityIdentifier("quickSwitcher.field")

            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "Clear search"))
            }

            #if os(macOS)
            Text("⌘O")
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Color.secondary.opacity(0.3)))
            #else
            Button("Cancel") {
                dismiss()
            }
            .font(.subheadline)
            .accessibilityIdentifier("quickSwitcher.cancel")
            #endif
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private var resultsList: some View {
        if isLoading {
            VStack {
                Spacer()
                ProgressView()
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if results.isEmpty {
            ContentUnavailableView(
                query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? String(localized: "No notes yet")
                    : String(localized: "No matching notes"),
                systemImage: "doc.text.magnifyingglass"
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(Array(results.enumerated()), id: \.element.path) { index, note in
                            Button {
                                openNote(note.path)
                            } label: {
                                row(for: note, isSelected: index == selectedIndex)
                            }
                            .buttonStyle(.plain)
                            .id(note.path)
                            .accessibilityIdentifier("quickSwitcher.row.\(note.path)")
                        }
                    }
                    .padding(.vertical, 6)
                    .padding(.horizontal, 8)
                }
                .onChange(of: selectedIndex) { _, newIndex in
                    if results.indices.contains(newIndex) {
                        proxy.scrollTo(results[newIndex].path, anchor: .center)
                    }
                }
            }
        }
    }

    private func row(for note: IndexedNote, isSelected: Bool) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    if note.isPinned {
                        Image(systemName: "pin.fill")
                            .font(.caption2)
                            .foregroundStyle(.tint)
                            .accessibilityHidden(true)
                    }
                    Text(note.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
                Text(note.folder.isEmpty ? note.path : note.folder + "/")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if let modified = note.modified {
                Text(modified, format: .relative(presentation: .named))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.16) : Color.clear)
        )
        .contentShape(Rectangle())
    }

    #if os(macOS)
    private var footerHints: some View {
        HStack {
            Text(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                 ? String(localized: "Recent notes")
                 : String(localized: "\(results.count) matches"))
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Text("↑↓  ·  ↵  ·  Esc")
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }
    #endif

    private func loadNotes() async {
        defer { isLoading = false }
        guard app.canPresentQuickSwitcher, let store = app.session?.store else {
            allNotes = []
            results = []
            dismiss()
            return
        }
        let fetched = await store.index.notes(inFolder: nil)
        guard app.canPresentQuickSwitcher else {
            allNotes = []
            results = []
            dismiss()
            return
        }
        allNotes = fetched
        results = QuickSwitcherMatcher.rank(query: query, notes: fetched)
        selectedIndex = 0
    }

    private func updateResults(for rawQuery: String) async {
        guard app.canPresentQuickSwitcher else {
            results = []
            dismiss()
            return
        }
        var ranked = QuickSwitcherMatcher.rank(query: rawQuery, notes: allNotes)
        let bounded = String(rawQuery.prefix(200))
        let trimmed = bounded.trimmingCharacters(in: .whitespacesAndNewlines)
        // Fall back to full-text FTS5 body matches when title/path matching finds fewer than 10 results.
        if !trimmed.isEmpty, ranked.count < 10, let store = app.session?.store {
            let hits = await store.index.search(trimmed, limit: 20)
            guard rawQuery == query, app.canPresentQuickSwitcher else { return }
            let existing = Set(ranked.map(\.path))
            let byPath = Dictionary(allNotes.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
            for hit in hits where !existing.contains(hit.path) {
                if let indexed = byPath[hit.path],
                   PathPolicy.isVisible(indexed.path),
                   !FolderPlaceholder.isPlaceholder(indexed.path) {
                    ranked.append(indexed)
                }
            }
        }
        guard rawQuery == query, app.canPresentQuickSwitcher else { return }
        results = ranked
        selectedIndex = 0
    }

    private func moveSelection(by delta: Int) {
        guard !results.isEmpty else { return }
        let next = selectedIndex + delta
        if next < 0 {
            selectedIndex = results.count - 1
        } else if next >= results.count {
            selectedIndex = 0
        } else {
            selectedIndex = next
        }
    }

    private func openSelected() {
        guard results.indices.contains(selectedIndex) else { return }
        openNote(results[selectedIndex].path)
    }

    private func openNote(_ path: String) {
        dismiss()
        Task {
            await app.openNoteFromQuickSwitcher(path: path, router: router)
        }
    }
}
