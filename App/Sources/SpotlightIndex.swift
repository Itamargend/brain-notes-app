import BrainNotesKit
import CoreSpotlight
import Foundation
import UniformTypeIdentifiers
import os

/// Pure formatting and strict validation for on-device `CoreSpotlight` item and domain identifiers.
enum SpotlightIdentifiers {
    static let domainPrefix = "com.itamargendelman.brainnotes.repo."
    static let itemPrefix = "bn-note::"

    static func domainIdentifier(forRepoId repoId: Int64) -> String {
        "\(domainPrefix)\(repoId)"
    }

    static func itemIdentifier(repoId: Int64, path: String) -> String {
        "\(itemPrefix)\(repoId)::\(path)"
    }

    /// Parses and validates a Spotlight item identifier before routing to an in-app note.
    /// Rejects non-positive repo IDs, empty or traversal paths, hidden folders, and folder placeholders.
    static func parseItemIdentifier(_ identifier: String) -> (repoId: Int64, path: String)? {
        guard identifier.hasPrefix(itemPrefix) else { return nil }
        let remainder = identifier.dropFirst(itemPrefix.count)
        guard let sep = remainder.range(of: "::") else { return nil }
        let repoPart = remainder[..<sep.lowerBound]
        let pathPart = String(remainder[sep.upperBound...])
        guard !repoPart.isEmpty,
              !repoPart.hasPrefix("0"),
              repoPart.unicodeScalars.allSatisfy({ (0x30...0x39).contains($0.value) }),
              let repoId = Int64(repoPart), repoId > 0 else { return nil }
        guard !pathPart.isEmpty,
              !pathPart.hasPrefix("/"),
              !pathPart.contains("\\"),
              !pathPart.contains("\0"),
              !pathPart.split(separator: "/", omittingEmptySubsequences: false).contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }),
              PathPolicy.isVisible(pathPart),
              !FolderPlaceholder.isPlaceholder(pathPart) else {
            return nil
        }
        return (repoId, pathPart)
    }

    /// Returns true only when `note` is visible, not a folder placeholder, and its title does not contain a secret pattern.
    static func isEligibleForSpotlight(_ note: IndexedNote) -> Bool {
        PathPolicy.isVisible(note.path)
            && !FolderPlaceholder.isPlaceholder(note.path)
            && SecretScan.scan(note.title) == nil
    }

    /// Suppresses snippets that look like secrets or unclosed YAML frontmatter (`---`).
    static func safeSnippet(for note: IndexedNote) -> String {
        let snippet = note.snippet.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !snippet.isEmpty else { return "" }
        if snippet.hasPrefix("---") { return "" }
        if SecretScan.scan(snippet) != nil { return "" }
        return snippet
    }

    /// Builds a clean, YAML-free, secret-redacted Spotlight subtitle combining folder context and plain-text snippet.
    static func description(for note: IndexedNote) -> String {
        let folder = note.folder.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeFolder = SecretScan.scan(folder) == nil ? folder : ""
        let snippet = safeSnippet(for: note)
        if safeFolder.isEmpty { return snippet }
        if snippet.isEmpty { return safeFolder }
        return "\(safeFolder) — \(snippet)"
    }

    /// Keywords derived from the note's title, folder segments, and filename stem (no raw YAML or secrets).
    static func keywords(for note: IndexedNote) -> [String] {
        var out: [String] = []
        if !note.title.isEmpty, SecretScan.scan(note.title) == nil {
            out.append(note.title)
        }
        if !note.folder.isEmpty {
            if SecretScan.scan(note.folder) == nil {
                out.append(note.folder)
            }
            for segment in note.folder.split(separator: "/").map(String.init) where SecretScan.scan(segment) == nil {
                out.append(segment)
            }
        }
        let stem = ((note.path as NSString).lastPathComponent as NSString).deletingPathExtension
        if !stem.isEmpty, SecretScan.scan(stem) == nil {
            out.append(stem)
        }
        return Array(Set(out))
    }
}

/// Abstraction over `CSSearchableIndex` so unit tests never pollute the host Mac's Spotlight index.
protocol SpotlightIndexing: Sendable {
    func indexNotes(_ notes: [IndexedNote], repoId: Int64) async
    func removeNotes(paths: [String], repoId: Int64) async
    func wipeRepo(repoId: Int64) async
    func wipeAll() async
}

/// No-op indexer used in unit tests and demo launches without system side effects.
struct NoOpSpotlightIndexer: SpotlightIndexing {
    func indexNotes(_ notes: [IndexedNote], repoId: Int64) async {}
    func removeNotes(paths: [String], repoId: Int64) async {}
    func wipeRepo(repoId: Int64) async {}
    func wipeAll() async {}
}

