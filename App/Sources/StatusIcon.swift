import BrainNotesKit
import SwiftUI

/// What a status icon says. Plain data, so a test can go through every state.
struct StatusBadge: Equatable {
    enum Tone: Equatable {
        case good, waiting, moving, quiet, problem

        var color: Color {
            switch self {
            case .good: .green
            case .waiting: .orange
            case .moving: .accentColor
            case .quiet: .secondary
            case .problem: .red
            }
        }
    }

    var symbol: String
    var tone: Tone
    /// A few words: what VoiceOver says, and the top line of the detail.
    var title: String
    /// One sentence, shown on a tap.
    var detail: String
    /// Moving right now: shown as a spinner.
    var isBusy = false

    /// One note, on its own screen.
    static func note(status: NoteSyncStatus, offline: Bool, saveFailed: Bool, isNew: Bool) -> StatusBadge {
        if saveFailed {
            return StatusBadge(symbol: "exclamationmark.triangle.fill", tone: .problem, title: String(localized: "Couldn't save"),
                               detail: String(localized: "Couldn't save on this device. Keep this screen open and free up some space."))
        }
        if isNew {
            return StatusBadge(symbol: "circle.dashed", tone: .waiting, title: String(localized: "Not saved yet"),
                               detail: String(localized: "A new note starts existing with its first text."))
        }
        switch status {
        case .needsAttention:
            return StatusBadge(symbol: "exclamationmark.circle.fill", tone: .problem, title: status.label,
                               detail: String(localized: "This note hasn't reached GitHub as it is. See Needs attention."))
        case .savedOnDevice:
            if offline {
                return StatusBadge(symbol: "wifi.slash", tone: .waiting, title: String(localized: "Offline"),
                                   detail: String(localized: "Saved on this device. It goes to GitHub when you're back online."))
            }
            return StatusBadge(symbol: "arrow.up.circle", tone: .waiting, title: status.label,
                               detail: String(localized: "Saved on this device, and waiting to go to GitHub."))
        case .syncing:
            return StatusBadge(symbol: "arrow.triangle.2.circlepath", tone: .moving, title: status.label,
                               detail: String(localized: "On its way to GitHub."), isBusy: true)
        case .synced:
            if offline {
                return StatusBadge(symbol: "wifi.slash", tone: .quiet, title: String(localized: "Offline"),
                                   detail: String(localized: "Nothing to send. Changes on GitHub come down when you're back online."))
            }
            return StatusBadge(symbol: "checkmark.circle", tone: .good, title: status.label,
                               detail: String(localized: "The same here and on GitHub."))
        }
    }

