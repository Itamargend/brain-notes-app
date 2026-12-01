import BrainNotesKit
import Foundation
import XCTest
@testable import BrainNotes

#if os(macOS)
import AppKit
#endif

/// Regression tests for per-note isolated editor Undo/Redo and session-scoped note-level action Undo/Redo.
@MainActor
final class UndoRedoTests: XCTestCase {
    #if os(macOS)
    private func endOfEvent() {
        _ = (UndoManager.self as AnyObject).perform(NSSelectorFromString("_endTopLevelGroupings"))
    }

    func testEachNoteHasAnIsolatedUndoManagerAndSyncsBridgeLive() throws {
        let bridgeA = EditorBridge()
        var textA = "First note"
        let coordA = MarkdownTextView.Coordinator(onEdit: { textA = $0 }, bridge: bridgeA)
        let scrollA = EditorTextView.scrollableTextView()
        let viewA = try XCTUnwrap(scrollA.documentView as? EditorTextView)
        viewA.delegate = coordA
        viewA.allowsUndo = true
        viewA.string = textA
        coordA.attach(to: viewA)

        let bridgeB = EditorBridge()
        var textB = "Second note"
        let coordB = MarkdownTextView.Coordinator(onEdit: { textB = $0 }, bridge: bridgeB)
        let scrollB = EditorTextView.scrollableTextView()
        let viewB = try XCTUnwrap(scrollB.documentView as? EditorTextView)
        viewB.delegate = coordB
        viewB.allowsUndo = true
        viewB.string = textB
        coordB.attach(to: viewB)

        // Distinct per-note UndoManagers (not a shared window.undoManager).
        XCTAssertTrue(viewA.undoManager === coordA.undoManager)
        XCTAssertTrue(viewB.undoManager === coordB.undoManager)
        XCTAssertFalse(viewA.undoManager === viewB.undoManager)
        XCTAssertFalse(bridgeA.canUndo)
        XCTAssertFalse(bridgeB.canUndo)

        // Apply an edit in Note A (bold selection) — Note B stays untouched.
        viewA.setSelectedRange(NSRange(location: 0, length: 5))
        endOfEvent()
        coordA.perform(.bold, in: viewA)
        endOfEvent()

        XCTAssertEqual(viewA.string, "**First** note")
        XCTAssertEqual(textA, "**First** note")
        XCTAssertTrue(bridgeA.canUndo)
        XCTAssertFalse(bridgeA.canRedo)
        XCTAssertFalse(bridgeB.canUndo, "Note A's undo stack must never bleed into Note B")

        // Undo via bridge restores text and enables redo.
        bridgeA.undo?()
        endOfEvent()
        XCTAssertEqual(viewA.string, "First note")
        XCTAssertEqual(textA, "First note")
        XCTAssertFalse(bridgeA.canUndo)
        XCTAssertTrue(bridgeA.canRedo)

        // Redo via bridge reapplies edit.
        bridgeA.redo?()
        endOfEvent()
        XCTAssertEqual(viewA.string, "**First** note")
        XCTAssertEqual(textA, "**First** note")
        XCTAssertTrue(bridgeA.canUndo)
        XCTAssertFalse(bridgeA.canRedo)
        XCTAssertEqual(textB, "Second note")
    }
    #endif

    func testNoteLevelPinMoveRenameAndDeleteUndoRedoAndSessionClear() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("bn-undoredo-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let fixtures: [(path: String, text: String)] = [
            ("work/alpha.md", "# Alpha\nHello world\n"),
            ("personal/beta.md", "# Beta\nKeep safe\n"),
        ]
        let session = try await BrainSession.demo(fixtures: fixtures, baseFolder: tmp)
        let app = AppModel(options: LaunchOptions(arguments: ["-BNDemoFixtures"], environment: [:]))
        let router = Router(usesStack: false)
        await app.start(session: session, router: router)

        XCTAssertFalse(app.canUndoAction)
        XCTAssertFalse(app.canRedoAction)

        // 1. Pin -> Undo -> Redo
        await app.togglePin(path: "work/alpha.md")
        XCTAssertTrue(app.isPinned("work/alpha.md"))
        XCTAssertTrue(app.canUndoAction)
        await app.undoLastAction()
        XCTAssertFalse(app.isPinned("work/alpha.md"))
        XCTAssertTrue(app.canRedoAction)
        await app.redoLastAction()
        XCTAssertTrue(app.isPinned("work/alpha.md"))

        // 2. Move -> Undo -> Redo
        let movedOpt = await app.moveNote(path: "work/alpha.md", toFolder: "personal")
        let movedPath = try XCTUnwrap(movedOpt)
        XCTAssertEqual(SearchIndex.folder(of: movedPath), "personal")
        XCTAssertNotNil(try session.store.read(movedPath))
        await app.undoLastAction()
        XCTAssertNotNil(try session.store.read("work/alpha.md"))
        XCTAssertNil(try session.store.read(movedPath))
        await app.redoLastAction()
        XCTAssertNotNil(try session.store.read(movedPath))

        // 3. Rename folder -> Undo -> Redo
        let renameResult = await app.renameFolder(path: "personal", to: "archive")
        guard case let .success(renamedFolder) = renameResult else {
            return XCTFail("renameFolder failed: \(renameResult)")
        }
        XCTAssertEqual(renamedFolder, "archive")
        XCTAssertNotNil(try session.store.read("archive/beta.md"))
        await app.undoLastAction()
        XCTAssertNotNil(try session.store.read("personal/beta.md"))
        XCTAssertNil(try session.store.read("archive/beta.md"))
        await app.redoLastAction()
        XCTAssertNotNil(try session.store.read("archive/beta.md"))

        // 4. Delete -> Undo -> Redo
        await app.requestDelete(paths: ["archive/beta.md"])
        XCTAssertNil(try session.store.read("archive/beta.md"))
        XCTAssertNotNil(app.blackHole)
        await app.undoLastAction()
        XCTAssertNil(app.blackHole, "undoing delete dismisses the delete banner")
        XCTAssertEqual(try session.store.read("archive/beta.md"), "# Beta\nKeep safe\n")
        await app.redoLastAction()
        XCTAssertNil(try session.store.read("archive/beta.md"))

        // 5. Session wipe clears action history so zero deleted snapshots survive sign-out
        await app.signOutAndWipe()
        XCTAssertFalse(app.canUndoAction)
        XCTAssertFalse(app.canRedoAction)
    }
}
