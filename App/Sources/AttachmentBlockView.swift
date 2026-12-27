import Foundation

#if os(iOS)
import UIKit
#else
import AppKit
#endif

#if os(iOS)
/// One visual attachment in the note. It is intentionally simple and passive: the media is already a bounded thumbnail,
/// and a tap opens the full native viewer rather than making the editor itself a scrolling PDF or zooming image surface.
final class AttachmentBlockView: UIView {
    var onOpen: ((String) -> Void)?
    private var path: String?

    private let mediaView = UIImageView()
    private var svgView: SVGWebDisplayView?
    private var svgData: Data?
    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let activity = UIActivityIndicatorView(style: .medium)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .secondarySystemFill
        layer.cornerRadius = AttachmentBlockMetrics.cornerRadius
        layer.cornerCurve = .continuous
        clipsToBounds = true

        mediaView.contentMode = .scaleAspectFit
        mediaView.clipsToBounds = true
        mediaView.layer.cornerRadius = 7
        mediaView.layer.cornerCurve = .continuous
        mediaView.backgroundColor = .systemBackground
        addSubview(mediaView)

        iconView.contentMode = .scaleAspectFit
        iconView.tintColor = .secondaryLabel
        addSubview(iconView)

        titleLabel.font = .preferredFont(forTextStyle: .footnote)
        titleLabel.textColor = .label
        titleLabel.lineBreakMode = .byTruncatingMiddle
        addSubview(titleLabel)

        subtitleLabel.font = .preferredFont(forTextStyle: .caption2)
        subtitleLabel.textColor = .secondaryLabel
        subtitleLabel.textAlignment = .right
        addSubview(subtitleLabel)

        activity.hidesWhenStopped = true
        addSubview(activity)

        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        isAccessibilityElement = true
        accessibilityTraits = [.image, .button]
        accessibilityHint = String(localized: "Double-tap to open")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("made in code") }

    func render(_ state: AttachmentBlockState) {
        path = state.path
        accessibilityLabel = state.accessibilityLabel
        accessibilityValue = state.subtitle
        titleLabel.text = state.title
        subtitleLabel.text = state.subtitle
        let scale = state.scale
        let mediaRect = AttachmentBlockMetrics.mediaRect(in: bounds, embed: state.embed, media: state.media, scale: scale)
        mediaView.frame = mediaRect
        let captionY = bounds.height - AttachmentBlockMetrics.marginBelow - AttachmentBlockMetrics.caption
        titleLabel.frame = CGRect(x: 12, y: captionY + 3, width: max(80, bounds.width * 0.55), height: 20)
        subtitleLabel.frame = CGRect(x: bounds.width * 0.58, y: captionY + 5, width: bounds.width * 0.42 - 12, height: 16)

        func showSVG(_ svg: LoadedSVG) {
            mediaView.image = nil
            mediaView.isHidden = true
            iconView.isHidden = true
            if svgData != svg.data {
                svgView?.removeFromSuperview()
                let view = SVGWebDisplayView(data: svg.data)
                addSubview(view)
                svgView = view
                svgData = svg.data
            }
            svgView?.frame = mediaRect
            svgView?.isHidden = false
        }
        svgView?.isHidden = true
        activity.stopAnimating()
        switch state.media {
        case .loading:
            mediaView.image = nil
            mediaView.isHidden = true
            iconView.isHidden = true
            activity.center = CGPoint(x: bounds.midX, y: (captionY + AttachmentBlockMetrics.marginAbove) / 2)
            activity.startAnimating()
        case .missing, .unsupported:
            mediaView.image = nil
            mediaView.isHidden = true
            iconView.isHidden = false
            iconView.image = UIImage(systemName: state.media.isMissing ? "questionmark.folder" : "doc.fill")
            let side: CGFloat = 28 * scale
            iconView.frame = CGRect(x: bounds.midX - side / 2, y: max(10, (captionY - side) / 2), width: side, height: side)
        case let .image(image):
            iconView.isHidden = true
            mediaView.isHidden = false
            mediaView.image = image.image
        case let .svg(svg):
            showSVG(svg)
        case let .pdf(pdf):
            iconView.isHidden = pdf.thumbnail != nil
            mediaView.isHidden = false
            mediaView.image = pdf.thumbnail
            if pdf.thumbnail == nil {
                iconView.image = UIImage(systemName: "doc.richtext")
                let side: CGFloat = 34 * scale
                iconView.frame = CGRect(x: bounds.midX - side / 2, y: max(10, (captionY - side) / 2), width: side, height: side)
            }
        }
        setNeedsDisplay()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = AttachmentBlockMetrics.cornerRadius
    }

    @objc private func tapped() {
        guard let path else { return }
        onOpen?(path)
    }

    override func accessibilityActivate() -> Bool {
        tapped()
        return true
    }
}
#else
/// One visual attachment in the note on macOS. A click opens the full viewer; the inline representation stays a bounded
/// thumbnail so the editor keeps its text-first scrolling behavior.
final class AttachmentBlockView: NSView {
    var onOpen: ((String) -> Void)?
    private var path: String?
    private var state: AttachmentBlockState?

