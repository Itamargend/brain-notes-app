import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
#if canImport(AppKit)
import AppKit
#endif

/// Device-local appearance preference on iPhone and iPad (`System`, `Light`, `Dark`).
enum AppAppearance: String, CaseIterable, Sendable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }

    var label: String {
        switch self {
        case .system: String(localized: "System")
        case .light: String(localized: "Light")
        case .dark: String(localized: "Dark")
        }
    }
}

/// Which column a surface belongs to. On iOS Dark Mode uses OLED true-black while Light Mode uses native light Apple Notes surfaces.
enum BrainSurface {
    case sidebar, list, editor

    #if os(macOS)
    var macRole: MacNotesPalette.Role {
        switch self {
        case .sidebar: .sidebar
        case .list: .list
        case .editor: .editor
        }
    }
    #endif
}

// MARK: - Surfaces

/// Adaptive surfaces for iPhone/iPad and Mac.
/// - iPhone/iPad: OLED true-black in Dark Mode; clean Apple Notes white paper & light grouped cards in Light Mode.
/// - Mac: follows system appearance with Apple Notes charcoal in Dark Mode and native light pages in Light Mode.
enum BrainChrome {
    #if os(iOS)
    /// Dynamic editor paper surface: true black in Dark Mode, pure white (`systemBackground`) in Light Mode.
    static let iosEditorCanvasUI = UIColor { traits in
        traits.userInterfaceStyle == .dark ? .black : .systemBackground
    }

    /// Dynamic grouped list surface: true black in Dark Mode, Apple Notes light grouped grey in Light Mode.
    static let iosGroupedCanvasUI = UIColor { traits in
        traits.userInterfaceStyle == .dark ? .black : .systemGroupedBackground
    }

    static var canvas: Color { Color(uiColor: iosEditorCanvasUI) }
    static var groupedCanvas: Color { Color(uiColor: iosGroupedCanvasUI) }
    #endif

    /// Call once at launch so UIKit scroll views match SwiftUI on iOS/iPadOS in both Light and Dark modes.
    @MainActor
    static func applySystemAppearances() {
        #if os(iOS)
        UITableView.appearance().backgroundColor = iosGroupedCanvasUI
        UICollectionView.appearance().backgroundColor = iosGroupedCanvasUI
        UITextView.appearance().backgroundColor = iosEditorCanvasUI
        UINavigationBar.appearance().isTranslucent = true
        #endif
    }
}

#if os(macOS)
/// Apple Notes' dark columns, measured from the Mac reference, and the light pages beside them.
/// Sidebar is the lighter column in the dark, and the slightly gray one in the light. The list sits
/// between that and the editor page.
///
/// SwiftUI reads `ColorScheme` and AppKit reads the view's own appearance. A named dynamic `NSColor`
/// can resolve against the app's appearance instead of the window's, which paints a dark page under
/// light text (or the reverse) and the words disappear.
enum MacNotesPalette {
    enum Role { case sidebar, list, editor }

    static func color(_ role: Role, _ scheme: ColorScheme) -> Color {
        let dark = scheme == .dark
        switch role {
        case .sidebar: return rgb(dark ? 40 : 236, dark ? 40 : 236, dark ? 39 : 236)
        case .list: return rgb(dark ? 31 : 246, dark ? 31 : 246, dark ? 31 : 247)
        case .editor: return rgb(dark ? 30 : 255, dark ? 30 : 255, dark ? 30 : 255)
        }
    }

    static func nsColor(_ role: Role, _ appearance: NSAppearance) -> NSColor {
        let dark = appearance.bestMatch(from: [.darkAqua, .aqua]) != .aqua
        switch role {
        case .sidebar: return srgb(dark ? 40 : 236, dark ? 40 : 236, dark ? 39 : 236)
        case .list: return srgb(dark ? 31 : 246, dark ? 31 : 246, dark ? 31 : 247)
        case .editor: return srgb(dark ? 30 : 255, dark ? 30 : 255, dark ? 30 : 255)
        }
    }

    /// The editor page, matched to the scroll view's appearance at the moment it is in a window.
    @MainActor
    static func paintEditor(in scroll: NSScrollView) {
        let color = nsColor(.editor, scroll.effectiveAppearance)
        scroll.drawsBackground = true
        scroll.backgroundColor = color
        guard let view = scroll.documentView as? NSTextView else { return }
        view.drawsBackground = true
        view.backgroundColor = color
    }

    private static func rgb(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) -> Color {
        Color(red: red / 255, green: green / 255, blue: blue / 255)
    }

    private static func srgb(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) -> NSColor {
        NSColor(srgbRed: red / 255, green: green / 255, blue: blue / 255, alpha: 1)
    }
}

/// Fill and type from one scheme. A sidebar list was painting light-mode black onto the charcoal page.
private struct MacSurfaceModifier: ViewModifier {
    var surface: BrainSurface
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content
            .scrollContentBackground(.hidden)
            .background(MacNotesPalette.color(surface.macRole, scheme).ignoresSafeArea())
            .foregroundStyle(scheme == .dark ? Color.white : Color.primary)
            .background(MacListAppearance(dark: scheme == .dark))
    }
}

/// Source-list labels follow the AppKit appearance. Pin it to the same scheme as the fill.
private struct MacListAppearance: NSViewRepresentable {
    var dark: Bool

    func makeNSView(context: Context) -> NSView { NSView(frame: .zero) }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let root = nsView.superview else { return }
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        var pending: [(NSView, Int)] = [(root, 0)]
        while let (view, depth) = pending.popLast() {
            if depth > 12 { continue }
            if view is NSScrollView || view is NSTableView {
                view.appearance = appearance
            }
            for child in view.subviews {
                pending.append((child, depth + 1))
            }
        }
    }
}
#endif

extension View {
    /// iOS: adaptive editor/grouped surface. Mac: the Notes surface for this column, matched to the text's color scheme.
    @ViewBuilder
    func brainSurface(_ surface: BrainSurface) -> some View {
        #if os(iOS)
        switch surface {
        case .editor:
            self.background(BrainChrome.canvas)
        case .sidebar, .list:
            self.background(BrainChrome.groupedCanvas)
        }
        #else
        self.modifier(MacSurfaceModifier(surface: surface))
        #endif
    }

    /// Root chrome wrapper: adaptive canvas on iOS (true black in Dark Mode, native light paper in Light Mode).
    @ViewBuilder
    func brainBlackChrome() -> some View {
        #if os(iOS)
        self
            .background(BrainChrome.canvas.ignoresSafeArea())
        #else
        self
        #endif
    }

    /// Grouped list surface: OLED true-black in Dark Mode and Apple Notes light grouped canvas in Light Mode on iOS;
    /// Mac uses `MacNotesPalette.list`.
    @ViewBuilder
    func brainBlackList() -> some View {
        #if os(iOS)
        self
            .scrollContentBackground(.hidden)
            .background(BrainChrome.groupedCanvas)
        #else
        self.modifier(MacSurfaceModifier(surface: .list))
        #endif
    }
}
