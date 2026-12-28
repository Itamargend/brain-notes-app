import BrainNotesKit
import Foundation

#if os(iOS)
import UIKit
#else
import AppKit
#endif

struct NoteEmbedBlockState {
    var embed: NoteEmbed
    var state: NoteEmbedCardState
    var scale: CGFloat
}

#if os(iOS)
/// A bordered transclusion card. It is deliberately passive apart from opening its source note: nested text is a
/// readable rendering, not a second editor.
final class NoteEmbedBlockView: UIView {
    var onOpen: ((String) -> Void)?
    private var path: String?
    private let titleLabel = UILabel()
    private let bodyLabel = UILabel()
    private let statusLabel = UILabel()
    private let chevronView = UIImageView(image: UIImage(systemName: "arrow.up.forward.square"))

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .secondarySystemBackground
        layer.cornerRadius = 12
        layer.borderWidth = 1
        layer.borderColor = UIColor.separator.withAlphaComponent(0.55).cgColor
        clipsToBounds = true
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .label
        bodyLabel.font = .systemFont(ofSize: 12)
        bodyLabel.textColor = .secondaryLabel
        bodyLabel.numberOfLines = 7
        statusLabel.font = .systemFont(ofSize: 12, weight: .medium)
        statusLabel.textColor = .secondaryLabel
        chevronView.tintColor = .tertiaryLabel
        chevronView.contentMode = .scaleAspectFit
        addSubview(titleLabel)
        addSubview(bodyLabel)
        addSubview(statusLabel)
        addSubview(chevronView)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
        isAccessibilityElement = true
        accessibilityTraits = [.button]
        accessibilityHint = String(localized: "Double-tap to open the embedded note")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("made in code") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let inset: CGFloat = 12
        titleLabel.frame = CGRect(x: inset, y: 9, width: bounds.width - inset * 2 - 24, height: 18)
        chevronView.frame = CGRect(x: bounds.width - 27, y: 10, width: 16, height: 16)
        statusLabel.frame = CGRect(x: inset, y: 31, width: bounds.width - inset * 2, height: 18)
        let bodyTop = statusLabel.isHidden ? 34.0 : 51.0
        bodyLabel.frame = CGRect(x: inset, y: bodyTop, width: bounds.width - inset * 2, height: max(0, bounds.height - bodyTop - 10))
    }

    func render(_ state: NoteEmbedBlockState) {
        let content: NoteEmbedCardContent?
        switch state.state {
        case .loading:
            content = nil
            titleLabel.text = state.embed.target
            statusLabel.text = String(localized: "Loading embedded note…")
            bodyLabel.text = nil
            path = nil
        case .missing:
            content = nil
            titleLabel.text = state.embed.target
            statusLabel.text = String(localized: "Embedded note not found")
            bodyLabel.text = nil
            path = nil
        case .circular:
            content = nil
            titleLabel.text = state.embed.target
            statusLabel.text = String(localized: "Circular embed not shown")
            bodyLabel.text = nil
            path = nil
        case let .ready(loaded):
            content = loaded
            titleLabel.text = loaded.title
            statusLabel.text = loaded.isSection ? String(localized: "Embedded section") : nil
            bodyLabel.text = loaded.body.isEmpty ? String(localized: "This note is empty") : loaded.body
            path = loaded.path
        }
        bodyLabel.isHidden = content == nil
        statusLabel.isHidden = content != nil && statusLabel.text == nil
        accessibilityLabel = String(localized: "Embedded note \(titleLabel.text ?? "")")
        accessibilityValue = statusLabel.text
    }

    @objc private func tapped() {
        guard let path else { return }
        onOpen?(path)
    }
}
#else
/// macOS counterpart of the passive transclusion card.
final class NoteEmbedBlockView: NSView {
    var onOpen: ((String) -> Void)?
    private var path: String?
    private let titleLabel = NSTextField(labelWithString: "")
    private let bodyLabel = NSTextField(wrappingLabelWithString: "")
    private let statusLabel = NSTextField(labelWithString: "")
    private let chevronView = NSImageView(image: NSImage(systemSymbolName: "arrow.up.forward.square", accessibilityDescription: nil) ?? NSImage())

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.55).cgColor
        layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        bodyLabel.font = .systemFont(ofSize: 12)
        bodyLabel.textColor = .secondaryLabelColor
        bodyLabel.maximumNumberOfLines = 7
        statusLabel.font = .systemFont(ofSize: 12, weight: .medium)
        statusLabel.textColor = .secondaryLabelColor
        chevronView.contentTintColor = .tertiaryLabelColor
        addSubview(titleLabel)
        addSubview(bodyLabel)
        addSubview(statusLabel)
        addSubview(chevronView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("made in code") }

    override func layout() {
        super.layout()
        let inset: CGFloat = 12
        titleLabel.frame = CGRect(x: inset, y: bounds.height - 27, width: bounds.width - inset * 2 - 24, height: 18)
        chevronView.frame = CGRect(x: bounds.width - 27, y: bounds.height - 26, width: 16, height: 16)
        statusLabel.frame = CGRect(x: inset, y: bounds.height - 47, width: bounds.width - inset * 2, height: 18)
        let bodyHeight = max(0, bounds.height - (statusLabel.isHidden ? 52.0 : 67.0))
        bodyLabel.frame = CGRect(x: inset, y: 10, width: bounds.width - inset * 2, height: bodyHeight)
    }

    func render(_ state: NoteEmbedBlockState) {
        let content: NoteEmbedCardContent?
        switch state.state {
        case .loading:
            content = nil
            titleLabel.stringValue = state.embed.target
            statusLabel.stringValue = String(localized: "Loading embedded note…")
            bodyLabel.stringValue = ""
            path = nil
        case .missing:
            content = nil
            titleLabel.stringValue = state.embed.target
            statusLabel.stringValue = String(localized: "Embedded note not found")
            bodyLabel.stringValue = ""
            path = nil
        case .circular:
            content = nil
            titleLabel.stringValue = state.embed.target
            statusLabel.stringValue = String(localized: "Circular embed not shown")
            bodyLabel.stringValue = ""
            path = nil
        case let .ready(loaded):
            content = loaded
            titleLabel.stringValue = loaded.title
            statusLabel.stringValue = loaded.isSection ? String(localized: "Embedded section") : ""
            bodyLabel.stringValue = loaded.body.isEmpty ? String(localized: "This note is empty") : loaded.body
            path = loaded.path
        }
        bodyLabel.isHidden = content == nil
        statusLabel.isHidden = content != nil && statusLabel.stringValue.isEmpty
        setAccessibilityLabel(String(localized: "Embedded note \(titleLabel.stringValue)"))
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
