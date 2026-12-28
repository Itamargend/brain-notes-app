import SwiftUI

#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// Identifies the sheet's repository while it is up, so a missing or switched vault never leaves a blank sheet behind.
struct AgentSetupSheet: Identifiable, Hashable {
    let repoSlug: String
    var id: String { repoSlug }
}

/// The single home of the hosted setup guide URL. Moving this to a custom Inkwell domain later is a one-line change.
enum AgentSetupPrompt {
    static let setupGuideURLString = "https://raw.githubusercontent.com/maxilvn/brain-notes-app/main/setup.md"

    static func text(repoSlug: String) -> String {
        """
        Connect my Inkwell vault (\(repoSlug) on GitHub) as our shared memory and notes home.
        Read \(setupGuideURLString) and walk me through setup step by step.
        """
    }
}

/// Small copy-first sheet shown after a vault connects and available again from Settings.
struct AgentSetupView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false
    @State private var hasCopied = false

    let repoSlug: String

    private var prompt: String {
        AgentSetupPrompt.text(repoSlug: repoSlug)
    }

    var body: some View {
        VStack(spacing: 20) {
            VStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                Text("Connect Agent")
                    .font(.title2.bold())
                Text("Paste into Claude, ChatGPT, Cursor, Devin, or any agent with GitHub access")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text(verbatim: prompt)
                .font(.system(.callout, design: .monospaced))
                .multilineTextAlignment(.leading)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .background(.fill.tertiary, in: .rect(cornerRadius: 16, style: .continuous))
                .accessibilityIdentifier("agentSetup.prompt")

            VStack(spacing: 12) {
                Button(action: copyPrompt) {
                    Label(copied ? LocalizedStringKey("Copied") : LocalizedStringKey("Copy Prompt"), systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(.onboarding(.accent))
                .keyboardShortcut(.defaultAction)
                .accessibilityIdentifier("agentSetup.copy")

                Button(hasCopied ? LocalizedStringKey("Done") : LocalizedStringKey("Skip")) {
                    dismiss()
                }
                .buttonStyle(.onboarding(.quiet))
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("agentSetup.done")
            }
        }
        .padding(28)
        .frame(maxWidth: 460)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("agentSetup.view")
    }

    private func copyPrompt() {
        if app.usesSystemClipboard {
            #if os(iOS)
            UIPasteboard.general.string = prompt
            #else
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(prompt, forType: .string)
            #endif
        }
        copied = true
        hasCopied = true
        #if os(iOS)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        #endif
        Task {
            try? await Task.sleep(for: .seconds(2))
            copied = false
        }
    }
}
