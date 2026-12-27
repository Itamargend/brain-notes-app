import BrainNotesKit
import Foundation
import ImageIO
import PDFKit

#if os(iOS)
import UIKit
public typealias PlatformImage = UIImage
#else
import AppKit
public typealias PlatformImage = NSImage
#endif

/// One decoded image, sized for the editor rather than for the file's full resolution.
final class LoadedImage {
    let image: PlatformImage
    /// Pixel dimensions in display orientation, used only for aspect ratio and the caption.
    let pixelSize: CGSize

    init(image: PlatformImage, pixelSize: CGSize) {
        self.image = image
        self.pixelSize = pixelSize
    }
}

/// SVG bytes plus intrinsic dimensions. Rendering itself is delegated to a locked-down WebKit view because neither
/// ImageIO nor `UIImage`/`NSImage` is a dependable cross-platform SVG decoder.
struct LoadedSVG: Sendable {
    var data: Data
    var pixelSize: CGSize
}

/// A PDF ready for the full viewer, plus the first-page thumbnail shown inline.
final class LoadedPDF {
    let document: PDFDocument
    let thumbnail: PlatformImage?
    let firstPageSize: CGSize
    let pageCount: Int

    init(document: PDFDocument, thumbnail: PlatformImage?, firstPageSize: CGSize, pageCount: Int) {
        self.document = document
        self.thumbnail = thumbnail
        self.firstPageSize = firstPageSize
        self.pageCount = pageCount
    }
}

enum AttachmentMediaState {
    case loading
    case missing
    case unsupported
    case image(LoadedImage)
    case svg(LoadedSVG)
    case pdf(LoadedPDF)

    var isReady: Bool {
        switch self {
        case .image, .svg, .pdf: true
        default: false
        }
    }
}

enum AttachmentMediaDecoder {
    private struct ImagePayload: @unchecked Sendable {
        var cgImage: CGImage?
        var pixelSize: CGSize
    }

