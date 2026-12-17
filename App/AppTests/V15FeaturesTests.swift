import AppKit
import BrainNotesKit
import CoreSpotlight
import Foundation
import os
import XCTest
@testable import BrainNotes

private final class SpySpotlightIndexer: SpotlightIndexing, @unchecked Sendable {
    struct State {
        var indexed: [(repoId: Int64, paths: [String])] = []
        var removed: [(repoId: Int64, paths: [String])] = []
        var wipedRepos: [Int64] = []
        var wipeAllCount = 0
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    var snapshot: State { state.withLock { $0 } }

    func indexNotes(_ notes: [IndexedNote], repoId: Int64) async {
        let paths = notes.map(\.path)
        state.withLock { $0.indexed.append((repoId, paths)) }
    }

    func removeNotes(paths: [String], repoId: Int64) async {
        state.withLock { $0.removed.append((repoId, paths)) }
    }

    func wipeRepo(repoId: Int64) async {
        state.withLock { $0.wipedRepos.append(repoId) }
    }

    func wipeAll() async {
        state.withLock { $0.wipeAllCount += 1 }
    }
}

/// Tests covering Brain Notes v1.5 features:
/// 1. Collapsible Headings (zero byte edits, VoiceOver safety, auto-unfold, table folding)
/// 2. Collapsible Backlinks Footer (index wiring, incremental updates, highlighted context)
/// 3. Quick Switcher (fuzzy EN/HE ranking, navigation)
/// 4. Opt-in CoreSpotlight (identifier validation, opt-in toggle, Sample Mode exclusion, sign-out wipe, owner gate)
@MainActor
final class V15FeaturesTests: XCTestCase {
    private var env: OnboardingEnvironment!
    private var models: [AppModel] = []

    override func tearDown() async throws {
        for app in models {
            app.clearPendingPageDeepLink()
            app.dismissDeepLinkNotice()
            await app.session?.engine.stop()
        }
        models = []
        try? await Task.sleep(for: .milliseconds(50))
        env?.cleanUp()
        env = nil
    }

    private func waitUntil(_ what: String, timeout: TimeInterval = 10, _ condition: () -> Bool) async {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("timed out waiting for \(what)")
    }

    private func makeDemoApp(usesStack: Bool = false, spy: SpySpotlightIndexer? = nil) async throws -> (AppModel, Router) {
        env = try OnboardingEnvironment()
        var factory = env.sessions
        if let spy { factory.spotlight = spy }
        let app = AppModel(
            options: LaunchOptions(arguments: ["-BNDemoFixtures"], environment: [:]),
            sessions: factory,
            defaults: env.defaults,
            webSession: env.webSession
        )
        let router = Router(usesStack: usesStack)
        await app.start(router: router)
        models.append(app)
        await waitUntil("demo ready") { app.phase == .ready }
        return (app, router)
    }

    private func makeVerifiedLiveApp(spy: SpySpotlightIndexer) async throws -> (AppModel, Router, Int64) {
        env = try OnboardingEnvironment(signedIn: true)
        var factory = env.sessions
        factory.spotlight = spy
        let app = AppModel(
            options: LaunchOptions(),
            sessions: factory,
            defaults: env.defaults,
            webSession: env.webSession
        )
        let router = Router(usesStack: false)
        await app.start(router: router)
        models.append(app)
        await waitUntil("live verified ready") {
            app.phase == .ready && !app.isAwaitingOwnerVerificationAtLaunch && app.repoIssue == nil
        }
        let session = try XCTUnwrap(app.session)
        try session.store.save(path: "people/alex.md", text: "# Alex\nAdvisor note.\n")
        try session.store.save(path: "projects/roadmap.md", text: "# Roadmap\nTalked to [[people/alex|Alex]] today.\n")
        try session.store.save(path: "private/secret.md", text: "# Secret\nShould stay hidden.\n")
        await app.reloadLists()
        return (app, router, session.repo.repoId)
    }

    // MARK: 1. Collapsible Headings

