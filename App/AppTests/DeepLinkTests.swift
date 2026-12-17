import BrainNotesKit
import XCTest
@testable import BrainNotes

/// End-to-end app tests for `brainnotes://page/<path>` deep links, cold-launch / sync readiness,
/// onboarding / repo-switch drop rules, Mac & iOS routing, Copy Note Link, and editor zoom persistence.
@MainActor
final class DeepLinkTests: XCTestCase {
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

    private func makeDemoApp(usesStack: Bool) async throws -> (AppModel, Router) {
        env = try OnboardingEnvironment()
        let (app, router) = await env.launch(
            options: LaunchOptions(arguments: ["-BNDemoFixtures"], environment: [:]),
            usesStack: usesStack
        )
        models.append(app)
        await waitUntil("demo ready") { app.phase == .ready }
        return (app, router)
    }

    // MARK: Valid links on Mac & iPhone

    func testValidDeepLinkOpensNoteOnMacWithFolderSelectionAndSidebarExpansion() async throws {
        let (app, router) = try await makeDemoApp(usesStack: false)
        let session = try XCTUnwrap(app.session)
        try session.store.save(path: "projects/team/roadmap.md", text: "# Product Roadmap\nDeep link test.\n")
        await app.reloadLists()

        app.macSearchQuery = "stale query"
        let url = try XCTUnwrap(URL(string: "brainnotes://page/projects/team/roadmap"))
        app.handleOpenURL(url)

        await waitUntil("deep-linked note opened on Mac") {
            router.detail == .note("projects/team/roadmap.md")
        }
        XCTAssertEqual(router.content, .folder("projects/team"))
        XCTAssertEqual(app.selectedNotePaths, ["projects/team/roadmap.md"])
        XCTAssertEqual(app.macSearchQuery, "")
        XCTAssertTrue(app.expandedSidebarFolders.contains("projects"))
        XCTAssertNil(app.deepLinkNotice)
        XCTAssertTrue(env.transport.requests.isEmpty, "deep link never calls GitHub")
    }

    func testValidDeepLinkOpensNoteOnPhoneWithoutDuplicateStackPush() async throws {
        let (app, router) = try await makeDemoApp(usesStack: true)
        let session = try XCTUnwrap(app.session)
        try session.store.save(path: "people/alex-rivera.md", text: "# Alex Rivera\n")
        await app.reloadLists()

        router.open(.folder("reading"))
        router.open(.note("reading/01-zero-to-one-secrets.md"))

        let url = try XCTUnwrap(URL(string: "brainnotes://page/people/alex-rivera"))
        app.handleOpenURL(url)

        await waitUntil("deep-linked note opened on iPhone") {
            router.path == [.folder("people"), .note("people/alex-rivera.md")]
        }
        XCTAssertNil(app.deepLinkNotice)

        // Tapping the same link again does not push a duplicate route onto the stack.
        app.handleOpenURL(url)
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertEqual(router.path, [.folder("people"), .note("people/alex-rivera.md")])
    }

    func testPercentEncodedHebrewLinkOpensHebrewNote() async throws {
        let (app, router) = try await makeDemoApp(usesStack: true)
        let session = try XCTUnwrap(app.session)
        let hebrewPath = "עברית/סודות-ועקרונות.md"
        try session.store.save(path: hebrewPath, text: "# סודות ועקרונות\n")
        await app.reloadLists()

        let url = try XCTUnwrap(NoteDeepLink.url(forPath: hebrewPath))
        app.handleOpenURL(url)

        await waitUntil("Hebrew note opened") {
            router.path.last == .note(hebrewPath)
        }
    }

    // MARK: Missing & rejected links (zero crash, zero fetch, zero mutation)

    func testMissingNoteShowsQuietNoticeWithoutCrashFetchOrFileCreation() async throws {
        let (app, router) = try await makeDemoApp(usesStack: false)
        let session = try XCTUnwrap(app.session)
        let pathsBefore = await session.store.index.allPaths()

        let missingURL = try XCTUnwrap(URL(string: "brainnotes://page/people/does-not-exist"))
        app.handleOpenURL(missingURL)

        await waitUntil("quiet not-found notice shown") { app.deepLinkNotice != nil }
        XCTAssertEqual(app.deepLinkNotice, String(localized: "That note isn’t in this repo"))
        XCTAssertNil(router.detail)
        XCTAssertTrue(env.transport.requests.isEmpty, "missing link never fetches from GitHub")
        let pathsAfter = await session.store.index.allPaths()
        XCTAssertEqual(pathsAfter, pathsBefore, "never creates, edits, or deletes a note")
    }