    private let mediaView = NSImageView()
    private var svgView: SVGWebDisplayView?
    private var svgData: Data?
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
        layer?.cornerRadius = AttachmentBlockMetrics.cornerRadius
        layer?.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner, .layerMinXMaxYCorner, .layerMaxXMaxYCorner]

        mediaView.imageScaling = .scaleProportionallyUpOrDown
        mediaView.wantsLayer = true
        mediaView.layer?.cornerRadius = 7
        mediaView.layer?.backgroundColor = NSColor.textBackgroundColor.cgColor
        addSubview(mediaView)

        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.contentTintColor = .secondaryLabelColor
        addSubview(iconView)

        titleLabel.font = .preferredFont(forTextStyle: .footnote)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingMiddle
        addSubview(titleLabel)

        subtitleLabel.font = .preferredFont(forTextStyle: .caption2)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.alignment = .right
        addSubview(subtitleLabel)

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityHelp(String(localized: "Open attachment"))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("made in code") }

    func render(_ state: AttachmentBlockState) {
        self.state = state
        path = state.path
        setAccessibilityLabel(state.accessibilityLabel)
        setAccessibilityValue(state.subtitle)
        titleLabel.stringValue = state.title
        subtitleLabel.stringValue = state.subtitle
        let scale = state.scale
        let mediaRect = AttachmentBlockMetrics.mediaRect(in: bounds, embed: state.embed, media: state.media, scale: scale)
        mediaView.frame = mediaRect
        let captionY = bounds.height - AttachmentBlockMetrics.marginBelow - AttachmentBlockMetrics.caption
        titleLabel.frame = CGRect(x: 12, y: captionY + 3, width: max(80, bounds.width * 0.55), height: 20)
        subtitleLabel.frame = CGRect(x: bounds.width * 0.58, y: captionY + 5, width: bounds.width * 0.42 - 12, height: 16)

        func showSVG(_ svg: LoadedSVG) {
            mediaView.image = nil
            mediaView.isHidden = true
            iconView.isHidden = true
            if svgData != svg.data {
                svgView?.removeFromSuperview()
                let view = SVGWebDisplayView(data: svg.data)
                addSubview(view)
                svgView = view
                svgData = svg.data
            }
            svgView?.frame = mediaRect
            svgView?.isHidden = false
        }
        svgView?.isHidden = true
        switch state.media {
        case .loading:
            mediaView.image = nil
            mediaView.isHidden = true
            iconView.isHidden = false
            iconView.image = NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: nil)
        case .missing, .unsupported:
            mediaView.image = nil
            mediaView.isHidden = true
            iconView.isHidden = false
            iconView.image = NSImage(systemSymbolName: state.media.isMissing ? "questionmark.folder" : "doc.fill", accessibilityDescription: nil)
        case let .image(image):
            mediaView.isHidden = false
            iconView.isHidden = true
            mediaView.image = image.image
        case let .svg(svg):
            showSVG(svg)
        case let .pdf(pdf):
            mediaView.isHidden = false
            mediaView.image = pdf.thumbnail
            iconView.isHidden = pdf.thumbnail != nil
            if pdf.thumbnail == nil {
                iconView.image = NSImage(systemSymbolName: "doc.richtext", accessibilityDescription: nil)
            }
        }
        positionIcon(captionY: captionY, scale: scale)
        needsDisplay = true
    }

    private func positionIcon(captionY: CGFloat, scale: CGFloat) {
        guard !iconView.isHidden else { return }
        let side: CGFloat = 30 * scale
        iconView.frame = CGRect(x: bounds.midX - side / 2, y: max(10, (captionY - side) / 2), width: side, height: side)
    }

    override func mouseDown(with event: NSEvent) {
        guard let path else { return }
        onOpen?(path)
    }

    override func accessibilityPerformPress() -> Bool {
        guard let path else { return false }
        onOpen?(path)
        return true
    }
}
#endif

private extension AttachmentMediaState {
    var isMissing: Bool {
        if case .missing = self { return true }
        return false
    }
}
