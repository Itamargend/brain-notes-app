import BrainMerge
import Foundation
import Testing
@testable import BrainNotesKit

@Suite struct V16KitTests {

    // MARK: 1. Checklist Bulk Actions & Auto-Sort Preference

    @Test func checklistCountsIgnoreFencedCodeBlocks() {
        let text = """
        # Tasks
        - [x] Done one
        - [ ] Open one
          - [X] Nested done
        ```markdown
        - [x] Code fence task
        - [ ] Code fence open
        ```
        - [ ] Open two
        """
        let counts = MarkdownEdits.checklistCounts(in: text)
        #expect(counts.total == 4)
        #expect(counts.checked == 2)
    }

    @Test func uncheckAllTasksLeavesCodeBlocksAndNormalTextUntouched() throws {
        let text = """
        # Groceries
        - [x] Milk
        - [ ] Bread
          - [X] Sourdough
        ```
        - [x] Keep checked in fence
        ```
        """
        let edit = try #require(MarkdownEdits.uncheckAllTasks(in: text, selection: NSRange(location: 0, length: 0)))
        let after = edit.applied(to: text)
        #expect(after.contains("- [ ] Milk"))
        #expect(after.contains("- [ ] Bread"))
        #expect(after.contains("  - [ ] Sourdough"))
        #expect(after.contains("- [x] Keep checked in fence"))
        #expect(MarkdownEdits.uncheckAllTasks(in: after, selection: NSRange(location: 0, length: 0)) == nil)
    }

    @Test func deleteCheckedTasksDeletesNestedChildrenAndPreservesTables() throws {
        let text = """
        # Sprint
        - [x] Shipped feature
          - Child detail under shipped
        - [ ] Active feature
        - [x] Done cleanup

        | Col | Val |
        |---|---|
        | A | 1 |
        """
        let edit = try #require(MarkdownEdits.deleteCheckedTasks(in: text, selection: NSRange(location: 0, length: 0)))
        let after = edit.applied(to: text)
        #expect(!after.contains("Shipped feature"))
        #expect(!after.contains("Child detail under shipped"))
        #expect(!after.contains("Done cleanup"))
        #expect(after.contains("- [ ] Active feature"))
        #expect(after.contains("| Col | Val |\n|---|---|\n| A | 1 |"))
        // Verify the table span was not overlapped by the edit range.
        let spans = TableEdits.spans(in: text)
        #expect(spans.count == 1)
        #expect(NSIntersectionRange(edit.range, spans[0].range).length == 0)
    }

    @Test func moveCheckedTasksToBottomPreservesSubtreesAndCRLF() throws {
        let text = "# Hebrew \u{05D1}\u{05D3}\u{05D9}\u{05E7}\u{05D4}\r\n- [x] Done A\r\n  - Sub A\r\n- [ ] Open 1\r\n- [x] Done B\r\n- [ ] Open 2\r\n"
        let edit = try #require(MarkdownEdits.moveCheckedTasksToBottom(in: text, selection: NSRange(location: 0, length: 0)))
        let after = edit.applied(to: text)
        let expected = "# Hebrew \u{05D1}\u{05D3}\u{05D9}\u{05E7}\u{05D4}\r\n- [ ] Open 1\r\n- [ ] Open 2\r\n- [x] Done A\r\n  - Sub A\r\n- [x] Done B\r\n"
        #expect(after == expected)
        #expect(MarkdownEdits.moveCheckedTasksToBottom(in: after, selection: NSRange(location: 0, length: 0)) == nil)
    }

    @Test func listPreferencesAutoSortDefaultsFalseAndRoundTrips() throws {
        let defaults = ListPreferences()
        #expect(defaults.autoSortCheckedTasks == false)

        // Legacy JSON missing `autoSortCheckedTasks` decodes to `false`.
        let legacyJSON = Data("{\"sortBy\":\"defaultEdited\",\"newestFirst\":true,\"titleAscending\":true,\"groupByDate\":true}".utf8)
        let decodedLegacy = try JSONDecoder().decode(ListPreferences.self, from: legacyJSON)
        #expect(decodedLegacy.autoSortCheckedTasks == false)
        #expect(decodedLegacy.homeFoldersCollapsed == false)
        #expect(decodedLegacy.collapsedHomeSections == [])
        #expect(decodedLegacy.homeSectionOrder == [])
        #expect(decodedLegacy.homeFolderOrder == [])

        // An explicitly enabled setting remains configurable and round-trips with home-section state.
        var custom = ListPreferences()
        custom.autoSortCheckedTasks = true
        custom.homeFoldersCollapsed = true
        custom.collapsedHomeSections = ["_work"]
        custom.homeSectionOrder = ["_work", "_life"]
        custom.homeFolderOrder = ["_work/Admin", "_life/Trips"]
        let encoded = try JSONEncoder().encode(custom)
        let decoded = try JSONDecoder().decode(ListPreferences.self, from: encoded)
        #expect(decoded.autoSortCheckedTasks == true)
        #expect(decoded.homeFoldersCollapsed == true)
        #expect(decoded.collapsedHomeSections == ["_work"])
        #expect(decoded.homeSectionOrder == ["_work", "_life"])
        #expect(decoded.homeFolderOrder == ["_work/Admin", "_life/Trips"])
    }