    func testMalformedAndAttackLinksAreSilentlyIgnored() async throws {
        let (app, router) = try await makeDemoApp(usesStack: false)
        let badLinks = [
            "brainnotes://page/../secret",
            "brainnotes://page/people/../secret",
            "brainnotes://page//etc/passwd",
            "brainnotes://page/",
            "brainnotes://page",
            "brainnotes://page/people/alex-rivera?x=1",
            "brainnotes://page/people/alex-rivera#top",
            "brainnotes://page:8080/people/alex-rivera",
            "brainnotes://user:pass@page/people/alex-rivera",
            "brainnotes://other/people/alex-rivera",
            "brainnotes://page/_trash/deleted",
            "brainnotes://page/.git/config",
        ]
        for raw in badLinks {
            if let url = URL(string: raw) {
                app.handleOpenURL(url)
            }
        }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertNil(router.detail)
        XCTAssertNil(app.pendingPageDeepLink)
        XCTAssertNil(app.deepLinkNotice)
        XCTAssertTrue(env.transport.requests.isEmpty)
    }

    // MARK: Cold launch, owner-verification wait, and overnight sync

    func testLinkArrivingDuringColdLaunchOpensAfterOwnerVerificationAndSync() async throws {
        env = try OnboardingEnvironment(signedIn: true)
        // Hold GET /user so launch stays in the pre-verification loading gate while the deep link arrives.
        env.transport.holdUser()

        let app = AppModel(options: LaunchOptions(), sessions: env.sessions, defaults: env.defaults, webSession: env.webSession)
        models.append(app)
        let router = Router(usesStack: true)
        await app.start(router: router)

        let session = try XCTUnwrap(app.session)
        try session.store.save(path: "people/alex-rivera.md", text: "# Alex Rivera\nMorning summary target.\n")

        // Link arrives BEFORE owner verification finishes — must stay pending and not open prematurely.
        let url = try XCTUnwrap(URL(string: "brainnotes://page/people/alex-rivera"))
        app.handleOpenURL(url)
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertEqual(app.pendingPageDeepLink?.relativePath, "people/alex-rivera")
        XCTAssertTrue(router.path.isEmpty, "must wait for owner verification before opening local notes")

        // Release GET /user so launchRepairAndVerify completes.
        env.transport.releaseUser()
        await waitUntil("pending deep link opens after launch readiness") {
            router.path == [.folder("people"), .note("people/alex-rivera.md")]
        }
        XCTAssertNil(app.pendingPageDeepLink)
    }

    func testLinkDroppedOnOnboardingAndRepoSwitch() async throws {
        // 1. Arrives before start on a signed-out device -> dropped once phase becomes .needsSignIn.
        env = try OnboardingEnvironment(signedIn: false)
        let onboardingApp = AppModel(options: LaunchOptions(), sessions: env.sessions, defaults: env.defaults, webSession: env.webSession)
        models.append(onboardingApp)
        let onboardingRouter = Router(usesStack: true)
        onboardingApp.handleOpenURL(try XCTUnwrap(URL(string: "brainnotes://page/people/alex-rivera")))
        XCTAssertNotNil(onboardingApp.pendingPageDeepLink)

        await onboardingApp.start(router: onboardingRouter)
        XCTAssertEqual(onboardingApp.phase, .needsSignIn)
        XCTAssertNil(onboardingApp.pendingPageDeepLink, "pending link dropped during onboarding")

        // 2. Arrives while launch is verifying, then user switches repos -> dropped on repo switch.
        env.cleanUp()
        env = try OnboardingEnvironment(signedIn: true)
        env.transport.holdUser()
        let switchApp = AppModel(options: LaunchOptions(), sessions: env.sessions, defaults: env.defaults, webSession: env.webSession)
        models.append(switchApp)
        let switchRouter = Router(usesStack: false)
        await switchApp.start(router: switchRouter)
        switchApp.handleOpenURL(try XCTUnwrap(URL(string: "brainnotes://page/people/alex-rivera")))
        XCTAssertNotNil(switchApp.pendingPageDeepLink)

        env.transport.releaseUser()
        await switchApp.changeNotesRepository()
        XCTAssertNil(switchApp.pendingPageDeepLink, "pending link dropped when switching repositories")
    }

