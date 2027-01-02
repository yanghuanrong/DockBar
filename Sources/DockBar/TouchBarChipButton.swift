import AppKit

/// Touch Bar 操作条按钮（NSButton，保证能画出来）。
final class TouchBarChipButton: NSButton, TouchBarMouseInteractive {
    enum Style {
        case neutral      // 返回 / 前移后移 / 窗口
        case primary      // 打开 / 显示
        case caution      // 隐藏
        case destructive  // 退出
    }

    var onTap: (() -> Void)?
    private var isMouseHovered = false

    convenience init(title: String, style: Style = .neutral, systemImage: String? = nil) {
        self.init(frame: .zero)
        apply(style: style)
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
        // 操作条也要吃到 Touch Bar 的 direct 触摸
        allowedTouchTypes = [.direct]
        target = self
        action = #selector(handleTap)
        font = .systemFont(ofSize: 12, weight: .semibold)
        contentTintColor = .white
        apply(style: .neutral)
    }

    func apply(style: Style) {
        guard #available(macOS 11.0, *) else { return }
        switch style {
        case .neutral:
            bezelColor = NSColor.systemGray
        case .primary:
            bezelColor = NSColor.systemBlue
        case .caution:
            bezelColor = NSColor.systemOrange
        case .destructive:
            bezelColor = NSColor.systemRed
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

    func setMouseHovered(_ hovered: Bool) {
        guard isMouseHovered != hovered else { return }
        isMouseHovered = hovered
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.borderWidth = hovered ? 1.2 : 0
        layer?.borderColor = hovered ? NSColor.white.withAlphaComponent(0.75).cgColor : nil
    }

    func handleMouseClick() {
        onTap?()
    }

    override func touchesEnded(with event: NSEvent) {
        onTap?()
        super.touchesEnded(with: event)
    }
}
