import BrainNotesKit
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// The small source chooser behind the editor's paperclip: a photo from the library, or an image/SVG/PDF through Files.
/// The sheet only returns bytes and a display name; importing into the vault and writing the Markdown embed stay in `NoteScreen`.
struct AttachmentInsertSheet: View {
    @Environment(\.dismiss) private var dismiss
    let onPick: (_ data: Data, _ suggestedName: String, _ fallbackExtension: String?) -> Void

    @State private var photoItem: PhotosPickerItem?
    @State private var showingFiles = false
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    PhotosPicker(selection: $photoItem, matching: .images, photoLibrary: .shared()) {
                        Label(String(localized: "Photo Library"), systemImage: "photo.on.rectangle")
                    }
                    .accessibilityIdentifier("attachment.pick-photo")

                    Button {
                        showingFiles = true
                    } label: {
                        Label(String(localized: "Choose File"), systemImage: "folder")
                    }
                    .accessibilityIdentifier("attachment.pick-file")
                } footer: {
                    Text("Images, SVGs, and PDFs are stored in the attachments folder in your notes repository.")
                }

                if let problem {
                    Section {
                        Label(problem, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle(String(localized: "Insert Attachment"))
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel")) { dismiss() }
                }
            }
        }
        .fileImporter(isPresented: $showingFiles, allowedContentTypes: [.image, .svg, .pdf], allowsMultipleSelection: false) { result in
            switch result {
            case let .success(urls):
                guard let url = urls.first else { return }
                loadFile(url)
            case let .failure(error):
                problem = error.localizedDescription
            }
        }
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            Task { await loadPhoto(item) }
        }
    }

    private func loadFile(_ url: URL) {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url, options: [.mappedIfSafe])
            pick(data, suggestedName: url.lastPathComponent, fallbackExtension: url.pathExtension)
        } catch {
            problem = error.localizedDescription
        }
    }

    private func loadPhoto(_ item: PhotosPickerItem) async {
        do {
            guard let data = try await item.loadTransferable(type: Data.self) else {
                await MainActor.run { problem = String(localized: "This photo could not be read.") }
                return
            }
            let ext = item.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
            await MainActor.run {
                pick(data, suggestedName: "Photo", fallbackExtension: ext)
            }
        } catch {
            await MainActor.run { problem = error.localizedDescription }
        }
    }

    private func pick(_ data: Data, suggestedName: String, fallbackExtension: String?) {
        problem = nil
        dismiss()
        // The sheet's dismissal and the editor's keyboard restoration are both animated; inserting on the next turn keeps
        // the text view out of UIKit's presentation transition.
        DispatchQueue.main.async {
            onPick(data, suggestedName, fallbackExtension)
        }
    }
}

/// Sheets and alerts for inserting one attachment, kept behind a single modifier because the note screen's body is
/// already large enough that nesting this machinery there makes Swift's type checker time out.
struct AttachmentEditingModifier: ViewModifier {
    let store: NoteStore?
    let appearanceColorScheme: ColorScheme?
    @Binding var isPresented: Bool
    let insertEmbed: (String) -> Void
    let restoreKeyboard: () -> Void

    @State private var problem: String?

    private var problemIsShown: Binding<Bool> {
        Binding(
            get: { problem != nil },
            set: { if !$0 { problem = nil } }
        )
    }

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $isPresented) {
                AttachmentInsertSheet(onPick: importPicked)
                    #if os(iOS)
                    .presentationDetents([.medium])
                    .presentationDragIndicator(.visible)
                    .preferredColorScheme(appearanceColorScheme)
                    #else
                    .frame(minWidth: 420, minHeight: 300)
                    #endif
                    .sheetPrivacyCover()
                    .onDisappear {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                            restoreKeyboard()
                        }
                    }
            }
            .alert(String(localized: "Attachment Could Not Be Inserted"), isPresented: problemIsShown) {
                Button(String(localized: "OK"), role: .cancel) {}
            } message: {
                Text(problem ?? "")
            }
    }

    private func importPicked(data: Data, suggestedName: String, fallbackExtension: String?) {
        guard let store else {
            problem = String(localized: "Connect your notes repository before inserting attachments.")
            return
        }
        do {
            switch try store.importAttachment(data: data, suggestedName: suggestedName, fallbackExtension: fallbackExtension) {
            case let .imported(path):
                insertEmbed(path)
            case .skippedTooLarge:
                problem = String(localized: "This attachment is too large. The limit is 64 MB.")
            case .skippedInvalid:
                problem = String(localized: "Only images and PDFs can be inserted.")
            }
        } catch {
            problem = error.localizedDescription
        }
    }
}

extension View {
    func attachmentEditing(store: NoteStore?, appearanceColorScheme: ColorScheme?, isPresented: Binding<Bool>,
                           insertEmbed: @escaping (String) -> Void, restoreKeyboard: @escaping () -> Void) -> some View {
        modifier(AttachmentEditingModifier(store: store, appearanceColorScheme: appearanceColorScheme, isPresented: isPresented,
                                           insertEmbed: insertEmbed, restoreKeyboard: restoreKeyboard))
    }
}