    // MARK: 2. Note Stats (Note Info Inspector)

    @Test func noteStatsExcludesFrontmatterAndCountsEnglishAndHebrew() {
        let text = """
        ---
        pinned: true
        tags: [ignored, metadata]
        ---
        # \u{05E9}\u{05DC}\u{05D5}\u{05DD} World

        - [x] Done task
        - [ ] Open task
        """
        let stats = NoteText.stats(of: text)
        #expect(stats.words == 6) // שלום, World, Done, task, Open, task
        #expect(stats.characters > 0)
        #expect(stats.readingTimeMinutes == 1)
        #expect(stats.checklistTotal == 2)
        #expect(stats.checklistChecked == 1)

        let emptyStats = NoteText.stats(of: "---\npinned: true\n---\n   \n")
        #expect(emptyStats.words == 0)
        #expect(emptyStats.readingTimeMinutes == 0)
    }

    // MARK: 3. Find & Replace Inside Tables

    @Test func tableCellContainingMatchesHeaderAndBodyButRejectsDelimiterAndCrossPipe() throws {
        let note = "Intro\n\n| Name | Status |\n|---|---|\n| Alpha | Ready |\n\nOutro\n"
        let ns = note as NSString
        let spans = TableEdits.spans(in: note)
        #expect(spans.count == 1)

        let headerRange = ns.range(of: "Status")
        let headerMatch = try #require(TableEdits.cell(containing: headerRange, in: note, spans: spans))
        #expect(headerMatch.row == 0)
        #expect(headerMatch.column == 1)

        let bodyRange = ns.range(of: "Ready")
        let bodyMatch = try #require(TableEdits.cell(containing: bodyRange, in: note, spans: spans))
        #expect(bodyMatch.row == 1)
        #expect(bodyMatch.column == 1)

        // Delimiter row is never editable/searchable as a cell.
        let delimRange = ns.range(of: "---")
        #expect(TableEdits.cell(containing: delimRange, in: note, spans: spans) == nil)

        // Cross-pipe range spanning two cells is rejected.
        let crossRange = ns.range(of: "Alpha | Ready")
        #expect(TableEdits.cell(containing: crossRange, in: note, spans: spans) == nil)

        // Pipe-safe in-cell replacement is allowed when Find is active, blocked otherwise, and blocks pipes/newlines.
        #expect(TableEdits.isPipeSafeCellReplacement("Done", replacing: bodyRange, in: ns, spans: spans))
        #expect(!TableEdits.isPipeSafeCellReplacement("A | B", replacing: bodyRange, in: ns, spans: spans))
        #expect(!TableEdits.isPipeSafeCellReplacement("A\nB", replacing: bodyRange, in: ns, spans: spans))

        let blockedNormally = TableEdits.typing("Done", replacing: bodyRange, in: ns, spans: spans, allowInCellReplace: false)
        let allowedInFind = TableEdits.typing("Done", replacing: bodyRange, in: ns, spans: spans, allowInCellReplace: true)
        let blockedPipeInFind = TableEdits.typing("A | B", replacing: bodyRange, in: ns, spans: spans, allowInCellReplace: true)
        #expect(blockedNormally != .allow)
        #expect(allowedInFind == .allow)
        #expect(blockedPipeInFind != .allow)
    }

    // MARK: 4. Recently Deleted (_trash/) Recovery & Permanent Delete (No _trash/_trash/)

    @Test func trashListRestoreCollisionFreeAndPermanentDelete() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bn-v16-trash-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try NoteStore(root: dir)

