import AppKit

/// Touch Bar Dock 图标：自定义 view 接收 `.direct` 触摸，短按 / 长按分开处理。
final class DockTileButton: NSView {
    var tileIndex: Int = 0
    override var tag: Int { tileIndex }
    var image: NSImage? {
        didSet { imageView.image = image }
    }
    var toolTipText: String? {
        didSet { toolTip = toolTipText }
    }

    var onTap: ((DockTileButton) -> Void)?
    var onLongPress: ((DockTileButton) -> Void)?
    var onDropURLs: ((Int, [URL]) -> Bool)?

    private let imageView = NSImageView()
    private var holdTimer: Timer?
    private var longPressFired = false
    private var touchActive = false
    private let holdDuration: TimeInterval = 0.45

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

        imageView.imageScaling = .scaleProportionallyDown
        imageView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(imageView)
        NSLayoutConstraint.activate([
            imageView.centerXAnchor.constraint(equalTo: centerXAnchor),
            imageView.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -1),
            imageView.widthAnchor.constraint(equalToConstant: 24),
            imageView.heightAnchor.constraint(equalToConstant: 24)
        ])

        registerForDraggedTypes([.fileURL])
    }

    override var acceptsFirstResponder: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: - Touch Bar touches

    override func touchesBegan(with event: NSEvent) {
        touchActive = true
        longPressFired = false
        armHoldTimer()
    }

    override func touchesMoved(with event: NSEvent) {
        // 移动过多则取消长按，仍可能短按
        guard touchActive, let touch = event.touches(for: self).first else { return }
        let point = touch.location(in: self)
        if !bounds.insetBy(dx: -6, dy: -6).contains(point) {
            cancelHoldTimer()
        }
    }

    override func touchesEnded(with event: NSEvent) {
        defer {
            touchActive = false
            cancelHoldTimer()
        }
        guard touchActive else { return }
        if longPressFired {
            longPressFired = false
            return
        }
        onTap?(self)
    }

    override func touchesCancelled(with event: NSEvent) {
        touchActive = false
        longPressFired = false
        cancelHoldTimer()
    }

    // MARK: - Mouse (调试)

    override func mouseDown(with event: NSEvent) {
        touchActive = true
        longPressFired = false
        armHoldTimer()
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            touchActive = false
            cancelHoldTimer()
        }
        guard touchActive else { return }
        if longPressFired {
            longPressFired = false
            return
        }
        if bounds.contains(convert(event.locationInWindow, from: nil)) {
            onTap?(self)
        }
    }

    // MARK: - Drag drop

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        canAccept(sender) ? .copy : []
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        draggingEntered(sender)
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        canAccept(sender)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [
            .urlReadingFileURLsOnly: true
        ]) as? [URL] ?? []
        guard !urls.isEmpty else { return false }
        return onDropURLs?(tileIndex, urls) ?? false
    }

    // MARK: - Hold

    private func armHoldTimer() {
        cancelHoldTimer()
        let timer = Timer(timeInterval: holdDuration, repeats: false) { [weak self] _ in
            guard let self, self.touchActive else { return }
            self.longPressFired = true
            NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
            self.onLongPress?(self)
        }
        holdTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func cancelHoldTimer() {
        holdTimer?.invalidate()
        holdTimer = nil
    }

    private func canAccept(_ sender: NSDraggingInfo) -> Bool {
        sender.draggingPasteboard.canReadObject(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        )
    }
}