    /// The whole device, on the home screen.
    static func sync(_ snapshot: SyncSnapshot, now: Date) -> StatusBadge {
        let suffix = snapshot.unsynced > 0 ? String(localized: " · \(snapshot.unsynced) unsynced") : ""
        func working(_ title: String) -> StatusBadge {
            StatusBadge(symbol: "arrow.triangle.2.circlepath", tone: .moving, title: title, detail: String(localized: "Comparing this device with GitHub."), isBusy: true)
        }
        switch snapshot.state {
        case .idle:
            if snapshot.unsyncedTooLong(now: now) {
                return StatusBadge(symbol: "exclamationmark.circle.fill", tone: .problem, title: String(localized: "Unsynced for over a day"),
                                   detail: String(localized: "Some notes have been waiting to go to GitHub for more than a day."))
            }
            if snapshot.unsynced > 0 {
                return StatusBadge(symbol: "arrow.up.circle", tone: .waiting, title: String(localized: "\(snapshot.unsynced) unsynced"),
                                   detail: String(localized: "Saved on this device, and waiting to go to GitHub."))
            }
            return StatusBadge(symbol: "checkmark.circle", tone: .good, title: String(localized: "Synced"), detail: String(localized: "Everything here is on GitHub too."))
        case .checking: return working(String(localized: "Checking"))
        case .pulling: return working(String(localized: "Getting changes"))
        case .merging: return working(String(localized: "Merging"))
        case .applying: return working(String(localized: "Updating"))
        case .pushing: return working(String(localized: "Sending"))
        case .verifying: return working(String(localized: "Verifying"))
        case let .firstSync(phase):
            switch phase {
            case .downloading: return working(String(localized: "Downloading notes"))
            case let .verifying(done, total): return working(String(localized: "Checking \(done) of \(total)"))
            case let .indexing(done, total): return working(String(localized: "Indexing \(done) of \(total)"))
            }
        case let .needsAttention(n):
            return StatusBadge(symbol: "exclamationmark.circle.fill", tone: .problem, title: String(localized: "\(n) needs attention") + suffix,
                               detail: String(localized: "Some notes need a decision from you."))
        case .signedOut:
            return StatusBadge(symbol: "person.crop.circle.badge.exclamationmark", tone: .problem, title: String(localized: "Sign in again"),
                               detail: String(localized: "GitHub stopped accepting this sign-in. Your notes stay on this device."))
        case .paused(.user):
            return StatusBadge(symbol: "pause.circle", tone: .quiet, title: String(localized: "Sync paused"), detail: String(localized: "You paused sync in Settings."))
        case let .paused(.rateLimited(until)):
            let title = until.map { String(localized: "Sync paused until \($0.formatted(date: .omitted, time: .shortened))") } ?? String(localized: "Sync paused for now")
            return StatusBadge(symbol: "pause.circle", tone: .quiet, title: title, detail: String(localized: "GitHub asked the app to wait. It carries on by itself."))
        case .offline:
            return StatusBadge(symbol: "wifi.slash", tone: .quiet, title: String(localized: "Offline") + suffix,
                               detail: String(localized: "Changes stay on this device and go to GitHub when you're back online."))
        case .retrying:
            return StatusBadge(symbol: "clock.arrow.circlepath", tone: .waiting, title: String(localized: "Trying again soon") + suffix,
                               detail: String(localized: "GitHub didn't answer. The app tries again by itself."))
        case .accessLost:
            return StatusBadge(symbol: "lock.slash", tone: .problem, title: String(localized: "Can't reach your notes"),
                               detail: String(localized: "Brain Notes no longer has access to these notes on GitHub. Choose your notes again in Settings."))
        case .installationTruncated:
            return StatusBadge(symbol: "exclamationmark.triangle.fill", tone: .problem, title: String(localized: "Too many repositories"),
                               detail: DiscoveryResult.localizedTruncatedMessage)
        case .publicRepo:
            return StatusBadge(symbol: "lock.trianglebadge.exclamationmark", tone: .problem, title: String(localized: "Private notes only"),
                               detail: RepoTarget.localizedPublicRepoMessage)
        case let .accountMismatch(login):
            return StatusBadge(symbol: "person.crop.circle.badge.xmark", tone: .problem, title: String(localized: "Different GitHub account"),
                               detail: AppModel.accountMismatchMessage(login: login))
        case let .accountCheckFailed(unauthorized):
            return StatusBadge(symbol: "person.crop.circle.badge.exclamationmark", tone: .problem, title: String(localized: "Verify your GitHub account"),
                               detail: unauthorized
                                   ? String(localized: "GitHub didn’t accept this sign-in. Sign in again or try again to confirm your account.")
                                   : AppModel.accountCheckFailedMessage)
        case let .repoTooLarge(limit):
            return StatusBadge(symbol: "exclamationmark.triangle.fill", tone: .problem, title: String(localized: "Notes space too large"),
                               detail: limit.localizedMessage)
        }
    }
}

/// What can be done about a status, offered in its detail.
struct StatusAction {
    let title: String
    let perform: () -> Void
}

/// A small icon in the navigation bar: words only for VoiceOver, and on a tap.
struct StatusIconButton<Extra: View>: View {
    let badge: StatusBadge
    let identifier: String
    var action: StatusAction?
    @ViewBuilder let extra: () -> Extra
    @State private var showsDetail = false
    /// Runs once the detail has gone: a sheet asked for while a popover is up is refused.
    @State private var afterClosing: (() -> Void)?

    var body: some View {
        Button {
            showsDetail = true
        } label: {
            Group {
                if badge.isBusy {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: badge.symbol).foregroundStyle(badge.tone.color)
                }
            }
            .frame(width: 28, height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(badge.title)
        .accessibilityHint("Shows what this means")
        .accessibilityIdentifier(identifier)
        // Not the popover's `onDisappear`: on a Mac that doesn't run when it closes.
        .onChange(of: showsDetail) { _, shown in
            guard !shown, let then = afterClosing else { return }
            afterClosing = nil
            Task {
                // The time the popover takes to go.
                try? await Task.sleep(for: .milliseconds(350))
                then()
            }
        }
        .popover(isPresented: $showsDetail) {
            VStack(alignment: .leading, spacing: 8) {
                Label(badge.title, systemImage: badge.symbol)
                    .font(.headline)
                    .foregroundStyle(badge.tone == .problem ? AnyShapeStyle(.red) : AnyShapeStyle(.primary))
                Text(badge.detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                extra()
                if let action {
                    Button(action.title) {
                        afterClosing = action.perform
                        showsDetail = false
                    }
                    .font(.subheadline.weight(.semibold))
                    .accessibilityIdentifier(identifier + ".action")
                }
            }
            .padding(16)
            .frame(width: 280, alignment: .leading)
            // A container, so that its button keeps an identifier of its own.
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(identifier + ".detail")
            // A small popover on the iPhone too, not a sheet over the note.
            .presentationCompactAdaptation(.popover)
        }
    }
}

extension ToolbarItemPlacement {
    /// Top left, next to the back button.
    static var statusIcon: ToolbarItemPlacement {
        #if os(iOS)
        .topBarLeading
        #else
        .navigation
        #endif
    }
}
