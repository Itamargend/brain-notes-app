import BrainMerge
import BrainNotesKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let brainDragPayload = UTType(exportedAs: "com.itamargendelman.brainnotes.drag-payload")
}

/// Internal drag-and-drop payload for moving notes into folders or reparenting folders.
enum BrainDragPayload: Codable, Sendable, Equatable, Transferable {
    case notes([String])
    case folder(String)

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .brainDragPayload)
    }
}

/// Validates and reads dropped external `.md` / `.markdown` / `.txt` files safely (rejecting symlinks,
/// directories, non-UTF-8 binaries, and files larger than `maxNoteBytes`).
enum ExternalNoteFileReader {
    static let allowedExtensions: Set<String> = ["md", "markdown", "txt"]

    struct ReadResult: Sendable {
        var files: [(name: String, text: String)] = []
        var skippedTooLarge = 0
        var skippedUnsupported = 0
    }

    nonisolated static func readValidatedFiles(from urls: [URL]) -> ReadResult {
        var result = ReadResult()
        for url in urls {
            guard url.isFileURL else {
                result.skippedUnsupported += 1
                continue
            }
            let accessed = url.startAccessingSecurityScopedResource()
            defer {
                if accessed { url.stopAccessingSecurityScopedResource() }
            }
            let ext = url.pathExtension.lowercased()
            guard allowedExtensions.contains(ext) else {
                result.skippedUnsupported += 1
                continue
            }
            guard let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey]),
                  values.isSymbolicLink != true,
                  values.isRegularFile == true else {
                result.skippedUnsupported += 1
                continue
            }
            if let size = values.fileSize, size > maxNoteBytes {
                result.skippedTooLarge += 1
                continue
            }
            guard let data = try? Data(contentsOf: url, options: [.mappedIfSafe]) else {
                result.skippedUnsupported += 1
                continue
            }
            guard data.count <= maxNoteBytes else {
                result.skippedTooLarge += 1
                continue
            }
            guard let text = String(data: data, encoding: .utf8) else {
                result.skippedUnsupported += 1
                continue
            }
            let stem = url.deletingPathExtension().lastPathComponent
            result.files.append((name: stem, text: text))
        }
        return result
    }
}

/// Reusable drop target for folders, Inbox, and top-level Notes:
/// accepts internal note/folder drags AND external `.md` / `.txt` file drops from Finder/Files.
struct BrainFolderDropModifier: ViewModifier {
    @Environment(AppModel.self) private var app
    let destinationFolder: String
    let allowsNoteDrop: Bool
    let allowsFolderDrop: Bool
    let allowsExternalFileDrop: Bool
    var cornerRadius: CGFloat = 8

    @State private var isInternalDropTargeted = false
    @State private var isFileDropTargeted = false

    private var isTargeted: Bool {
        isInternalDropTargeted || isFileDropTargeted
    }

    func body(content: Content) -> some View {
        content
            .overlay {
                if isTargeted {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(Color.accentColor, lineWidth: 2)
                        .allowsHitTesting(false)
                }
            }
            .dropDestination(for: BrainDragPayload.self) { items, _ in
                guard let payload = items.first else { return false }
                switch payload {
                case let .notes(paths):
                    guard allowsNoteDrop, !paths.isEmpty else { return false }
                    Task {
                        _ = await app.moveNotes(paths: paths, toFolder: destinationFolder)
                    }
                    return true
                case let .folder(sourceFolder):
                    guard allowsFolderDrop,
                          !sourceFolder.isEmpty,
                          !PathPolicy.sameLocation(sourceFolder, destinationFolder),
                          !PathPolicy.isInsideFolder(destinationFolder, folder: sourceFolder) else {
                        return false
                    }
                    let currentParent = SearchIndex.folder(of: sourceFolder)
                    guard !PathPolicy.sameLocation(currentParent, destinationFolder) else { return false }
                    Task {
                        _ = await app.moveFolderResult(path: sourceFolder, into: destinationFolder)
                    }
                    return true
                }
            } isTargeted: { targeted in
                isInternalDropTargeted = targeted
            }
            .dropDestination(for: URL.self) { urls, _ in
                guard allowsExternalFileDrop else { return false }
                let fileURLs = urls.filter(\.isFileURL)
                guard !fileURLs.isEmpty else { return false }
                Task {
                    _ = await app.importExternalFiles(urls: fileURLs, intoFolder: destinationFolder)
                }
                return true
            } isTargeted: { targeted in
                isFileDropTargeted = targeted
            }
    }
}

extension View {
    func brainFolderDropTarget(
        destinationFolder: String,
        allowsNoteDrop: Bool = true,
        allowsFolderDrop: Bool = true,
        allowsExternalFileDrop: Bool = true,
        cornerRadius: CGFloat = 8
    ) -> some View {
        modifier(BrainFolderDropModifier(
            destinationFolder: destinationFolder,
            allowsNoteDrop: allowsNoteDrop,
            allowsFolderDrop: allowsFolderDrop,
            allowsExternalFileDrop: allowsExternalFileDrop,
            cornerRadius: cornerRadius
        ))
    }
}
