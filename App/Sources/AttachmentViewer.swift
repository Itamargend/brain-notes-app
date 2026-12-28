import BrainNotesKit
import PDFKit
import SwiftUI

#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// One vault attachment opened from the editor. Identifiable by path so SwiftUI replaces the sheet when another file opens.
struct AttachmentPresentation: Identifiable, Hashable {
    var path: String
    var id: String { path }
}

private enum AttachmentViewerContent {
    case loading
    case missing
    case image(PlatformImage)
    case svg(Data)
    case pdf(PDFDocument)
    case unsupported
}

/// Full-screen viewing for an inline attachment. Images get a simple pinch zoom; PDFs use the real PDFKit viewer, so
/// scrolling, text selection and zooming behave like the rest of the platform.
struct AttachmentViewer: View {
    let path: String
    let store: NoteStore?
    @Environment(\.dismiss) private var dismiss
    @State private var content: AttachmentViewerContent = .loading
    @State private var imageZoom: CGFloat = 1
    @State private var lastImageZoom: CGFloat = 1

    private var fileName: String {
        path.split(separator: "/", omittingEmptySubsequences: false).last.map(String.init) ?? path
    }

    var body: some View {
        NavigationStack {
            Group {
                switch content {
                case .loading:
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .missing:
                    ContentUnavailableView("Attachment not found", systemImage: "questionmark.folder",
                                           description: Text("It may not have synced to this device yet."))
                case .unsupported:
                    ContentUnavailableView("This file cannot be shown", systemImage: "doc.questionmark",
                                           description: Text("The bytes are still kept in your repository."))
                case let .image(image):
                    imageView(image)
                case let .svg(data):
                    AttachmentSVGView(data: data)
                        .background(Color.platformSurface)
                case let .pdf(document):
                    AttachmentPDFView(document: document)
                        .background(Color.platformSurface)
                }
            }
            .navigationTitle(fileName)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Done")) { dismiss() }
                }
            }
        }
        .task(id: path) { load() }
    }

    @ViewBuilder
    private func imageView(_ image: PlatformImage) -> some View {
        #if os(iOS)
        let swiftUIImage = Image(uiImage: image)
        #else
        let swiftUIImage = Image(nsImage: image)
        #endif
        GeometryReader { geometry in
            ScrollView([.horizontal, .vertical]) {
                swiftUIImage
                    .resizable()
                    .scaledToFit()
                    .frame(width: max(1, geometry.size.width - 32) * imageZoom)
                    .frame(minWidth: geometry.size.width, minHeight: geometry.size.height)
            }
        }
        .background(Color.black.opacity(0.92))
        #if os(iOS)
        .gesture(
            MagnificationGesture()
                .onChanged { value in
                    imageZoom = min(6, max(0.5, lastImageZoom * value))
                }
                .onEnded { _ in
                    if abs(imageZoom - 1) < 0.08 { imageZoom = 1 }
                    lastImageZoom = imageZoom
                }
        )
        #endif
        .onTapGesture(count: 2) {
            withAnimation(.easeInOut(duration: 0.18)) {
                imageZoom = imageZoom == 1 ? min(3, 2) : 1
                lastImageZoom = imageZoom
            }
        }
    }

    private func load() {
        content = .loading
        imageZoom = 1
        lastImageZoom = 1
        let store = self.store
        let path = self.path
        Task.detached(priority: .userInitiated) {
            let data: Data?
            if let store {
                data = try? store.readAttachment(path)
            } else {
                data = nil
            }
            await MainActor.run {
                guard let data else {
                    content = .missing
                    return
                }
                switch AttachmentKind.kind(forPath: path) {
                case .image:
                    if let loaded = AttachmentMediaDecoder.makeImage(data: data) {
                        content = .image(loaded.image)
                    } else {
                        content = .unsupported
                    }
                case .svg:
                    if AttachmentMediaDecoder.makeSVG(data: data) != nil {
                        content = .svg(data)
                    } else {
                        content = .unsupported
                    }
                case .pdf:
                    if let document = PDFDocument(data: data) {
                        content = .pdf(document)
                    } else {
                        content = .unsupported
                    }
                case nil:
                    content = .unsupported
                }
            }
        }
    }
}

#if os(iOS)
private struct AttachmentPDFView: UIViewRepresentable {
    let document: PDFDocument

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.document = document
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displaysPageBreaks = true
        return view
    }

    func updateUIView(_ uiView: PDFView, context: Context) {
        if uiView.document !== document { uiView.document = document }
    }
}
#else
private struct AttachmentPDFView: NSViewRepresentable {
    let document: PDFDocument

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.document = document
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displaysPageBreaks = true
        return view
    }

    func updateNSView(_ nsView: PDFView, context: Context) {
        if nsView.document !== document { nsView.document = document }
    }
}
#endif

private extension Color {
    static var platformSurface: Color {
        #if os(iOS)
        Color(uiColor: .systemBackground)
        #else
        Color(nsColor: .textBackgroundColor)
        #endif
    }
}
