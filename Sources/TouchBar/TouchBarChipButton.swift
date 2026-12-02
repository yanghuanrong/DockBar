import AppKit

/// Touch Bar 上可点的文字按钮（操作用）。
final class TouchBarChipButton: NSView {
    var onTap: (() -> Void)?

    private let label = NSTextField(labelWithString: "")
    private var touchActive = false

    convenience init(title: String, systemImage: String? = nil) {
        self.init(frame: .zero)
        setTitle(title, systemImage: systemImage)
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        commonInit()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonInit()
    }

    private func commonInit() {
        allowedTouchTypes = [.direct]
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.backgroundColor = NSColor.systemBlue.cgColor

        label.isBezeled = false
        label.isEditable = false
        label.isSelectable = false
        label.drawsBackground = false
        label.textColor = .white
        label.font = .systemFont(ofSize: 12, weight: .semibold)
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    func setTitle(_ title: String, systemImage: String? = nil) {
        if let systemImage,
           let image = NSImage(systemSymbolName: systemImage, accessibilityDescription: title) {
            let attachment = NSTextAttachment()
            attachment.image = image
            let attributed = NSMutableAttributedString(attachment: attachment)
            attributed.append(NSAttributedString(string: " \(title)", attributes: [
                .foregroundColor: NSColor.white,
                .font: NSFont.systemFont(ofSize: 12, weight: .medium)
            ]))
            label.attributedStringValue = attributed
        } else {
            label.stringValue = title
        }
        invalidateIntrinsicContentSize()
    }

    override var intrinsicContentSize: NSSize {
        let size = label.intrinsicContentSize
        return NSSize(width: max(44, size.width + 20), height: 28)
    }

    override func touchesBegan(with event: NSEvent) {
        touchActive = true
        layer?.backgroundColor = NSColor.systemBlue.blended(withFraction: 0.25, of: .white)?.cgColor
            ?? NSColor.systemBlue.cgColor
    }

    override func touchesEnded(with event: NSEvent) {
        layer?.backgroundColor = NSColor.systemBlue.cgColor
        defer { touchActive = false }
        guard touchActive else { return }
        onTap?()
    }

    override func touchesCancelled(with event: NSEvent) {
        touchActive = false
        layer?.backgroundColor = NSColor.systemBlue.cgColor
    }

    override func mouseDown(with event: NSEvent) {
        touchActive = true
        layer?.backgroundColor = NSColor.systemBlue.blended(withFraction: 0.25, of: .white)?.cgColor
            ?? NSColor.systemBlue.cgColor
    }

    override func mouseUp(with event: NSEvent) {
        layer?.backgroundColor = NSColor.systemBlue.cgColor
        defer { touchActive = false }
        guard touchActive, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        onTap?()
    }
}