    /// Reads dimensions and a bounded thumbnail off the main thread. ImageIO keeps even very large camera photos from
    /// becoming full-resolution bitmaps merely because a note scrolls past them.
    static func decodeImage(data: Data, maxPixel: Int = 1800) -> (image: CGImage?, pixelSize: CGSize) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return (nil, .zero) }
        var size = CGSize(width: 1, height: 1)
        if let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
           let height = properties[kCGImagePropertyPixelHeight] as? NSNumber {
            size = CGSize(width: max(1, width.doubleValue), height: max(1, height.doubleValue))
            if let orientation = properties[kCGImagePropertyOrientation] as? NSNumber,
               [5, 6, 7, 8].contains(orientation.intValue) {
                size = CGSize(width: size.height, height: size.width)
            }
        }
        let largest = max(1, min(maxPixel, Int(max(size.width, size.height).rounded(.up))))
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: largest,
        ]
        let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        if let image {
            // `size` is the file's display-oriented pixel size. The decoded bitmap is only its bounded thumbnail;
            // captions and aspect ratio must still describe the attachment itself.
            let hasFileDimensions = size.width > 1 || size.height > 1
            return (image, hasFileDimensions ? size : CGSize(width: image.width, height: image.height))
        }
        return (nil, size)
    }

    static func makeImage(data: Data) -> LoadedImage? {
        let decoded = decodeImage(data: data)
        guard let cg = decoded.image else { return nil }
        #if os(iOS)
        return LoadedImage(image: UIImage(cgImage: cg), pixelSize: decoded.pixelSize)
        #else
        return LoadedImage(image: NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height)), pixelSize: decoded.pixelSize)
        #endif
    }

    /// Intrinsic SVG dimensions from width/height or viewBox, defaulting to the SVG spec's 300×150 viewport.
    static func makeSVG(data: Data) -> LoadedSVG? {
        guard !data.isEmpty, data.count <= AttachmentPolicy.maxBytes else { return nil }
        guard let text = String(data: Data(data.prefix(8192)), encoding: .utf8) ?? String(data: Data(data.prefix(8192)), encoding: .utf16) else { return nil }
        guard let svgStart = text.range(of: "<svg", options: [.caseInsensitive]) else { return nil }
        let tail = text[svgStart.lowerBound...]
        guard let close = tail.firstIndex(of: ">") else { return nil }
        let tag = String(tail[..<close])
        func attribute(_ name: String) -> String? {
            var searchStart = tag.startIndex
            while let found = tag.range(of: name, options: [.caseInsensitive], range: searchStart..<tag.endIndex) {
                if found.lowerBound > tag.startIndex {
                    let before = tag[tag.index(before: found.lowerBound)]
                    guard before == " " || before == "\t" || before == "\n" || before == "\r" else {
                        searchStart = found.upperBound
                        continue
                    }
                }
                var cursor = found.upperBound
                while cursor < tag.endIndex, tag[cursor].isWhitespace { cursor = tag.index(after: cursor) }
                guard cursor < tag.endIndex, tag[cursor] == "=" else {
                    searchStart = found.upperBound
                    continue
                }
                cursor = tag.index(after: cursor)
                while cursor < tag.endIndex, tag[cursor].isWhitespace { cursor = tag.index(after: cursor) }
                guard cursor < tag.endIndex, tag[cursor] == "\"" || tag[cursor] == "'" else {
                    searchStart = found.upperBound
                    continue
                }
                let quote = tag[cursor]
                let valueStart = tag.index(after: cursor)
                guard let valueEnd = tag[valueStart...].firstIndex(of: quote) else { return nil }
                return String(tag[valueStart..<valueEnd])
            }
            return nil
        }
        func number(_ raw: String?) -> CGFloat? {
            guard let raw else { return nil }
            // Percentages are relative to a viewport the file does not know yet; they are not intrinsic pixels.
            if raw.contains("%") { return nil }
            let prefix = raw.trimmingCharacters(in: .whitespaces).prefix { c in
                c.isNumber || c == "." || c == "-" || c == "+"
            }
            guard !prefix.isEmpty, let value = Double(prefix), value > 0, value.isFinite else { return nil }
            return CGFloat(value)
        }
        var size: CGSize?
        if let width = number(attribute("width")), let height = number(attribute("height")) {
            size = CGSize(width: width, height: height)
        } else if let viewBox = attribute("viewBox") {
            let parts = viewBox.split { $0 == " " || $0 == "," || $0 == "\t" }.compactMap { Double($0) }
            if parts.count == 4, parts[2] > 0, parts[3] > 0 {
                size = CGSize(width: parts[2], height: parts[3])
            }
        }
        return LoadedSVG(data: data, pixelSize: size ?? CGSize(width: 300, height: 150))
    }

    static func makePDF(data: Data) -> LoadedPDF? {
        guard let document = PDFDocument(data: data), let page = document.page(at: 0) else { return nil }
        let rect = page.bounds(for: .cropBox)
        let thumbnail = render(page: page, width: 1200)
        return LoadedPDF(document: document, thumbnail: thumbnail, firstPageSize: rect.size, pageCount: document.pageCount)
    }

    private static func render(page: PDFPage, width: CGFloat) -> PlatformImage? {
        let rect = page.bounds(for: .cropBox)
        guard rect.width > 0, rect.height > 0 else { return nil }
        let scale = min(1.75, width / rect.width)
        let size = CGSize(width: max(1, floor(rect.width * scale)), height: max(1, floor(rect.height * scale)))
        #if os(iOS)
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            let cg = context.cgContext
            cg.saveGState()
            // UIKit's bitmap contexts are y-down; PDF drawing is y-up. Flip the whole thumbnail before scaling.
            cg.translateBy(x: 0, y: size.height)
            cg.scaleBy(x: scale, y: -scale)
            page.draw(with: .cropBox, to: cg)
            cg.restoreGState()
        }
        #else
        let image = NSImage(size: size)
        image.lockFocus()
        NSColor.white.setFill()
        NSRect(origin: .zero, size: size).fill()
        if let context = NSGraphicsContext.current?.cgContext {
            context.saveGState()
            context.scaleBy(x: scale, y: scale)
            page.draw(with: .cropBox, to: context)
            context.restoreGState()
        }
        image.unlockFocus()
        return image
        #endif
    }
}

