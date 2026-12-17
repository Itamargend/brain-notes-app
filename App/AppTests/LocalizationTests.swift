import BrainNotesKit
import Foundation
import SwiftUI
import XCTest
@testable import BrainNotes

#if os(macOS)
import AppKit
#endif

/// Automated audit of `App/Resources/Localizable.xcstrings` and runtime Hebrew (`he`) bundle rendering.
@MainActor
final class LocalizationTests: XCTestCase {
    private static var catalogURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // AppTests
            .deletingLastPathComponent() // App
            .appendingPathComponent("Resources/Localizable.xcstrings")
    }

    private static var hebrewBundle: Bundle? {
        guard let path = Bundle.main.path(forResource: "he", ofType: "lproj") else { return nil }
        return Bundle(path: path)
    }

    func testStringCatalogHas100PercentHebrewCoverageAndFormatParity() throws {
        let data = try Data(contentsOf: Self.catalogURL)
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(root["sourceLanguage"] as? String, "en")
        let strings = try XCTUnwrap(root["strings"] as? [String: [String: Any]])
        XCTAssertGreaterThan(strings.count, 350, "expected full catalog of app strings")

        let requiredHebrewPlurals: Set<String> = ["one", "two", "many", "other"]
        let specRegex = try NSRegularExpression(pattern: #"%(\d+\$)?(ll|l|h|hh|z|t|j)?[@dDuUxXoOfeEgGcCsSpaAF]"#)

        func normalizedSpecs(in text: String) -> [String] {
            let ns = text as NSString
            let matches = specRegex.matches(in: text, range: NSRange(location: 0, length: ns.length))
            return matches.map { match in
                let raw = ns.substring(with: match.range)
                return raw.replacingOccurrences(of: #"%\d+\$"#, with: "%", options: .regularExpression)
            }.sorted()
        }

        var pluralKeyCount = 0
        for (key, entry) in strings.sorted(by: { $0.key < $1.key }) {
            let locs = try XCTUnwrap(entry["localizations"] as? [String: [String: Any]], "missing localizations for \(key)")
            let enLoc = try XCTUnwrap(locs["en"], "missing English localization for \(key)")
            let heLoc = try XCTUnwrap(locs["he"], "missing Hebrew localization for \(key)")

            if let heSubs = heLoc["substitutions"] as? [String: [String: Any]] {
                pluralKeyCount += 1
                let enSubs = try XCTUnwrap(enLoc["substitutions"] as? [String: [String: Any]], "en/he substitution mismatch for \(key)")
                XCTAssertEqual(Set(enSubs.keys), Set(heSubs.keys), "substitution names differ for \(key)")
                let heUnit = try XCTUnwrap(heLoc["stringUnit"] as? [String: Any], "missing base stringUnit for \(key)")
                XCTAssertEqual(heUnit["state"] as? String, "translated", "untranslated base for \(key)")
                XCTAssertFalse((heUnit["value"] as? String ?? "").isEmpty, "empty base value for \(key)")
                for (subName, subDict) in heSubs {
                    let variations = try XCTUnwrap(subDict["variations"] as? [String: [String: Any]], "missing variations on \(key).\(subName)")
                    let plural = try XCTUnwrap(variations["plural"] as? [String: [String: Any]], "missing plural on \(key).\(subName)")
                    XCTAssertEqual(Set(plural.keys), requiredHebrewPlurals, "Hebrew 4-form plurals incomplete on \(key).\(subName)")
                    for (cat, item) in plural {
                        let su = try XCTUnwrap(item["stringUnit"] as? [String: Any], "missing stringUnit for \(key).\(subName).\(cat)")
                        XCTAssertEqual(su["state"] as? String, "translated")
                        XCTAssertFalse((su["value"] as? String ?? "").isEmpty, "empty value for \(key).\(subName).\(cat)")
                    }
                }
            } else if let heVars = heLoc["variations"] as? [String: [String: Any]],
                      let hePlural = heVars["plural"] as? [String: [String: Any]] {
                pluralKeyCount += 1
                XCTAssertEqual(Set(hePlural.keys), requiredHebrewPlurals, "Hebrew 4-form plurals incomplete for \(key)")
                for (cat, item) in hePlural {
                    let su = try XCTUnwrap(item["stringUnit"] as? [String: Any], "missing stringUnit for \(key).\(cat)")
                    XCTAssertEqual(su["state"] as? String, "translated")
                    XCTAssertFalse((su["value"] as? String ?? "").isEmpty, "empty value for \(key).\(cat)")
                }
            } else {
                let enUnit = try XCTUnwrap(enLoc["stringUnit"] as? [String: Any], "missing en stringUnit for \(key)")
                let heUnit = try XCTUnwrap(heLoc["stringUnit"] as? [String: Any], "missing he stringUnit for \(key)")
                XCTAssertEqual(heUnit["state"] as? String, "translated", "untranslated Hebrew string for \(key)")
                let enVal = try XCTUnwrap(enUnit["value"] as? String)
                let heVal = try XCTUnwrap(heUnit["value"] as? String)
                XCTAssertFalse(heVal.isEmpty, "empty Hebrew value for \(key)")
                XCTAssertEqual(
                    normalizedSpecs(in: enVal),
                    normalizedSpecs(in: heVal),
                    "format specifier mismatch for key '\(key)': EN='\(enVal)' vs HE='\(heVal)'"
                )
            }
        }
        XCTAssertGreaterThanOrEqual(pluralKeyCount, 15, "expected full set of pluralized keys")
    }

    func testCompiledHebrewBundleMatchesOfficialAppleNotesGlossaryAndPlurals() throws {
        let he = try XCTUnwrap(Self.hebrewBundle, "he.lproj must be bundled inside BrainNotes.app")

        func tr(_ key: String) -> String {
            he.localizedString(forKey: key, value: "__MISSING__", table: "Localizable")
        }

        // Official Apple Notes Hebrew glossary spot-checks
        XCTAssertEqual(tr("Notes"), "פתקים")
        XCTAssertEqual(tr("All Notes"), "כל הפתקים")
        XCTAssertEqual(tr("Folders"), "תיקיות")
        XCTAssertEqual(tr("New Folder"), "תיקיה חדשה")
        XCTAssertEqual(tr("Inbox"), "נכנסים")
        XCTAssertEqual(tr("Pinned"), "מוצמדים")
        XCTAssertEqual(tr("Sort By"), "מיון לפי")
        XCTAssertEqual(tr("Group By Date"), "קיבוץ לפי תאריך")
        XCTAssertEqual(tr("Default (Date Edited)"), "ברירת המחדל (תאריך עריכה)")
        XCTAssertEqual(tr("Date Edited"), "תאריך עריכה")
        XCTAssertEqual(tr("Date Created"), "תאריך יצירה")
        XCTAssertEqual(tr("Newest First"), "החדש ביותר תחילה")
        XCTAssertEqual(tr("Oldest First"), "הישן ביותר תחילה")
        XCTAssertEqual(tr("A to Z"), "א׳ עד ת׳")
        XCTAssertEqual(tr("Z to A"), "ת׳ עד א׳")
        XCTAssertEqual(tr("Format"), "עיצוב")
        XCTAssertEqual(tr("Title"), "כותרת")
        XCTAssertEqual(tr("Heading"), "כותרת משנית")
        XCTAssertEqual(tr("Subheading"), "תת-כותרת")
        XCTAssertEqual(tr("Body"), "גוף")
        XCTAssertEqual(tr("Monostyled"), "סגנון אחיד")
        XCTAssertEqual(tr("Checklist"), "רשימה לביצוע")
        XCTAssertEqual(tr("Table"), "טבלה")
        XCTAssertEqual(tr("Undo"), "ביטול הפעולה האחרונה")
        XCTAssertEqual(tr("Redo"), "שחזור הפעולה האחרונה")
        XCTAssertEqual(tr("delete.banner.undo"), "ביטול")
        XCTAssertEqual(tr("Hide notes when inactive"), "הסתרת פתקים כשהחלון לא פעיל")
        XCTAssertEqual(tr("Recently Deleted"), "נמחקו לאחרונה")
        XCTAssertEqual(tr("Note Info"), "פרטי פתק")
        XCTAssertEqual(tr("Find & Replace"), "חיפוש והחלפה")
        XCTAssertEqual(tr("Open in New Window"), "פתיחה בחלון חדש")
        XCTAssertEqual(tr("Export PDF…"), "ייצוא כ-PDF…")
        XCTAssertEqual(tr("Print…"), "הדפסה…")
        XCTAssertEqual(tr("Appearance"), "מראה")
        XCTAssertFalse(
            tr("Deleted notes appear here after syncing to _trash/ in your repo.").contains("מאגר"),
            "Hebrew copy should say Repo, never מאגר"
        )

        // Verify English override for internal key never leaks into English UI
        let enPath = try XCTUnwrap(Bundle.main.path(forResource: "en", ofType: "lproj"))
        let enBundle = try XCTUnwrap(Bundle(path: enPath))
        XCTAssertEqual(enBundle.localizedString(forKey: "delete.banner.undo", value: "__MISSING__", table: "Localizable"), "Undo")

        // BiDi LTR isolation inside Hebrew sentences (Foundation may also insert FSI around %@)
        let signedIn = String(format: tr("Signed in as @%@"), locale: Locale(identifier: "he"), "Itamargend")
        XCTAssertTrue(signedIn.contains("\u{2066}@"), "handle must open LTR isolate before @: \(signedIn)")
        XCTAssertTrue(signedIn.contains("Itamargend"), "handle text must be present: \(signedIn)")
        XCTAssertTrue(signedIn.contains("\u{2069}"), "handle must close LTR isolate: \(signedIn)")

        // Runtime CLDR 4-form Hebrew plural formatting (one, two, many, other)
        let heLocale = Locale(identifier: "he")
        let noteCountFmt = he.localizedString(forKey: "%lld Notes", value: nil, table: "Localizable")
        XCTAssertEqual(String(format: noteCountFmt, locale: heLocale, 1), "פתק אחד")
        XCTAssertEqual(String(format: noteCountFmt, locale: heLocale, 2), "2 פתקים")
        XCTAssertEqual(String(format: noteCountFmt, locale: heLocale, 5), "5 פתקים")
        XCTAssertEqual(String(format: noteCountFmt, locale: heLocale, 20), "20 פתקים")

        // Multi-argument substitution plural (strip Foundation's automatic FSI/PDI around %@ for readable equality)
        func stripIsolates(_ s: String) -> String {
            s.replacingOccurrences(of: "\u{2068}", with: "").replacingOccurrences(of: "\u{2069}", with: "")
        }
        let deleteInFolderFmt = he.localizedString(forKey: "Delete %lld notes in %@?", value: nil, table: "Localizable")
        XCTAssertEqual(stripIsolates(String(format: deleteInFolderFmt, locale: heLocale, 1, "אישי")), "למחוק פתק אחד בתיקיה ״אישי״?")
        XCTAssertEqual(stripIsolates(String(format: deleteInFolderFmt, locale: heLocale, 2, "אישי")), "למחוק 2 פתקים בתיקיה ״אישי״?")
        XCTAssertEqual(stripIsolates(String(format: deleteInFolderFmt, locale: heLocale, 7, "אישי")), "למחוק 7 פתקים בתיקיה ״אישי״?")
    }

    #if os(macOS)
    /// Renders key screens in Hebrew RTL into `/tmp/bn-hebrew-screenshots/` when `BN_CAPTURE_HEBREW_SHOTS=1`
    /// so we can visually inspect RTL layout, chevrons, BiDi isolation, Undo/Redo toolbar, and Settings.
    func testCaptureHebrewRTLScreenshots() async throws {
        guard ProcessInfo.processInfo.environment["BN_CAPTURE_HEBREW_SHOTS"] == "1" else { return }

        let outDir = URL(fileURLWithPath: "/tmp/bn-hebrew-screenshots", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let heLocale = Locale(identifier: "he")

        func capture<V: View>(_ view: V, name: String, size: NSSize) async throws {
            let wrapped = view
                .environment(\.locale, heLocale)
                .environment(\.layoutDirection, .rightToLeft)
                .preferredColorScheme(.dark)
                .frame(width: size.width, height: size.height)
                .background(Color(nsColor: .windowBackgroundColor))
            let host = NSHostingController(rootView: wrapped)
            let window = NSWindow(contentViewController: host)
            window.setContentSize(size)
            window.appearance = NSAppearance(named: .darkAqua)
            window.backgroundColor = NSColor(red: 0.11, green: 0.11, blue: 0.12, alpha: 1)
            window.makeKeyAndOrderFront(nil)
            window.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(350))
            window.displayIfNeeded()
            guard let contentView = window.contentView,
                  let rep = contentView.bitmapImageRepForCachingDisplay(in: contentView.bounds) else {
                XCTFail("could not capture \(name)")
                return
            }
            contentView.cacheDisplay(in: contentView.bounds, to: rep)
            let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            try png.write(to: outDir.appendingPathComponent("\(name).png"))
            window.close()
        }

        // 1. Welcome screen
        let welcomeApp = AppModel(options: LaunchOptions(arguments: ["-BNDemoFixtures", "-BNScreen", "welcome"], environment: [:]))
        let welcomeRouter = Router(usesStack: false)
        await welcomeApp.start(router: welcomeRouter)
        try await capture(
            RootView().environment(welcomeApp).environment(welcomeRouter),
            name: "01-welcome-he",
            size: NSSize(width: 900, height: 680)
        )

        // 2. Choose Notes sheet
        let chooseApp = AppModel(options: LaunchOptions(arguments: ["-BNDemoFixtures", "-BNScreen", "choose"], environment: [:]))
        let chooseRouter = Router(usesStack: false)
        await chooseApp.start(router: chooseRouter)
        try await capture(
            ChooseNotesView().environment(chooseApp).environment(chooseRouter).tint(Color("AccentColor")),
            name: "02-choose-notes-he",
            size: NSSize(width: 480, height: 560)
        )

        // 3. Main 3-column split view with expanded folder, mixed Hebrew/English notes, and Undo/Redo toolbar
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("bn-he-shots-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let fixtures: [(path: String, text: String)] = [
            ("עבודה/פרויקטים/סיכום.md", "---\npinned: true\n---\n# סיכום רבעוני | Q4 Review\nהחלטות מרכזיות לפגישה הקרובה עם הצוות.\n\n- [ ] לשלוח מצגת\n- [x] לאשר תקציב\n"),
            ("עבודה/פגישת-צוות.md", "# פגישת צוות שבועית\nעברית ואנגלית ביחד: Deploy v1.3 to TestFlight.\n"),
            ("עבודה/architecture.md", "# Architecture Notes\nZero-knowledge sync directly with GitHub.\n"),
            ("_inbox/רעיון-מהיר.md", "# רעיון מהיר\nתזכורת לבדוק את המהירות באייפון.\n"),
        ]
        let session = try await BrainSession.demo(fixtures: fixtures, baseFolder: tmp)
        let mainApp = AppModel(options: LaunchOptions(arguments: ["-BNDemoFixtures"], environment: [:]))
        let mainRouter = Router(usesStack: false)
        await mainApp.start(session: session, router: mainRouter)
        mainApp.expandedSidebarFolders.insert("עבודה")
        mainRouter.open(.folder("עבודה"))
        mainRouter.open(.note("עבודה/פגישת-צוות.md"))
        try await capture(
            RootView().environment(mainApp).environment(mainRouter),
            name: "03-split-view-he",
            size: NSSize(width: 1180, height: 740)
        )

        // 4. Settings (including macOS Privacy toggle)
        try await capture(
            SettingsView().environment(mainApp).environment(mainRouter),
            name: "04-settings-he",
            size: NSSize(width: 560, height: 680)
        )

        // 5. Format Popover & Link Sheet & Delete Undo Banner
        let bridge = EditorBridge()
        bridge.activeFormat.isBold = true
        bridge.activeFormat.block = .heading
        try await capture(
            VStack(spacing: 24) {
                FormatPopoverView(bridge: bridge, perform: { _ in })
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                BlackHoleUndoBanner(count: 3, undo: {}, dismiss: {})
                    .frame(width: 340)
            }
            .padding(24),
            name: "05-format-and-banner-he",
            size: NSSize(width: 440, height: 520)
        )

        // 6. Link Editor Sheet
        try await capture(
            LinkEditorSheet(
                draft: EditorBridge.LinkDraft(existing: nil, initialTitle: "קישור חשוב", initialDestination: ""),
                currentNotePath: nil,
                onApply: { _, _, _, _ in },
                onRemove: { _ in }
            )
            .environment(mainApp),
            name: "06-link-sheet-he",
            size: NSSize(width: 400, height: 340)
        )
    }
    #endif
}
