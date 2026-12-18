import Foundation
import GRDB
import Testing
@testable import BrainNotesKit

@Suite struct IndexIntegrityTests {
    private static func makeManyNotes(_ count: Int) -> [(String, String)] {
        (0..<count).map { i in
            (String(format: "notes/note-%03d.md", i), "# Note \(i)\nBody token-\(i)\n")
        }
    }

    /// Cancels `rebuildIndex()` right after the first batch (100 notes) and verifies the index is partial and unstamped.
    private static func cancelRebuildAfterFirstBatch(_ store: NoteStore) async throws {
        let task = Task.detached {
            try store.rebuildIndex { done, _ in
                if done >= 100 {
                    withUnsafeCurrentTask { $0?.cancel() }
                }
            }
        }
        await #expect(throws: CancellationError.self) {
            try await task.value
        }
    }

    @Test func cancelledRebuildLeavesDirtyStampAndPullAndPushNeverStampIt() async throws {
        let h = try Harness(files: Self.makeManyNotes(250))
        #expect(await h.sync() == .idle)
        let head1 = try #require(h.store.journal.baseCommit)
        #expect(h.store.index.count() == 250)
        #expect(h.store.index.stamp() == head1)

        // Interrupt rebuildIndex() after the first batch of 100 notes.
        try await Self.cancelRebuildAfterFirstBatch(h.store)
        #expect(h.store.index.count() == 100)
        #expect(h.store.index.stamp() == "", "interrupted rebuild must leave dirty stamp sentinel, never baseCommit")

        // A subsequent pull() must NOT stamp the incomplete index as current.
        let head2 = await h.fake.commitRemote([("notes/remote-added.md", "# Remote\nfresh\n")])
        #expect(await h.sync() == .idle)
        #expect(h.store.journal.baseCommit == head2)
        #expect(h.store.index.stamp() == "", "pull must not stamp an incomplete rebuild as current")

        // A subsequent push() must also NOT stamp the incomplete index as current.
        try h.store.save(path: "notes/note-000.md", text: "# Note 0\nedited locally\n")
        #expect(await h.sync() == .idle)
        let head3 = try #require(h.store.journal.baseCommit)
        #expect(head3 != head2)
        #expect(h.store.index.stamp() == "", "push must not stamp an incomplete rebuild as current")

        // Next repairIndexIfNeeded() heals all 251 notes and stamps head3.
        let rebuilt = try h.store.repairIndexIfNeeded()
        #expect(rebuilt)
        #expect(h.store.index.count() == 251)
        #expect(h.store.index.stamp() == head3)
        #expect(await h.store.index.search("token-249").count == 1)
    }

    @Test func pullAndPushNeverStampNilOrStaleOrTruncatedIndex() async throws {
        let h = try Harness(files: Self.makeManyNotes(30))
        #expect(await h.sync() == .idle)
        let head1 = try #require(h.store.journal.baseCommit)
        #expect(h.store.index.count() == 30)

        // 1. stamp == nil (e.g. fresh/migrated index) must not be stamped by pull() or push().
        try h.store.index.setStamp(nil)
        try h.store.index.remove(path: "notes/note-029.md")
        let head2 = await h.fake.commitRemote([("notes/remote-1.md", "# Remote 1\n")])
        #expect(await h.sync() == .idle)
        #expect(h.store.journal.baseCommit == head2)
        #expect(h.store.index.stamp() == nil, "pull must not stamp an index with nil stamp")

        try h.store.save(path: "notes/note-001.md", text: "# Note 1\nlocal edit\n")
        #expect(await h.sync() == .idle)
        let head3 = try #require(h.store.journal.baseCommit)
        #expect(head3 != head2)
        #expect(h.store.index.stamp() == nil, "push must not stamp an index with nil stamp")

        #expect(try h.store.repairIndexIfNeeded())
        #expect(h.store.index.count() == 31)
        #expect(h.store.index.stamp() == head3)

        // 2. Stale stamp (lagging behind previous baseCommit) must not be stamped by pull() or push().
        try h.store.index.setStamp(head1)
        let head4 = await h.fake.commitRemote([("notes/remote-2.md", "# Remote 2\n")])
        #expect(await h.sync() == .idle)
        #expect(h.store.journal.baseCommit == head4)
        #expect(h.store.index.stamp() == head1, "pull must not advance a stale stamp")

        try h.store.save(path: "notes/note-002.md", text: "# Note 2\nlocal edit 2\n")
        #expect(await h.sync() == .idle)
        let head5 = try #require(h.store.journal.baseCommit)
        #expect(head5 != head4)
        #expect(h.store.index.stamp() == head1, "push must not advance a stale stamp")

        #expect(try h.store.repairIndexIfNeeded())
        #expect(h.store.index.count() == 32)
        #expect(h.store.index.stamp() == head5)

        // 3. Even when stamp == previousBase, a truncated index missing rows must not be stamped forward.
        try h.store.index.remove(path: "notes/note-028.md")
        let head6 = await h.fake.commitRemote([("notes/remote-3.md", "# Remote 3\n")])
        #expect(await h.sync() == .idle)
        #expect(h.store.journal.baseCommit == head6)
        #expect(h.store.index.stamp() == head5, "pull must refuse to stamp when indexed count disagrees with journal")

        #expect(try h.store.repairIndexIfNeeded())
        #expect(h.store.index.count() == 33)
        #expect(h.store.index.stamp() == head6)
    }

    @Test func repairIndexIfNeededSelfHealsAlreadyStampedTruncatedIndexAndNilStamp() async throws {
        let h = try Harness(files: Self.makeManyNotes(60))
        #expect(await h.sync() == .idle)
        let head = try #require(h.store.journal.baseCommit)
        #expect(h.store.index.count() == 60)
        #expect(h.store.index.stamp() == head)

        // Healthy index: repairIndexIfNeeded is a no-op.
        #expect(try h.store.repairIndexIfNeeded() == false)

        // Simulate an already-affected device: stamp == baseCommit, but 15 rows are missing from index.sqlite.
        for i in 45..<60 {
            try h.store.index.remove(path: String(format: "notes/note-%03d.md", i))
        }
        #expect(h.store.index.count() == 45)
        #expect(h.store.index.stamp() == head)

        #expect(try h.store.repairIndexIfNeeded() == true)
        #expect(h.store.index.count() == 60)
        #expect(h.store.index.stamp() == head)
        #expect(await h.store.index.search("token-59").count == 1)
        #expect(try h.store.repairIndexIfNeeded() == false)

        // Simulate nil stamp with missing rows.
        try h.store.index.setStamp(nil)
        for i in 50..<60 {
            try h.store.index.remove(path: String(format: "notes/note-%03d.md", i))
        }
        #expect(h.store.index.count() == 50)
        #expect(try h.store.repairIndexIfNeeded() == true)
        #expect(h.store.index.count() == 60)
        #expect(h.store.index.stamp() == head)
    }

    @Test func nonUTF8FileAndPendingDeleteDoNotCauseRebuildLoop() async throws {
        let h = try Harness(files: Self.makeManyNotes(15))
        #expect(await h.sync() == .idle)
        let head1 = try #require(h.store.journal.baseCommit)
        #expect(h.store.index.count() == 15)

        // Add a local non-UTF-8 .md file registered in journal (as if synced from a repo with an invalid-UTF-8 note).
        let badBytes = Data([0xFF, 0xFE, 0x00, 0x80, 0xC3, 0x28])
        let badPath = "notes/legacy-non-utf8.md"
        #expect(try h.store.files.writeIfPossible(badPath, badBytes))
        let st = h.store.files.stat(badPath)
        try h.store.journal.transaction { db in
            try Journal.putFile(
                db,
                FileRow(path: badPath, blobSha: GitBlob.sha(badBytes), diskSize: st?.size, diskMtime: st?.mtime, local: true)
            )
        }

        // First repair detects the count mismatch, rebuilds once, skips the non-UTF-8 file, and persists skippedCount = 1.
        #expect(try h.store.repairIndexIfNeeded() == true)
        #expect(h.store.index.count() == 15)
        #expect(h.store.index.skippedCount() == 1)
        #expect(h.store.index.stamp() == head1)

        // Repeated repairIndexIfNeeded() must NOT loop.
        #expect(try h.store.repairIndexIfNeeded() == false)
        #expect(try h.store.repairIndexIfNeeded() == false)

        // Subsequent normal pull() and push() keep the stamp advancing cleanly without triggering rebuilds.
        let head2 = await h.fake.commitRemote([("notes/remote-after-bad.md", "# After\nok\n")])
        #expect(await h.sync() == .idle)
        #expect(h.store.journal.baseCommit == head2)
        #expect(h.store.index.stamp() == head2)
        #expect(h.store.index.count() == 16)
        #expect(h.store.index.skippedCount() == 1)
        #expect(try h.store.repairIndexIfNeeded() == false)

        try h.store.save(path: "notes/note-000.md", text: "# Note 0\nupdated\n")
        #expect(await h.sync() == .idle)
        let head3 = try #require(h.store.journal.baseCommit)
        #expect(h.store.index.stamp() == head3)
        #expect(try h.store.repairIndexIfNeeded() == false)

        // A locally deleted synced note (pending delete in outbox) must also not cause a false rebuild.
        try h.store.delete(path: "notes/note-001.md")
        #expect(h.store.index.count() == 15)
        #expect(try h.store.repairIndexIfNeeded() == false)
    }
}