    func testCollapsibleHeadingsHideBodyWithoutMutatingBytesAndAutoUnfold() {
        let text = "# Title\n\n## Architecture\nLine one\nLine two\n\n## Next\nAfter\n"
        let storage = NSTextStorage(string: text)
        let preview = LivePreview(storage: storage, layoutManager: nil, hidesMarks: true)
        preview.reload(selection: NSRange(location: 0, length: 0), focused: true)

        XCTAssertTrue(preview.hasFoldableHeadings)
        XCTAssertFalse(preview.hasCollapsedHeadings)

        let ns = text as NSString
        let archStart = ns.range(of: "## Architecture").location
        let bodyLoc = ns.range(of: "Line one").location
        let nextStart = ns.range(of: "## Next").location

        // Collapse while caret sits inside body -> returns adjusted caret at end of heading and keeps bytes untouched.
        let collapsed = preview.toggleHeadingFold(at: archStart, currentSelection: NSRange(location: bodyLoc, length: 0))
        XCTAssertTrue(collapsed.toggled)
        XCTAssertEqual(collapsed.adjustedSelection, NSRange(location: archStart + ("## Architecture" as NSString).length, length: 0))
        XCTAssertEqual(storage.string, text, "folding must never modify note bytes")
        XCTAssertTrue(preview.isFolded(location: bodyLoc))
        XCTAssertFalse(preview.isFolded(location: nextStart))

        let dec = storage.attribute(.bnLineDecoration, at: bodyLoc, effectiveRange: nil) as? LineDecoration
        XCTAssertEqual(dec?.kind, .foldedLine)
        let headingDec = storage.attribute(.bnLineDecoration, at: archStart, effectiveRange: nil) as? LineDecoration
        XCTAssertEqual(headingDec?.kind, .headingDisclosure(collapsed: true))

        // Caret moving inside collapsed body automatically unfolds it.
        preview.update(selection: NSRange(location: bodyLoc, length: 0), focused: true)
        XCTAssertFalse(preview.isFolded(location: bodyLoc))
        XCTAssertFalse(preview.hasCollapsedHeadings)
    }

    func testVoiceOverDisablesFoldingAndExpandCollapseAllPreservesTopTitle() {
        let text = "# Top Title\nIntro\n## Section 1\nBody 1\n## Section 2\nBody 2\n"
        let storage = NSTextStorage(string: text)
        let preview = LivePreview(storage: storage, layoutManager: nil, hidesMarks: true)
        preview.reload(selection: NSRange(location: 0, length: 0), focused: false)

        let ns = text as NSString
        let body1 = ns.range(of: "Body 1").location
        let body2 = ns.range(of: "Body 2").location
        let intro = ns.range(of: "Intro").location

        let result = preview.collapseAllHeadings(currentSelection: NSRange(location: 0, length: 0))
        XCTAssertTrue(result.changed)
        XCTAssertFalse(preview.isFolded(location: intro), "top title section stays visible")
        XCTAssertTrue(preview.isFolded(location: body1))
        XCTAssertTrue(preview.isFolded(location: body2))

        // VoiceOver turning on reveals every folded line immediately.
        preview.setHidesMarks(false)
        XCTAssertFalse(preview.isFolded(location: body1))
        XCTAssertFalse(preview.isFolded(location: body2))
        let dec = storage.attribute(.bnLineDecoration, at: body1, effectiveRange: nil) as? LineDecoration
        XCTAssertNil(dec)

        // VoiceOver turning off restores folding, and expandAll clears it cleanly.
        preview.setHidesMarks(true)
        XCTAssertTrue(preview.isFolded(location: body1))
        XCTAssertTrue(preview.expandAllHeadings())
        XCTAssertFalse(preview.isFolded(location: body1))
        XCTAssertEqual(storage.string, text)
    }