    func testCopyNoteLinkAndEditorZoomPersistence() async throws {
        let (app, _) = try await makeDemoApp(usesStack: false)
        let copied = app.copyNoteLink(for: "people/alex-rivera.md")
        XCTAssertEqual(copied?.absoluteString, "https://brain-notes-app.vercel.app/open#people/alex-rivera")
        XCTAssertEqual(app.deepLinkNotice, String(localized: "Link copied"))

        // Editor zoom clamps to [0.75, 2.50] and persists in defaults.
        XCTAssertEqual(app.editorZoomScale, 1.0, accuracy: 0.001)
        app.zoomInEditor()
        XCTAssertEqual(app.editorZoomScale, 1.10, accuracy: 0.001)
        app.setEditorZoomScale(5.0)
        XCTAssertEqual(app.editorZoomScale, AppModel.maxEditorZoomScale, accuracy: 0.001)
        app.setEditorZoomScale(0.1)
        XCTAssertEqual(app.editorZoomScale, AppModel.minEditorZoomScale, accuracy: 0.001)
        app.setEditorZoomScale(1.3)

        let reloaded = AppModel(options: LaunchOptions(), sessions: env.sessions, defaults: env.defaults, webSession: env.webSession)
        XCTAssertEqual(reloaded.editorZoomScale, 1.3, accuracy: 0.001)
        reloaded.resetEditorZoom()
        XCTAssertEqual(reloaded.editorZoomScale, 1.0, accuracy: 0.001)
    }

    // MARK: Zero-knowledge Universal Links (NSUserActivityTypeBrowsingWeb)

    func testUniversalLinkViaUserActivityOpensNestedAndHebrewNotesOnMacAndPhone() async throws {
        let (app, router) = try await makeDemoApp(usesStack: false)
        let session = try XCTUnwrap(app.session)
        let nestedPath = "projects/team/roadmap.md"
        let hebrewPath = "עברית/סודות-ועקרונות.md"
        try session.store.save(path: nestedPath, text: "# Product Roadmap\nUniversal link test.\n")
        try session.store.save(path: hebrewPath, text: "# סודות ועקרונות\n")
        await app.reloadLists()

        let nestedActivity = NSUserActivity(activityType: NSUserActivityTypeBrowsingWeb)
        nestedActivity.webpageURL = try XCTUnwrap(URL(string: "https://brain-notes-app.vercel.app/open#projects/team/roadmap"))
        app.handleUserActivity(nestedActivity)
        // Simulate SwiftUI firing both .onContinueUserActivity and .onOpenURL for the same tap.
        app.handleOpenURL(try XCTUnwrap(nestedActivity.webpageURL))

        await waitUntil("Universal Link opened nested note on Mac") {
            router.detail == .note(nestedPath)
        }
        XCTAssertEqual(router.content, .folder("projects/team"))
        XCTAssertTrue(app.expandedSidebarFolders.contains("projects"))
        XCTAssertTrue(env.transport.requests.isEmpty)

        let hebrewActivity = NSUserActivity(activityType: NSUserActivityTypeBrowsingWeb)
        hebrewActivity.webpageURL = try XCTUnwrap(NoteDeepLink.universalURL(forPath: hebrewPath))
        app.handleUserActivity(hebrewActivity)

        await waitUntil("Universal Link opened Hebrew note") {
            router.detail == .note(hebrewPath)
        }
        XCTAssertNil(app.deepLinkNotice)
    }

    func testUniversalLinkRejectsBadHostsQueriesAndNeverTriggersSetup() async throws {
        let (app, router) = try await makeDemoApp(usesStack: true)

        let badURLs = [
            "http://brain-notes-app.vercel.app/open#people/alex-rivera",
            "https://evil.example/open#people/alex-rivera",
            "https://brain-notes-app.vercel.app/open?x=1#people/alex-rivera",
            "https://brain-notes-app.vercel.app/open#../secret",
            "https://brain-notes-app.vercel.app/open#private/secret",
            "https://brain-notes-app.vercel.app/page/people/alex-rivera",
            "https://brain-notes-app.vercel.app/setup",
        ]
        for raw in badURLs {
            let activity = NSUserActivity(activityType: NSUserActivityTypeBrowsingWeb)
            activity.webpageURL = URL(string: raw)
            app.handleUserActivity(activity)
            activity.invalidate()
        }

        // Wrong activity type is ignored even with a valid URL.
        let nonWeb = NSUserActivity(activityType: "com.example.other")
        nonWeb.webpageURL = URL(string: "https://brain-notes-app.vercel.app/open#people/alex-rivera")
        app.handleUserActivity(nonWeb)
        nonWeb.invalidate()

        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(router.path.isEmpty)
        XCTAssertNil(app.pendingPageDeepLink)
        XCTAssertNil(app.deepLinkNotice)
        XCTAssertTrue(env.transport.requests.isEmpty)

        // Missing note via Universal Link shows quiet notice with zero GitHub requests.
        let missing = NSUserActivity(activityType: NSUserActivityTypeBrowsingWeb)
        missing.webpageURL = URL(string: "https://brain-notes-app.vercel.app/open#people/does-not-exist")
        app.handleUserActivity(missing)

        await waitUntil("Universal Link missing notice") { app.deepLinkNotice != nil }
        XCTAssertEqual(app.deepLinkNotice, String(localized: "That note isn’t in this repo"))
        XCTAssertTrue(env.transport.requests.isEmpty)
    }
}
