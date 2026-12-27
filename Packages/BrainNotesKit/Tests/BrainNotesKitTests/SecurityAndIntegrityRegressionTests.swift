import BrainMerge
import BrainNotesTables
import Foundation
import Testing
@testable import BrainNotesKit

@Suite struct SecurityAndIntegrityRegressionTests {
    private func makeHarness(_ files: [(path: String, text: String)]) async throws -> Harness {
        let h = try Harness(files: files)
        await h.sync(.manual)
        return h
    }

    // MARK: DI-1 — Case/normalization-equivalent move never deletes the note

    @Test func movingCaseVariantInboxNoteIntoInboxNeverDeletesIt() async throws {
        let h = try await makeHarness([("_Inbox/synced.md", "# Synced\nhello\n")])

        // Also create an unsynced note inside `_Inbox/` (the exact worst case where delete destroyed it permanently).
        let unsynced = try h.store.save(path: "_Inbox/local-draft.md", text: "# Draft\nunsynced\n")
        #expect(sameBytes(unsynced, "_Inbox/local-draft.md"))

        let landedUnsynced = try h.store.moveNoteLocally("_Inbox/local-draft.md", toFolder: "_inbox")
        #expect(sameBytes(landedUnsynced, "_Inbox/local-draft.md"))
        #expect(try h.store.read("_Inbox/local-draft.md") == "# Draft\nunsynced\n")
        #expect(h.store.journal.outbox().first { sameBytes($0.path, "_Inbox/local-draft.md") }?.kind == .create)

        let landedSynced = try h.store.moveNoteLocally("_Inbox/synced.md", toFolder: "_inbox")
        #expect(sameBytes(landedSynced, "_Inbox/synced.md"))
        #expect(try h.store.read("_Inbox/synced.md") == "# Synced\nhello\n")

        await h.sync(.manual)
        #expect(await h.fake.text("_Inbox/synced.md") == "# Synced\nhello\n")
        #expect(await h.fake.text("_Inbox/local-draft.md") == "# Draft\nunsynced\n")
        let trash = await h.fake.files().filter { $0.path.hasPrefix("_trash/") }
        #expect(trash.isEmpty)
    }