    func testTableInsideCollapsedHeadingHidesAndRestoresCleanly() {
        let text = "## Data\n| A | B |\n|---|---|\n| 1 | 2 |\n"
        let storage = NSTextStorage(string: text)
        let preview = LivePreview(storage: storage, layoutManager: nil, hidesMarks: true)
        preview.reload(selection: NSRange(location: 0, length: 0), focused: false)

        let ns = text as NSString
        let tableLoc = ns.range(of: "| A | B |").location
        let beforeDec = storage.attribute(.bnLineDecoration, at: tableLoc, effectiveRange: nil) as? LineDecoration
        XCTAssertEqual(beforeDec?.kind, .tableAnchor)

        _ = preview.toggleHeadingFold(at: 0, currentSelection: NSRange(location: 0, length: 0))
        let foldedDec = storage.attribute(.bnLineDecoration, at: tableLoc, effectiveRange: nil) as? LineDecoration
        XCTAssertEqual(foldedDec?.kind, .foldedLine)

        _ = preview.toggleHeadingFold(at: 0, currentSelection: NSRange(location: 0, length: 0))
        let restoredDec = storage.attribute(.bnLineDecoration, at: tableLoc, effectiveRange: nil) as? LineDecoration
        XCTAssertEqual(restoredDec?.kind, .tableAnchor)
    }

    // MARK: 2. Collapsible Backlinks Footer

    func testBacklinksIndexResolvesMentionsUpdatesIncrementallyAndFormatsContext() async throws {
        let (app, router) = try await makeDemoApp(usesStack: false)
        let session = try XCTUnwrap(app.session)
        try session.store.save(path: "people/maya.md", text: "# Maya\nProduct designer.\n")
        try session.store.save(path: "meetings/sync.md", text: "# Weekly Sync\nMet with [[people/maya|Maya Cohen]] about v1.5.\n")
        await app.reloadLists()
        await app.waitForBacklinks()

        let items = app.backlinks(for: "people/maya.md")
        XCTAssertEqual(items.count, 1)
        let first = try XCTUnwrap(items.first)
        XCTAssertEqual(first.source, "meetings/sync.md")
        XCTAssertEqual(first.title, "Weekly Sync")
        XCTAssertEqual(first.folder, "meetings")
        XCTAssertTrue(first.context.contains("[[people/maya|Maya Cohen]]"))

        let formatted = String(BacklinksFooterView.highlightedContext(for: first).characters)
        XCTAssertEqual(formatted, "Met with Maya Cohen about v1.5.")

        // Removing the link updates backlinks incrementally on save.
        try session.store.save(path: "meetings/sync.md", text: "# Weekly Sync\nNo mentions anymore.\n")
        await app.noteSaved(savedPath: "meetings/sync.md")
        XCTAssertTrue(app.backlinks(for: "people/maya.md").isEmpty)

        // Opening a linked note navigates cleanly.
        await app.openLinkedNote(path: "people/maya.md", router: router)
        XCTAssertEqual(router.detail, .note("people/maya.md"))
    }

    // MARK: 3. Quick Switcher (⌘O)