/// A small main-actor cache in front of the vault's attachment bytes. Disk I/O and image decoding happen in the
/// background; PDFKit objects are created on the main actor, where the views that use them live.
@MainActor
final class AttachmentMediaCache {
    struct Snapshot {
        var state: AttachmentMediaState
        var path: String?
    }

    private struct Entry {
        var mediaSignature: String
        var state: AttachmentMediaState
        var loading: Bool
    }

    private var entries: [String: Entry] = [:]
    var onChange: (() -> Void)?

    func snapshot(for path: String, kind: AttachmentKind, store: NoteStore) -> Snapshot {
        let mediaSignature = Self.mediaSignature(for: path, store: store)
        if let entry = entries[path], entry.mediaSignature == mediaSignature {
            return Snapshot(state: entry.state, path: path)
        }
        entries[path] = Entry(mediaSignature: mediaSignature, state: .loading, loading: true)
        load(path: path, kind: kind, mediaSignature: mediaSignature, store: store)
        return Snapshot(state: .loading, path: path)
    }

    /// Sync changed files underneath an open note. Rows that no longer match their loaded bytes are decoded again.
    func refresh(store: NoteStore) {
        var stale: [(path: String, kind: AttachmentKind, mediaSignature: String)] = []
        for (path, entry) in entries {
            let mediaSignature = Self.mediaSignature(for: path, store: store)
            guard mediaSignature != entry.mediaSignature, let kind = AttachmentKind.kind(forPath: path) else { continue }
            stale.append((path, kind, mediaSignature))
        }
        guard !stale.isEmpty else { return }
        for item in stale {
            entries[item.path] = Entry(mediaSignature: item.mediaSignature, state: .loading, loading: true)
            load(path: item.path, kind: item.kind, mediaSignature: item.mediaSignature, store: store)
        }
        onChange?()
    }

    func invalidate() {
        entries.removeAll()
    }

    private func load(path: String, kind: AttachmentKind, mediaSignature: String, store: NoteStore) {
        Task.detached(priority: .userInitiated) { [weak self] in
            let data = (try? store.readAttachment(path)) ?? nil
            var imagePayload: (image: CGImage?, pixelSize: CGSize)?
            if kind == .image, let data {
                imagePayload = AttachmentMediaDecoder.decodeImage(data: data)
            }
            let svgPayload = kind == .svg ? data.flatMap(AttachmentMediaDecoder.makeSVG) : nil
            await MainActor.run {
                guard let self else { return }
                guard self.entries[path]?.mediaSignature == mediaSignature else { return }
                let state: AttachmentMediaState
                guard let data else {
                    state = .missing
                    self.entries[path] = Entry(mediaSignature: mediaSignature, state: state, loading: false)
                    self.onChange?()
                    return
                }
                switch kind {
                case .image:
                    if let payload = imagePayload, let cg = payload.image {
                        #if os(iOS)
                        let image = PlatformImage(cgImage: cg)
                        #else
                        let image = PlatformImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                        #endif
                        state = .image(LoadedImage(image: image, pixelSize: payload.pixelSize))
                    } else {
                        state = .unsupported
                    }
                case .svg:
                    state = svgPayload.map(AttachmentMediaState.svg) ?? .unsupported
                case .pdf:
                    state = AttachmentMediaDecoder.makePDF(data: data).map(AttachmentMediaState.pdf) ?? .unsupported
                }
                self.entries[path] = Entry(mediaSignature: mediaSignature, state: state, loading: false)
                self.onChange?()
            }
        }
    }

    private static func mediaSignature(for path: String, store: NoteStore) -> String {
        let row = store.journal.file(path)
        let op = store.journal.outbox().first { sameBytes($0.path, path) }
        return [
            row?.blobSha ?? "-",
            row?.dirty == true ? "d" : "c",
            row?.diskSize.map(String.init) ?? "-",
            row?.diskMtime.map { String(format: "%.6f", $0) } ?? "-",
            op?.contentHash ?? "-",
        ].joined(separator: ":")
    }
}