/// Production on-device `CoreSpotlight` indexer. Strictly local to the device, opt-in per repo,
/// serialized with epoch fencing so a wipe can never race ahead of an in-flight batch, and
/// automatically cleared on Sign Out, Repo Switch, account mismatch, or toggle off.
actor SystemSpotlightIndexer: SpotlightIndexing {
    private let log = Logger(subsystem: "com.itamargendelman.brainnotes", category: "spotlight")
    private static let batchSize = 100
    private var globalEpoch: UInt64 = 0
    private var repoEpochs: [Int64: UInt64] = [:]
    private var serialTail: Task<Void, Never>?
    private var serialTailID: UInt64 = 0

    private func isStillCurrent(repoId: Int64, global: UInt64, repo: UInt64) -> Bool {
        globalEpoch == global && repoEpochs[repoId, default: 0] == repo
    }

    private func clearTailIfMatching(_ id: UInt64) {
        if serialTailID == id {
            serialTail = nil
        }
    }

    func indexNotes(_ notes: [IndexedNote], repoId: Int64) async {
        guard repoId > 0, CSSearchableIndex.isIndexingAvailable() else { return }
        let visible = notes.filter(SpotlightIdentifiers.isEligibleForSpotlight)
        guard !visible.isEmpty else { return }

        let startGlobal = globalEpoch
        let startRepo = repoEpochs[repoId, default: 0]
        let previous = serialTail
        serialTailID &+= 1
        let opID = serialTailID
        let log = self.log

        let task = Task {
            await previous?.value
            defer { Task { await self.clearTailIfMatching(opID) } }
            let domain = SpotlightIdentifiers.domainIdentifier(forRepoId: repoId)
            let index = CSSearchableIndex.default()
            var offset = 0
            while offset < visible.count {
                if Task.isCancelled { return }
                guard await self.isStillCurrent(repoId: repoId, global: startGlobal, repo: startRepo) else {
                    return
                }
                let end = min(offset + Self.batchSize, visible.count)
                let batch = visible[offset..<end].map { note -> CSSearchableItem in
                    let attrs = CSSearchableItemAttributeSet(contentType: .text)
                    attrs.title = note.title
                    attrs.displayName = note.title
                    attrs.contentDescription = SpotlightIdentifiers.description(for: note)
                    attrs.keywords = SpotlightIdentifiers.keywords(for: note)
                    attrs.contentModificationDate = note.modified
                    return CSSearchableItem(
                        uniqueIdentifier: SpotlightIdentifiers.itemIdentifier(repoId: repoId, path: note.path),
                        domainIdentifier: domain,
                        attributeSet: attrs
                    )
                }
                do {
                    try await index.indexSearchableItems(batch)
                } catch {
                    log.error("spotlight batch index failed")
                }
                offset = end
            }
        }
        serialTail = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    func removeNotes(paths: [String], repoId: Int64) async {
        guard repoId > 0, !paths.isEmpty, CSSearchableIndex.isIndexingAvailable() else { return }
        let ids = paths.map { SpotlightIdentifiers.itemIdentifier(repoId: repoId, path: $0) }
        let previous = serialTail
        serialTailID &+= 1
        let opID = serialTailID
        let log = self.log

        let task = Task {
            await previous?.value
            defer { Task { await self.clearTailIfMatching(opID) } }
            do {
                try await CSSearchableIndex.default().deleteSearchableItems(withIdentifiers: ids)
            } catch {
                log.error("spotlight item delete failed")
            }
        }
        serialTail = task
        await task.value
    }

    func wipeRepo(repoId: Int64) async {
        guard repoId > 0, CSSearchableIndex.isIndexingAvailable() else { return }
        repoEpochs[repoId, default: 0] &+= 1
        let domain = SpotlightIdentifiers.domainIdentifier(forRepoId: repoId)
        let previous = serialTail
        serialTailID &+= 1
        let opID = serialTailID
        let log = self.log

        let task = Task {
            await previous?.value
            defer { Task { await self.clearTailIfMatching(opID) } }
            do {
                try await CSSearchableIndex.default().deleteSearchableItems(withDomainIdentifiers: [domain])
            } catch {
                log.error("spotlight domain wipe failed")
            }
        }
        serialTail = task
        await task.value
    }

    func wipeAll() async {
        guard CSSearchableIndex.isIndexingAvailable() else { return }
        globalEpoch &+= 1
        let previous = serialTail
        serialTailID &+= 1
        let opID = serialTailID
        let log = self.log

        let task = Task {
            await previous?.value
            defer { Task { await self.clearTailIfMatching(opID) } }
            do {
                try await CSSearchableIndex.default().deleteAllSearchableItems()
            } catch {
                log.error("spotlight full wipe failed")
            }
        }
        serialTail = task
        await task.value
    }
}