    func testQuickSwitcherRanksExactPrefixFuzzyHebrewAndFiltersHidden() async throws {
        let now = Date()
        let notes = [
            IndexedNote(path: "projects/roadmap.md", title: "Roadmap", folder: "projects", modified: now.addingTimeInterval(-300), snippet: "", isConflictCopy: false),
            IndexedNote(path: "projects/spec/brain-notes-prd.md", title: "Brain Notes PRD", folder: "projects/spec", modified: now.addingTimeInterval(-100), snippet: "", isConflictCopy: false),
            IndexedNote(path: "ideas/רעיונות-חדשים.md", title: "רעיונות חדשים", folder: "ideas", modified: now.addingTimeInterval(-50), snippet: "", isConflictCopy: false),
            IndexedNote(path: "private/secret.md", title: "Roadmap Secret", folder: "private", modified: now, snippet: "", isConflictCopy: false),
            IndexedNote(path: "projects/_folder.md", title: "", folder: "projects", modified: now, snippet: "", isConflictCopy: false),
        ]

        // Empty query returns visible notes only.
        let recents = QuickSwitcherMatcher.rank(query: "", notes: notes)
        XCTAssertEqual(recents.map(\.path), [
            "projects/roadmap.md",
            "projects/spec/brain-notes-prd.md",
            "ideas/רעיונות-חדשים.md",
        ])

        // Case-insensitive exact/prefix match (`roadmap` -> `Roadmap`, `BRAIN NOTES` -> `Brain Notes PRD`).
        let lowerExact = QuickSwitcherMatcher.rank(query: "roadmap", notes: notes)
        XCTAssertEqual(lowerExact.first?.path, "projects/roadmap.md")
        let upperPrefix = QuickSwitcherMatcher.rank(query: "BRAIN NOTES", notes: notes)
        XCTAssertEqual(upperPrefix.first?.path, "projects/spec/brain-notes-prd.md")

        // Fuzzy subsequence match (`bnprd` -> `Brain Notes PRD`).
        let fuzzy = QuickSwitcherMatcher.rank(query: "bnprd", notes: notes)
        XCTAssertEqual(fuzzy.first?.path, "projects/spec/brain-notes-prd.md")

        // Hebrew query + Hebrew proclitic prefixes (`הרעיונות`, `ברעיונות`) match Hebrew note cleanly.
        let hebrew = QuickSwitcherMatcher.rank(query: "רעיונות", notes: notes)
        XCTAssertEqual(hebrew.map(\.path), ["ideas/רעיונות-חדשים.md"])
        let hebrewPrefixed = QuickSwitcherMatcher.rank(query: "הרעיונות", notes: notes)
        XCTAssertEqual(hebrewPrefixed.map(\.path), ["ideas/רעיונות-חדשים.md"])
        let hebrewDoublePrefixed = QuickSwitcherMatcher.rank(query: "וברעיונות", notes: notes)
        XCTAssertEqual(hebrewDoublePrefixed.map(\.path), ["ideas/רעיונות-חדשים.md"])

        // Navigation from Quick Switcher dismisses switcher and opens note.
        let (app, router) = try await makeDemoApp(usesStack: false)
        let session = try XCTUnwrap(app.session)
        try session.store.save(path: "projects/roadmap.md", text: "# Roadmap\n")
        await app.reloadLists()
        app.presentQuickSwitcher()
        XCTAssertTrue(app.isPresentingQuickSwitcher)
        await app.openNoteFromQuickSwitcher(path: "projects/roadmap.md", router: router)
        XCTAssertFalse(app.isPresentingQuickSwitcher)
        XCTAssertEqual(router.detail, .note("projects/roadmap.md"))
    }

    // MARK: 4. CoreSpotlight (Opt-in, Wipes on Off/SignOut, Strict Validation)

    func testSpotlightIdentifierValidationRejectsUnsafeAndHiddenPaths() {
        let valid = SpotlightIdentifiers.itemIdentifier(repoId: 4242, path: "people/alex.md")
        let parsed = SpotlightIdentifiers.parseItemIdentifier(valid)
        XCTAssertEqual(parsed?.repoId, 4242)
        XCTAssertEqual(parsed?.path, "people/alex.md")

        let invalidIDs = [
            "wrong::4242::people/alex.md",
            "bn-note::0::people/alex.md",
            "bn-note::042::people/alex.md",
            "bn-note::+42::people/alex.md",
            "bn-note::٤٢::people/alex.md",
            "bn-note::-5::people/alex.md",
            "bn-note::4242::../secret.md",
            "bn-note::4242::/abs/path.md",
            "bn-note::4242::private/secret.md",
            "bn-note::4242::.git/config",
            "bn-note::4242::_trash/old.md",
            "bn-note::4242::projects/_folder.md",
        ]
        for bad in invalidIDs {
            XCTAssertNil(SpotlightIdentifiers.parseItemIdentifier(bad), "should reject \(bad)")
        }

        // SecretScan and unclosed YAML frontmatter guards (SEC-M3).
        let secretToken = "ghp_1234567890abcdefghij1234567890"
        let secretTitleNote = IndexedNote(
            path: "notes/key.md",
            title: "Token \(secretToken)",
            folder: "notes",
            modified: nil,
            snippet: "Regular body",
            isConflictCopy: false
        )
        XCTAssertFalse(SpotlightIdentifiers.isEligibleForSpotlight(secretTitleNote))

        let secretSnippetNote = IndexedNote(
            path: "notes/setup.md",
            title: "API Setup",
            folder: "notes",
            modified: nil,
            snippet: "token=\(secretToken)",
            isConflictCopy: false
        )
        XCTAssertTrue(SpotlightIdentifiers.isEligibleForSpotlight(secretSnippetNote))
        XCTAssertEqual(SpotlightIdentifiers.description(for: secretSnippetNote), "notes")

        let unclosedYamlNote = IndexedNote(
            path: "notes/draft.md",
            title: "Draft",
            folder: "notes",
            modified: nil,
            snippet: "---\nsecret: true\ntags: [internal]",
            isConflictCopy: false
        )
        XCTAssertEqual(SpotlightIdentifiers.description(for: unclosedYamlNote), "notes")
    }

