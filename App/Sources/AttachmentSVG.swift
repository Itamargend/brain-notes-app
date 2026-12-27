import SwiftUI
import WebKit

#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// Locked-down passive SVG surface. The bytes are loaded as a `data:` image inside a local HTML document, never as
/// navigable SVG/XML, so embedded scripts do not get a document script context. JavaScript is disabled regardless.
#if os(iOS)
typealias SVGDisplayBaseView = UIView
#else
typealias SVGDisplayBaseView = NSView
#endif

final class SVGWebDisplayView: SVGDisplayBaseView {
    private let webView: WKWebView

    init(data: Data) {
        let configuration = WKWebViewConfiguration()
        let preferences = WKPreferences()
        preferences.javaScriptEnabled = false
        configuration.preferences = preferences
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init(frame: .zero)
        #if os(iOS)
        webView.isUserInteractionEnabled = false
        #endif
        webView.navigationDelegate = nil
        #if os(iOS)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.isScrollEnabled = false
        #else
        webView.setValue(false, forKey: "drawsBackground")
        #endif
        #if os(iOS)
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        #else
        webView.autoresizingMask = [.width, .height]
        #endif
        addSubview(webView)
        let html = Self.html(for: data)
        webView.loadHTMLString(html, baseURL: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("made in code") }

    #if !os(iOS)
    /// The SVG is display-only on macOS too; clicks belong to the attachment card's open action.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    #endif

    private static func html(for data: Data) -> String {
        let encoded = data.base64EncodedString()
        return """
        <!doctype html><html><head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline'">
        <style>
        html, body { margin: 0; width: 100%; height: 100%; overflow: hidden; background: transparent; }
        img { display: block; width: 100%; height: 100%; object-fit: contain; }
        </style></head><body><img alt="" src="data:image/svg+xml;base64,\(encoded)"></body></html>
        """
    }
}

#if os(iOS)
struct AttachmentSVGView: UIViewRepresentable {
    let data: Data

    func makeUIView(context: Context) -> SVGWebDisplayView {
        SVGWebDisplayView(data: data)
    }

    func updateUIView(_ uiView: SVGWebDisplayView, context: Context) {}
}
#else
struct AttachmentSVGView: NSViewRepresentable {
    let data: Data

    func makeNSView(context: Context) -> SVGWebDisplayView {
        SVGWebDisplayView(data: data)
    }

    func updateNSView(_ nsView: SVGWebDisplayView, context: Context) {}
}
#endif
