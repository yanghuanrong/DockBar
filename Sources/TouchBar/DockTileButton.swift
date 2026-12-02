import AppKit

/// Touch Bar Dock 图标：尽量贴近系统 NSButton，保证能画出来。
/// 长按先走 mouseDown 计时；不改 allowedTouchTypes，避免整条黑屏。
final class DockTileButton: NSButton {
    var tileIndex: Int = 0
    var onTap: ((DockTileButton) -> Void)?
    var onLongPress: ((DockTileButton) -> Void)?
    var onDropURLs: ((Int, [URL]) -> Bool)?

    private var holdTimer: Timer?
    private var longPressFired = false
    private let holdDuration: TimeInterval = 0.5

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
        target = self
        action = #selector(handleClick)
        registerForDraggedTypes([.fileURL])
    }

    override var tag: Int {
        get { tileIndex }
        set { tileIndex = newValue }
    }

    @objc private func handleClick() {
        if longPressFired {
            longPressFired = false
            return
        }
        onTap?(self)
    }

    override func mouseDown(with event: NSEvent) {
        longPressFired = false
        armHoldTimer()
        super.mouseDown(with: event)
        cancelHoldTimer()
    }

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