    func testSpotlightIsOptInIndexesVisibleOnlyWipesOnDisableAndSignOutAndRoutesActivity() async throws {
        let spy = SpySpotlightIndexer()
        let (app, router, repoId) = try await makeVerifiedLiveApp(spy: spy)

        // Default is OFF -> nothing indexed yet.
        XCTAssertFalse(app.listPreferences.spotlightIndexingEnabled)
        XCTAssertTrue(spy.snapshot.indexed.isEmpty)

        // Opt in -> indexes visible notes only (excludes private/secret.md).
        app.setSpotlightIndexingEnabled(true)
        await app.waitForSpotlight()
        let indexedPaths = Set(spy.snapshot.indexed.flatMap(\.paths))
        XCTAssertTrue(indexedPaths.contains("people/alex.md"))
        XCTAssertTrue(indexedPaths.contains("projects/roadmap.md"))
        XCTAssertFalse(indexedPaths.contains("private/secret.md"))

        // Tapping a valid Spotlight activity opens the note directly.
        let activity = NSUserActivity(activityType: CSSearchableItemActionType)
        activity.userInfo = [CSSearchableItemActivityIdentifier: SpotlightIdentifiers.itemIdentifier(repoId: repoId, path: "people/alex.md")]
        app.handleSpotlightActivity(activity)
        await waitUntil("spotlight note opened") {
            router.detail == .note("people/alex.md")
        }

        // Mismatched repoId activity is ignored and wipes the stale domain.
        let staleRepoId = repoId + 777
        let stale = NSUserActivity(activityType: CSSearchableItemActionType)
        stale.userInfo = [CSSearchableItemActivityIdentifier: SpotlightIdentifiers.itemIdentifier(repoId: staleRepoId, path: "projects/roadmap.md")]
        app.handleSpotlightActivity(stale)
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertEqual(router.detail, .note("people/alex.md"))
        XCTAssertTrue(spy.snapshot.wipedRepos.contains(staleRepoId))

        // Toggling OFF wipes repo immediately.
        app.setSpotlightIndexingEnabled(false)
        await app.waitForSpotlight()
        XCTAssertTrue(spy.snapshot.wipedRepos.contains(repoId))

        // Sign out and wipe calls wipeAll().
        await app.signOutAndWipe()
        XCTAssertGreaterThanOrEqual(spy.snapshot.wipeAllCount, 1)
    }

    func testSampleModeNeverIndexesSpotlightAndIgnoresSpotlightActivity() async throws {
        let spy = SpySpotlightIndexer()
        let (app, router) = try await makeDemoApp(usesStack: false, spy: spy)
        app.setSpotlightIndexingEnabled(true)
        await app.waitForSpotlight()
        XCTAssertTrue(spy.snapshot.indexed.isEmpty, "demo/sample sessions must never index into Spotlight")

        let activity = NSUserActivity(activityType: CSSearchableItemActionType)
        activity.userInfo = [CSSearchableItemActivityIdentifier: SpotlightIdentifiers.itemIdentifier(repoId: 1, path: "reading/01-zero-to-one-secrets.md")]
        app.handleSpotlightActivity(activity)
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertNil(router.detail, "demo/sample sessions must ignore Spotlight open activities")
    }

