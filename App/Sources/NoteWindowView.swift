import BrainNotesKit
import SwiftUI

/// Payload identifying a single note opened in its own macOS window.
struct NoteWindowPayload: Codable, Hashable, Sendable {
    var path: String
}

#if os(macOS)
/// Standalone macOS window displaying one note (and any wiki-linked notes navigated from within it).
/// Automatically closes when the user signs out, switches repositories, enters onboarding, or hits a repo issue.
struct DetachedNoteWindowView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismissWindow) private var dismissWindow
    let payload: NoteWindowPayload?
    @State private var windowRouter = Router(usesStack: true)

    private var shouldDismiss: Bool {
        payload == nil
            || app.session == nil
            || app.repoIssue != nil
            || app.showsOnboarding
            || app.phase != .ready
    }

    var body: some View {
        Group {
            if let payload, !shouldDismiss {
                NavigationStack(path: $windowRouter.path) {
                    NoteScreen(path: payload.path, startEditing: false, isDetachedWindow: true)
                        .navigationDestination(for: Route.self) { route in
                            if case let .note(linkedPath) = route {
                                NoteScreen(path: linkedPath, startEditing: false, isDetachedWindow: true)
                                    .id(route)
                            } else {
                                RouteScreen(route: route).id(route)
                            }
                        }
                }
                .environment(windowRouter)
                .frame(minWidth: 420, minHeight: 380)
            } else {
                Color.clear
            }
        }
        .onAppear {
            if shouldDismiss { dismissWindow() }
        }
        .onChange(of: shouldDismiss) { _, dismissNow in
            if dismissNow { dismissWindow() }
        }
    }
}
#endif