        // Save a note inside `_trash/projects/spec.md` simulating a synced deleted note.
        _ = try store.save(path: "_trash/projects/spec.md", text: "# Spec\nOriginal body\n", editingFrom: nil, updateIndex: false, lockName: true)
        _ = try store.save(path: "projects/spec.md", text: "# Spec\nNewer replacement\n", editingFrom: nil, updateIndex: true, lockName: true)

        let trashed = store.trashedNotes()
        #expect(trashed.count == 1)
        #expect(trashed[0].path == "_trash/projects/spec.md")
        #expect(trashed[0].originalPath == "projects/spec.md")
        #expect(trashed[0].originalFolder == "projects")
        #expect(trashed[0].title == "Spec")

        // Restoring avoids overwriting live `projects/spec.md` by picking a free name.
        let restoredPath = try store.restoreFromTrash(path: "_trash/projects/spec.md")
        #expect(restoredPath != "projects/spec.md")
        #expect(restoredPath.hasPrefix("projects/"))
        #expect(try store.read(restoredPath)?.contains("Original body") == true)
        #expect(try store.read("projects/spec.md")?.contains("Newer replacement") == true)
        #expect(store.trashedNotes().isEmpty)

        // Permanent delete & emptyTrash remove `_trash/` notes cleanly.
        _ = try store.save(path: "_trash/a.md", text: "# A\n", editingFrom: nil, updateIndex: false, lockName: true)
        _ = try store.save(path: "_trash/b.md", text: "# B\n", editingFrom: nil, updateIndex: false, lockName: true)
        #expect(store.trashedNotes().count == 2)
        try store.deletePermanentlyFromTrash(path: "_trash/a.md")
        #expect(store.trashedNotes().count == 1)
        let emptied = try store.emptyTrash()
        #expect(emptied == ["_trash/b.md"])
        #expect(store.trashedNotes().isEmpty)
    }

    @Test func brainMergePermanentDeleteInTrashNeverNestsTrashTrash() throws {
        var tree = PathMap()
        tree["_trash/projects/old.md"] = "# Old\n"
        let output = try planCommit(PlanInput(
            baseTree: tree,
            theirsTree: tree,
            ops: [.delete(path: "_trash/projects/old.md")],
            device: "mac",
            time: "2026-12-17T12:00:00Z"
        ))
        let writePaths = output.entries.map(\.path)
        #expect(writePaths.contains("_trash/projects/old.md"))
        #expect(!writePaths.contains(where: { $0.hasPrefix("_trash/_trash/") }))
        if case let .delete(path) = output.entries.first(where: { $0.path == "_trash/projects/old.md" }) {
            #expect(path == "_trash/projects/old.md")
        } else {
            Issue.record("expected permanent .delete entry for _trash/projects/old.md")
        }
    }

    // MARK: 5. External Markdown Import (SecretScan & Size Limit)

    @Test func importMarkdownNoteEnforcesSecretScanSizeLimitAndCollisionAvoidance() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bn-v16-import-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try NoteStore(root: dir)

        let first = try store.importMarkdownNote(suggestedName: "Meeting Notes", text: "# Meeting\nHello\n", intoFolder: "work")
        guard case let .imported(path1) = first else {
            Issue.record("expected first import to succeed")
            return
        }
        #expect(path1 == "work/Meeting Notes.md")

        let second = try store.importMarkdownNote(suggestedName: "Meeting Notes", text: "# Meeting 2\nWorld\n", intoFolder: "work")
        guard case let .imported(path2) = second else {
            Issue.record("expected second import to succeed with non-colliding path")
            return
        }
        #expect(path2 != path1)
        #expect(path2.hasPrefix("work/"))

        // Secret-looking content must be blocked.
        let secretBody = "token = ghp_" + String(repeating: "A", count: 36) + "\n"
        let secretOutcome = try store.importMarkdownNote(suggestedName: "Keys", text: secretBody, intoFolder: "work")
        #expect(secretOutcome == .skippedSecret)

        // Content over maxNoteBytes must be blocked.
        let huge = String(repeating: "a", count: maxNoteBytes + 16)
        let hugeOutcome = try store.importMarkdownNote(suggestedName: "Huge", text: huge, intoFolder: "work")
        #expect(hugeOutcome == .skippedTooLarge)

        // Disallowed destination folder (`private`) must be rejected.
        let invalidOutcome = try store.importMarkdownNote(suggestedName: "Note", text: "# Hi\n", intoFolder: "private")
        #expect(invalidOutcome == .skippedInvalid)
    }
}
