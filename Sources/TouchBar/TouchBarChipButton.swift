import AppKit

/// Touch Bar 操作条按钮（NSButton，保证能画出来）。
final class TouchBarChipButton: NSButton {
    var onTap: (() -> Void)?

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
        bezelStyle = .rounded
        isBordered = true
        allowedTouchTypes = [.direct]
        target = self
        action = #selector(handleTap)
        font = .systemFont(ofSize: 12, weight: .semibold)
        contentTintColor = .white
        if #available(macOS 11.0, *) {
            bezelColor = .systemBlue
        }
    }

    func setTitle(_ title: String, systemImage: String? = nil) {
        self.title = title
        if let systemImage {
            image = NSImage(systemSymbolName: systemImage, accessibilityDescription: title)
            imagePosition = .imageLeading
        } else {
            image = nil
            imagePosition = .noImage
        }
        sizeToFit()
        var frame = self.frame
        frame.size.height = 28
        frame.size.width = max(frame.width + 8, 52)
        self.frame = frame
    }

    @objc private func handleTap() {
        onTap?()
    }
}
