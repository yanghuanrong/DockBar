import AppKit

/// Touch Bar Dock 图标：NSButton 保证能画；`.direct` 触摸区分短按 / 长按。
final class DockTileButton: NSButton, TouchBarMouseInteractive {
    var tileIndex: Int = 0
    var onTap: ((DockTileButton) -> Void)?
    var onLongPress: ((DockTileButton) -> Void)?
    var onDropURLs: ((Int, [URL]) -> Bool)?

    private var holdTimer: Timer?
    private var longPressFired = false
    private var touchActive = false
    private let holdDuration: TimeInterval = 0.45
    private var isFrontmostBackground = false
    private var isMouseHovered = false
    private var isDragHovered = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        commonInit()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonInit()
    }

    private func commonInit() {
        bezelStyle = .regularSquare
        isBordered = false
        imagePosition = .imageOnly
        imageScaling = .scaleProportionallyDown
        focusRingType = .none
        // 只在图标按钮上开 direct，避免整段 scrollView 开 direct 导致黑屏
        allowedTouchTypes = [.direct]
        // 不用 target/action，避免和长按抢事件
        target = nil
        action = nil
        registerForDraggedTypes([.fileURL])
    }

    override var tag: Int {
        get { tileIndex }
        set { tileIndex = newValue }
    }

    func setFrontmostBackground(_ isFrontmost: Bool) {
        isFrontmostBackground = isFrontmost
        updateLayerAppearance()
    }

    func setMouseHovered(_ hovered: Bool) {
        guard isMouseHovered != hovered else { return }
        isMouseHovered = hovered
        updateLayerAppearance()
    }

    func handleMouseDragHovered(_ hovered: Bool) {
        guard isDragHovered != hovered else { return }
        isDragHovered = hovered
        updateLayerAppearance()
    }

    func handleMouseClick() {
        onTap?(self)
    }

    func handleMouseSecondaryClick() {
        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
        onLongPress?(self)
    }

    func handleMouseFileDrop(_ urls: [URL]) -> Bool {
        onDropURLs?(tileIndex, urls) ?? false
    }

    private func updateLayerAppearance() {
        wantsLayer = true
        layer?.cornerRadius = 6
        if isDragHovered {
            layer?.backgroundColor = NSColor.systemBlue.withAlphaComponent(0.42).cgColor
            layer?.borderWidth = 1
            layer?.borderColor = NSColor.systemBlue.withAlphaComponent(0.85).cgColor
        } else if isMouseHovered {
            layer?.backgroundColor = NSColor.white.withAlphaComponent(isFrontmostBackground ? 0.34 : 0.22).cgColor
            layer?.borderWidth = 0.75
            layer?.borderColor = NSColor.white.withAlphaComponent(0.35).cgColor
        } else {
            layer?.backgroundColor = isFrontmostBackground
                ? NSColor.darkGray.cgColor
                : NSColor.clear.cgColor
            layer?.borderWidth = 0
            layer?.borderColor = nil
        }
    }

    // MARK: - Touch Bar

    override func touchesBegan(with event: NSEvent) {
        touchActive = true
        longPressFired = false
        armHoldTimer()
    }

    override func touchesMoved(with event: NSEvent) {
        guard touchActive, let touch = event.touches(for: self).first else { return }
        if !bounds.insetBy(dx: -8, dy: -8).contains(touch.location(in: self)) {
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

    // MARK: - Mouse（调试）

    override func mouseDown(with event: NSEvent) {
        touchActive = true
        longPressFired = false
        armHoldTimer()
        // 不调用 super，避免 NSButton tracking 吃掉长按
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

    private func armHoldTimer() {
        cancelHoldTimer()
        let timer = Timer(timeInterval: holdDuration, repeats: false) { [weak self] _ in
            guard let self else { return }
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