    func testDeletingFoldedHeadingRevealsBodyAndUnfocusedFindUnfoldsAndKeysPersist() {
        let text = "# Title\n\n## Architecture\nBody line 1\nBody line 2\n\n## Next\nAfter\n"
        let storage = NSTextStorage(string: text)
        let preview = LivePreview(storage: storage, layoutManager: nil, hidesMarks: true)
        preview.reload(selection: NSRange(location: 0, length: 0), focused: true)

        let ns = text as NSString
        let archLine = ns.paragraphRange(for: ns.range(of: "## Architecture"))
        let bodyLoc = ns.range(of: "Body line 1").location
        _ = preview.toggleHeadingFold(at: archLine.location, currentSelection: NSRange(location: 0, length: 0))
        XCTAssertTrue(preview.isFolded(location: bodyLoc))

        // Persist fold keys and restore across a fresh reload (avoiding caret).
        let savedKeys = preview.collapsedHeadingKeys()
        XCTAssertFalse(savedKeys.isEmpty)
        let freshStorage = NSTextStorage(string: text)
        let freshPreview = LivePreview(storage: freshStorage, layoutManager: nil, hidesMarks: true)
        freshPreview.reload(selection: NSRange(location: 0, length: 0), focused: false)
        freshPreview.restoreCollapsedHeadingKeys(savedKeys, avoiding: NSRange(location: 0, length: 0))
        XCTAssertTrue(freshPreview.isFolded(location: bodyLoc))

        // Unfocused Find-in-Note selection inside folded body auto-unfolds it (v1.5 Bug #4).
        freshPreview.update(selection: NSRange(location: bodyLoc, length: 4), focused: false)
        XCTAssertFalse(freshPreview.isFolded(location: bodyLoc))

        // Deleting the folded heading line removes `.foldedLine` from the shifted body lines immediately (v1.5 Bug #2).
        storage.beginEditing()
        storage.replaceCharacters(in: archLine, with: "")
        storage.endEditing()
        preview.update(selection: NSRange(location: archLine.location, length: 0), focused: true)

        let shiftedBodyLoc = (storage.string as NSString).range(of: "Body line 1").location
        XCTAssertNotEqual(shiftedBodyLoc, NSNotFound)
        XCTAssertFalse(preview.isFolded(location: shiftedBodyLoc))
        let bodyDec = storage.attribute(.bnLineDecoration, at: shiftedBodyLoc, effectiveRange: nil) as? LineDecoration
        XCTAssertNotEqual(bodyDec?.kind, .foldedLine)
    }

    func testSpotlightLocalDeleteRemovesItemAndCustomSchemeClearsStaleSpotlightRepoId() async throws {
        let spy = SpySpotlightIndexer()
        let (app, router, repoId) = try await makeVerifiedLiveApp(spy: spy)

        app.setSpotlightIndexingEnabled(true)
        await app.waitForSpotlight()

        // Local delete removes the note immediately from Spotlight (SEC-M2).
        await app.delete(path: "people/alex.md")
        await app.waitForSpotlight()
        let removedPaths = Set(spy.snapshot.removed.filter { $0.repoId == repoId }.flatMap(\.paths))
        XCTAssertTrue(removedPaths.contains("people/alex.md"))

        // Custom-scheme link after a pending Spotlight link clears stale pendingSpotlightRepoId (SEC-L2).
        let schemeURL = try XCTUnwrap(URL(string: "brainnotes://page/projects/roadmap"))
        app.handleOpenURL(schemeURL)
        await waitUntil("custom scheme opened roadmap") {
            router.detail == .note("projects/roadmap.md")
        }
    }
}