    @Test func movingNFDNoteIntoNFCFolderIsNoOpWithoutDeletion() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bn-di1-nfd-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try NoteStore(root: dir, deviceLabel: "test")
        _ = try store.save(path: "Cafe\u{301}/note.md", text: "# Espresso\n")
        let landed = try store.moveNoteLocally("Cafe\u{301}/note.md", toFolder: "Caf\u{E9}")
        #expect(sameBytes(landed, "Cafe\u{301}/note.md"))
        #expect(try store.read("Cafe\u{301}/note.md") == "# Espresso\n")
    }

    // MARK: DI-2 — Deleting a folder never silently deletes hidden `_`-subfolder notes

    @Test func removingFolderWithHiddenUnderscoreSubfolderPreservesHiddenNotes() async throws {
        let h = try await makeHarness([
            ("projects/_templates/daily.md", "# Daily Template\n"),
            ("projects/_archive/old.md", "# Archived Plan\n"),
            ("projects/_folder.md", FolderPlaceholder.legacyText),
        ])

        let removed = try h.store.removeEmptyOrPlaceholderFolder("projects")
        #expect(removed.isEmpty, "must refuse when hidden _-subfolder notes exist")
        #expect(try h.store.read("projects/_templates/daily.md") == "# Daily Template\n")
        #expect(try h.store.read("projects/_archive/old.md") == "# Archived Plan\n")
        #expect(h.store.journal.outbox().filter { $0.kind == .delete }.isEmpty)

        await h.sync(.manual)
        #expect(await h.fake.text("projects/_templates/daily.md") == "# Daily Template\n")
        #expect(await h.fake.text("projects/_archive/old.md") == "# Archived Plan\n")
    }

    // MARK: DI-3 — Atomic `.move` semantics (no _trash, no split-commit, exact filename, 3-way merge, attachment safety)

    @Test func atomicNoteMoveCreatesNoTrashDuplicatesAndPreservesLongFilename() async throws {
        let longName = "A very long Second Brain note filename that definitely exceeds sixty characters easily.md"
        let originalPath = "projects/\(longName)"
        let h = try await makeHarness([
            (originalPath, "# Short Title\nbody\n"),
            ("ideas/existing.md", "# Existing\n"),
        ])

        let moved = try h.store.moveNoteLocally(originalPath, toFolder: "ideas")
        #expect(sameBytes(moved, "ideas/\(longName)"), "exact filename preserved without 60-char truncation")
        #expect(h.store.journal.outbox().count == 1)
        #expect(h.store.journal.outbox().first?.kind == .move)
        #expect(h.store.journal.outbox().first?.movedFrom == originalPath)

        // Editing the moved note before sync finishes must NOT auto-rename it to its first line.
        let afterEdit = try h.store.save(path: moved, text: "# Changed Heading\nbody\nextra\n")
        #expect(sameBytes(afterEdit, moved), "editing a moved note keeps its slug")

        await h.sync(.manual)
        #expect(await h.fake.text(moved) == "# Changed Heading\nbody\nextra\n")
        #expect(await h.fake.text(originalPath) == nil)
        let trash = await h.fake.files().filter { $0.path.hasPrefix("_trash/") }
        #expect(trash.isEmpty, "atomic move creates zero _trash duplicates")
        #expect(h.store.journal.outboxCount() == 0)
    }

    @Test func movingNoteWithSecretNeverSplitCommitsOrDeletesOriginal() async throws {
        let preExistingSecret = "Note with legacy key\n" + Fixture.apiKeyLine + "\n"
        let h = try await makeHarness([
            ("projects/legacy.md", preExistingSecret),
            ("projects/clean.md", "# Clean\nhello\n"),
        ])

        // 1. Moving a note with a PRE-EXISTING secret succeeds atomically (no new secret added).
        let movedLegacy = try h.store.moveNoteLocally("projects/legacy.md", toFolder: "archive")
        #expect(movedLegacy == "archive/legacy.md")
        await h.sync(.manual)
        #expect(await h.fake.text("archive/legacy.md") == preExistingSecret)
        #expect(await h.fake.text("projects/legacy.md") == nil)

        // 2. Moving a clean note and adding a NEW secret blocks the ENTIRE move atomically: old path stays on GitHub!
        let movedClean = try h.store.moveNoteLocally("projects/clean.md", toFolder: "archive")
        let fakeEnvSecret = "OPENAI_" + "API_KEY=" + "sk-" + "proj-" + String(repeating: "a1B2", count: 6)
        _ = try h.store.save(path: movedClean, text: "# Clean\n\(fakeEnvSecret)\n")
        await h.sync(.manual)
        #expect(await h.fake.text("projects/clean.md") == "# Clean\nhello\n", "original path must NOT be deleted when move is blocked")
        #expect(await h.fake.text("archive/clean.md") == nil)
        #expect(h.attention().contains { $0.path == movedClean && $0.reason.hasPrefix("blocked:secret:") })
    }

    @Test func movingSyncedNoteMergesConcurrentRemoteEdit() async throws {
        let base = "# Title\n\nSection A\n\nSection B\n"
        let h = try await makeHarness([("projects/doc.md", base)])

        // Remote edits Section A while device moves the note and edits Section B offline.
        await h.fake.commitRemote([("projects/doc.md", "# Title\n\nSection A remote\n\nSection B\n")], message: "remote edit")
        let moved = try h.store.moveNoteLocally("projects/doc.md", toFolder: "ideas")
        _ = try h.store.save(path: moved, text: "# Title\n\nSection A\n\nSection B local\n")

        await h.sync(.manual)
        #expect(await h.fake.text("projects/doc.md") == nil)
        #expect(await h.fake.text("ideas/doc.md") == "# Title\n\nSection A remote\n\nSection B local\n")
        let trash = await h.fake.files().filter { $0.path.hasPrefix("_trash/") }
        #expect(trash.isEmpty)
    }

    @Test func folderMoveRefusesWhenFolderContainsNonSyncableAttachmentsOrHeldBackNotes() async throws {
        let h = try await makeHarness([
            ("projects/spec.md", "# Spec\n"),
            ("projects/diagram.png", "PNG-BYTES"),
            ("big/ok.md", "# Ok\n"),
            ("big/huge.md", String(repeating: "a", count: maxNoteBytes + 256)),
        ])

        // `projects` contains `diagram.png` on GitHub -> must refuse to avoid splitting the folder.
        #expect(throws: NoteStore.FolderProblem.containsOtherFiles) {
            try h.store.renameFolderLocally("projects", to: "projects-renamed")
        }
        #expect(throws: NoteStore.FolderProblem.containsOtherFiles) {
            try h.store.moveFolderLocally("projects", into: "archive")
        }

        // `big` contains held-back `>1 MiB` note (`local == false`) -> must refuse to avoid leaving it behind.
        #expect(throws: NoteStore.FolderProblem.containsOtherFiles) {
            try h.store.renameFolderLocally("big", to: "big-renamed")
        }
        #expect(throws: NoteStore.FolderProblem.containsOtherFiles) {
            try h.store.moveFolderLocally("big", into: "archive")
        }

        // Once the attachment is removed on GitHub and pulled, `projects` can be renamed cleanly!
        await h.fake.commitRemote([("projects/diagram.png", nil)], message: "remove attachment")
        await h.sync(.manual)
        let renamed = try h.store.renameFolderLocally("projects", to: "projects-renamed")
        #expect(renamed == "projects-renamed")
        await h.sync(.manual)
        #expect(await h.fake.text("projects-renamed/spec.md") == "# Spec\n")
        #expect(await h.fake.text("projects/spec.md") == nil)
        let trash = await h.fake.files().filter { $0.path.hasPrefix("_trash/") }
        #expect(trash.isEmpty)
    }

    @Test func moveChainBackToOriginAndDeleteAfterMoveAreClean() async throws {
        let h = try await makeHarness([
            ("a/one.md", "# One\n"),
            ("a/two.md", "# Two\n"),
        ])

        // Chain a -> b -> a with no edit cancels the move cleanly with zero outbox op.
        let b = try h.store.moveNoteLocally("a/one.md", toFolder: "b")
        #expect(b == "b/one.md")
        let back = try h.store.moveNoteLocally(b, toFolder: "a")
        #expect(back == "a/one.md")
        #expect(h.store.journal.outbox().filter { $0.path == "a/one.md" || $0.movedFrom == "a/one.md" }.isEmpty)

        // Move a/two.md -> b/two.md then delete before sync -> deletes original `a/two.md` on GitHub cleanly.
        let movedTwo = try h.store.moveNoteLocally("a/two.md", toFolder: "b")
        try h.store.delete(path: movedTwo)
        await h.sync(.manual)
        #expect(await h.fake.text("a/two.md") == nil)
        #expect(await h.fake.text("b/two.md") == nil)
        #expect(await h.fake.text("_trash/a/two.md") == "# Two\n")
        #expect(h.store.journal.outboxCount() == 0)
    }

    // MARK: DI-5 — Pending-delete hijacking & NFC/NFD folder rebase

    @Test func folderRenameDoesNotHijackPendingDeleteRowAndHandlesMixedNFCNFD() async throws {
        let h = try await makeHarness([
            ("target/old.md", "# Old\n"),
            ("source/a.md", "# A\n"),
        ])

        // Delete `target/old.md` without syncing yet (pending delete row still exists in `files`).
        try h.store.delete(path: "target/old.md")
        #expect(throws: NoteStore.FolderProblem.alreadyExists) {
            try h.store.renameFolderLocally("source", to: "target")
        }

        // Mixed NFC/NFD folder rename rebases cleanly without UTF-8 byte-offset corruption.
        _ = try h.store.save(path: "Cafe\u{301}/menu.md", text: "# Menu\n")
        let renamed = try h.store.renameFolderLocally("Caf\u{E9}", to: "Bistro")
        #expect(renamed == "Bistro")
        #expect(try h.store.read("Bistro/menu.md") == "# Menu\n")
    }

    // MARK: SEC-2 — SecretScan catches real env/JSON/underscore/PEM/provider keys in linear time

    @Test func secretScanDetectsUnderscorePrefixedEnvJSONProviderAndPGPKeys() {
        let tok24 = String(repeating: "a1B2", count: 6)
        let samples: [(String, String)] = [
            ("OPENAI_" + "API_KEY=" + "sk-" + "proj-" + tok24, "api-key"),
            ("ANTHROPIC_" + "API_KEY=" + "sk-" + "ant-api03-" + tok24, "api-key"),
            ("AWS_" + "SECRET_ACCESS_KEY=" + String(repeating: "x9Y8", count: 8), "api-key"),
            (#"{"api_"# + #"key": ""# + tok24 + #""}"#, "api-key"),
            ("_" + Fixture.githubToken + "_", "github-token"),
            ("-----BEGIN " + "PGP PRIVATE KEY BLOCK-----\nabc", "private-key"),
            ("---- BEGIN " + "SSH2 ENCRYPTED PRIVATE KEY ----\nabc", "private-key"),
            ("sk-" + "ant-api03-" + tok24, "provider-key"),
            ("AI" + "za" + String(repeating: "a1B2c", count: 7), "provider-key"),
            ("xox" + "b-123456789012-123456789012-abcdefghijkl", "provider-key"),
        ]
        for (text, expected) in samples {
            #expect(SecretScan.scan(text) == expected, "expected \(expected) for sample")
        }
        // Benign text must never false-positive.
        #expect(SecretScan.scan("Remember to rotate my API keys next month.") == nil)
        #expect(SecretScan.scan("task-" + tok24) == nil)
        #expect(SecretScan.scan("OPENAI_" + "API_KEY=placeholder") == nil)

        // Linear-time `scanAdded`: many known secrets + 1 new secret.
        let base = (0..<200).map { "OPENAI_" + "API_KEY=secretvalue0000000000000\($0)" }.joined(separator: "\n")
        #expect(SecretScan.scanAdded(base + "\nplain line", comparedTo: base) == nil)
        #expect(SecretScan.scanAdded(base + "\nOPENAI_" + "API_KEY=brandnewsecretvalue0000000", comparedTo: base) == "api-key")
    }

    // MARK: DOS-1 — Giant/ragged table interactive grid bounds

    @Test func giantOrRaggedTablesFallBackOutOfInteractiveGrid() {
        let small = TableDocument(parsing: "| A | B |\n|---|---|\n| 1 | 2 |\n").tables[0]
        #expect(small.fitsInInteractiveGrid)

        // 100 rows with 1 ragged row of 30 columns -> 3,000 cells > maxGridCells (2,000).
        var ragged = "| A | B |\n|---|---|\n"
        ragged += "|" + String(repeating: " x |", count: 30) + "\n"
        ragged += String(repeating: "| 1 | 2 |\n", count: 100)
        let bigRagged = TableDocument(parsing: ragged).tables[0]
        #expect(!bigRagged.fitsInInteractiveGrid)

        // Over 40 columns.
        let wideHeader = "|" + String(repeating: " c |", count: 45)
        let wideDelim = "|" + String(repeating: "---|", count: 45)
        let wideTable = TableDocument(parsing: wideHeader + "\n" + wideDelim + "\n" + wideHeader + "\n").tables[0]
        #expect(!wideTable.fitsInInteractiveGrid)
    }

    // MARK: DOS-2 — Linear-time delimiter pairing

    @Test func thousandsOfUnmatchedDelimitersParseQuickly() {
        let pathological = String(repeating: "a * ", count: 2_500) + String(repeating: "b _ ", count: 2_500)
        let clock = ContinuousClock()
        let elapsed = clock.measure {
            _ = MarkdownInline.line(pathological)
        }
        #expect(elapsed < .milliseconds(500), "delimiter pairing must remain linear, took \(elapsed)")

        // Ensure normal nested emphasis still pairs identically.
        let nested = MarkdownInline.line("**bold *italic*** and ~~strike~~")
        #expect(nested.spans.count == 3)
    }

    // MARK: Hygiene — NUL byte rejection in FileStore

    @Test func fileStoreRejectsNulBytesInPaths() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bn-nul-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let fs = FileStore(root: dir)
        #expect(throws: FileStoreError.invalidPath) {
            _ = try fs.url(for: "notes/bad\0name.md")
        }
    }
}
