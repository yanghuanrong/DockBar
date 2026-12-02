import AppKit

/// Touch Bar Dock。
/// 点击用 NSButton（Touch Bar 触摸最稳）；激活对齐 Pock 的 launch/activate。
final class DockBarController: NSObject, NSTouchBarDelegate {
    private enum Metrics {
        static let tileWidth: CGFloat = 40
        static let dividerWidth: CGFloat = 10
        static let iconSize: CGFloat = 24
        static let barHeight: CGFloat = 30
        static let maxWidth: CGFloat = 1000
        static let keepAliveInterval: TimeInterval = 8.0
    }

    private let trayID = NSTouchBarItem.Identifier("com.yanghuanrong.touchbar.tray")
    private let dockID = NSTouchBarItem.Identifier("com.yanghuanrong.touchbar.dock")

    private lazy var trayItem: NSCustomTouchBarItem = {
        let item = NSCustomTouchBarItem(identifier: trayID)
        let button = NSButton(
            image: NSImage(systemSymbolName: "dock.rectangle", accessibilityDescription: "Dock")
                ?? NSImage(size: NSSize(width: 20, height: 20)),
            target: self,
            action: #selector(trayPressed)
        )
        button.bezelColor = .clear
        item.view = button
        return item
    }()

    private lazy var touchBar: NSTouchBar = {
        let bar = NSTouchBar()
        bar.delegate = self
        bar.defaultItemIdentifiers = [dockID]
        // 占住 Escape 槽但不画按钮，避免系统 modal 在左侧塞 x / esc 占位
        bar.escapeKeyReplacementItemIdentifier = .init("com.yanghuanrong.touchbar.esc.spacer")
        return bar
    }()

    private let escSpacerID = NSTouchBarItem.Identifier("com.yanghuanrong.touchbar.esc.spacer")

    private let scrollView = NSScrollView()
    private let stackView = NSStackView()
    private var tiles: [DockTile] = []
    private var buttons: [NSButton] = []
    private var observers: [NSObjectProtocol] = []
    private var runningAppsObservation: NSKeyValueObservation?
    private var keepAliveTimer: Timer?
    private var refreshWorkItem: DispatchWorkItem?
    private var isStarted = false
    private var lastInteractionAt = Date.distantPast

    func start() {
        guard !isStarted else { return }
        isStarted = true
        DebugLog.write("DockBarController.start available=\(TouchBarBridge.isAvailable) mode=\(TouchBarSetup.presentationMode ?? "nil")")

        TouchBarBridge.hideCloseBox()
        configureScrollView()
        startObserving()
        refresh(forceRebuild: true)
        TouchBarSetup.applyLayout(showControlStrip: Settings.showControlStrip)
        syncTrayItem()

        if Settings.enabled {
            present()
            DebugLog.write(
                "DockBarController.presented visible=\(touchBar.isVisible) items=\(tiles.count) controlStrip=\(Settings.showControlStrip)"
            )
        }

        keepAliveTimer = Timer.scheduledTimer(withTimeInterval: Metrics.keepAliveInterval, repeats: true) { [weak self] _ in
            self?.keepAlive()
        }
    }

    func stop() {
        guard isStarted else { return }
        isStarted = false
        keepAliveTimer?.invalidate()
        keepAliveTimer = nil
        refreshWorkItem?.cancel()
        stopObserving()
        dismiss()
        TouchBarBridge.removeTrayItem(trayItem)
        DebugLog.write("DockBarController.stop")
    }

    /// Control Strip 模式不注入托盘图标（会挤在音量旁）；占满模式才保留，方便关掉后点回 Dock。
    private func syncTrayItem() {
        if Settings.showControlStrip {
            TouchBarBridge.removeTrayItem(trayItem)
        } else {
            TouchBarBridge.addTrayItem(trayItem)
        }
    }

    func setEnabled(_ enabled: Bool) {
        if enabled { present() } else { dismiss() }
    }

    func reloadFromSettings() {
        refresh(forceRebuild: true)
        if Settings.enabled { present() }
    }

    func debugSwitchToFinder() {
        DebugLog.write("debugSwitchToFinder")
        _ = AppSwitcher.launch(bundleIdentifier: "com.apple.finder", fallbackURL: nil)
    }

    func touchBar(_ touchBar: NSTouchBar, makeItemForIdentifier identifier: NSTouchBarItem.Identifier) -> NSTouchBarItem? {
        if identifier == escSpacerID {
            let item = NSCustomTouchBarItem(identifier: identifier)
            let spacer = NSView(frame: .zero)
            spacer.setFrameSize(.zero)
            item.view = spacer
            return item
        }
        guard identifier == dockID else { return nil }
        let item = NSCustomTouchBarItem(identifier: identifier)
        item.view = scrollView
        return item
    }

    private func present() {
        guard TouchBarBridge.isAvailable, Settings.enabled else { return }
        let placement: Int64 = Settings.showControlStrip ? 0 : 1
        TouchBarBridge.present(touchBar, trayIdentifier: trayID, placement: placement)
        TouchBarBridge.hideLingeringCloseControls()
    }

    func reloadLayout() {
        TouchBarSetup.applyLayout(showControlStrip: Settings.showControlStrip)
        syncTrayItem()
        dismiss()
        if Settings.enabled {
            present()
        }
    }

    private func dismiss() {
        TouchBarBridge.dismiss(touchBar)
    }

    @objc private func trayPressed() {
        DebugLog.write("trayPressed")
        present()
    }

    private func keepAlive() {
        guard Settings.enabled, TouchBarBridge.isAvailable else { return }
        if Date().timeIntervalSince(lastInteractionAt) < 1.5 { return }
        present()
    }

    private func configureScrollView() {
        stackView.orientation = .horizontal
        stackView.alignment = .centerY
        stackView.spacing = 2
        stackView.edgeInsets = NSEdgeInsets(top: 0, left: 4, bottom: 0, right: 4)

        scrollView.documentView = stackView
        scrollView.hasHorizontalScroller = false
        scrollView.hasVerticalScroller = false
        scrollView.horizontalScrollElasticity = .allowed
        scrollView.verticalScrollElasticity = .none
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
        scrollView.scrollerStyle = .overlay
        scrollView.autohidesScrollers = true
        scrollView.frame = NSRect(x: 0, y: 0, width: Metrics.maxWidth, height: Metrics.barHeight)
    }

    private func scheduleRefresh(forceRebuild: Bool, debounce: TimeInterval = 0.15) {
        refreshWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.refresh(forceRebuild: forceRebuild)
        }
        refreshWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + debounce, execute: work)
    }

    private func refresh(forceRebuild: Bool) {
        let interacting = Date().timeIntervalSince(lastInteractionAt) < 0.8
        let next = DockModel.tiles(
            showPinned: Settings.showPinned,
            hideFinder: Settings.hideFinder,
            showTrash: Settings.showTrash
        )
        let sameSlots = next.count == tiles.count
            && zip(next, tiles).allSatisfy { $0.isSameSlot(as: $1) }

        if sameSlots || (interacting && !forceRebuild) {
            tiles = next
            applyAppearances()
            return
        }

        if interacting {
            tiles = next
            scheduleRefresh(forceRebuild: true, debounce: 0.85)
            return
        }

        tiles = next
        rebuildButtons()
        DebugLog.write("rebuildButtons count=\(tiles.count)")
    }

    private func rebuildButtons() {
        stackView.arrangedSubviews.forEach { $0.removeFromSuperview() }
        buttons.removeAll()

        for (index, tile) in tiles.enumerated() {
            switch tile.kind {
            case .divider:
                stackView.addArrangedSubview(makeDivider())
            case .app, .trash:
                let button = makeButton(tile: tile, index: index)
                buttons.append(button)
                stackView.addArrangedSubview(button)
            }
        }

        stackView.layoutSubtreeIfNeeded()
        let width = max(stackView.fittingSize.width, 200)
        stackView.setFrameSize(NSSize(width: width, height: Metrics.barHeight))
    }

    private func makeDivider() -> NSView {
        let view = NSView(frame: NSRect(x: 0, y: 0, width: Metrics.dividerWidth, height: Metrics.barHeight))
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.22).cgColor
        view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            view.widthAnchor.constraint(equalToConstant: 2),
            view.heightAnchor.constraint(equalToConstant: 18)
        ])
        return view
    }

    private func makeButton(tile: DockTile, index: Int) -> NSButton {
        let button = NSButton(frame: NSRect(x: 0, y: 0, width: Metrics.tileWidth, height: Metrics.barHeight))
        button.bezelStyle = .regularSquare
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleProportionallyDown
        button.focusRingType = .none
        button.tag = index
        button.target = self
        button.action = #selector(tileClicked(_:))
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: Metrics.tileWidth),
            button.heightAnchor.constraint(equalToConstant: Metrics.barHeight)
        ])
        applyAppearance(to: button, tile: tile)
        return button
    }

    private func applyAppearances() {
        var buttonIndex = 0
        for (index, tile) in tiles.enumerated() {
            guard tile.kind == .app || tile.kind == .trash else { continue }
            guard buttonIndex < buttons.count else { break }
            let button = buttons[buttonIndex]
            button.tag = index
            applyAppearance(to: button, tile: tile)
            buttonIndex += 1
        }
    }

    private func applyAppearance(to button: NSButton, tile: DockTile) {
        if let url = tile.url, let image = IconCache.image(for: url, pointSize: Metrics.iconSize) {
            button.image = image
        } else {
            button.image = nil
        }
        button.alphaValue = (tile.isRunning || tile.kind == .trash) ? 1 : 0.42
        button.wantsLayer = true
        button.layer?.cornerRadius = 6
        button.layer?.backgroundColor = tile.isFrontmost
            ? NSColor.darkGray.cgColor
            : NSColor.clear.cgColor
    }

    @objc private func tileClicked(_ sender: NSButton) {
        lastInteractionAt = Date()
        let index = sender.tag
        guard index >= 0, index < tiles.count else {
            DebugLog.write("tileClicked invalid tag=\(index)")
            return
        }
        let tile = tiles[index]
        DebugLog.write("tileClicked index=\(index) bundle=\(tile.bundleID ?? tile.url?.lastPathComponent ?? "?")")
        AppSwitcher.open(tile)
        scheduleRefresh(forceRebuild: false, debounce: 0.2)
    }

    private func startObserving() {
        let workspace = NSWorkspace.shared.notificationCenter
        observers.append(workspace.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            self?.scheduleRefresh(forceRebuild: false, debounce: 0.05)
        })
        observers.append(workspace.addObserver(forName: NSWorkspace.didDeactivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            self?.scheduleRefresh(forceRebuild: false, debounce: 0.05)
        })
        observers.append(workspace.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            self?.scheduleRefresh(forceRebuild: false, debounce: 0.2)
        })
        observers.append(workspace.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            self?.scheduleRefresh(forceRebuild: false, debounce: 0.2)
        })
        observers.append(workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.recover()
        })
        observers.append(workspace.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.recover()
        })
        observers.append(workspace.addObserver(forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.recover()
        })

        let dockDist = DistributedNotificationCenter.default()
        observers.append(dockDist.addObserver(forName: Notification.Name("com.apple.dock.prefchanged"), object: nil, queue: .main) { [weak self] _ in
            IconCache.clear()
            self?.scheduleRefresh(forceRebuild: true, debounce: 0.3)
        })

        runningAppsObservation = NSWorkspace.shared.observe(\.runningApplications, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async {
                self?.scheduleRefresh(forceRebuild: false, debounce: 0.25)
            }
        }
    }

    private func stopObserving() {
        let workspace = NSWorkspace.shared.notificationCenter
        let dockDist = DistributedNotificationCenter.default()
        for observer in observers {
            workspace.removeObserver(observer)
            dockDist.removeObserver(observer)
            NotificationCenter.default.removeObserver(observer)
        }
        observers.removeAll()
        runningAppsObservation?.invalidate()
        runningAppsObservation = nil
    }

    private func recover() {
        guard Settings.enabled else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self else { return }
            self.syncTrayItem()
            self.refresh(forceRebuild: true)
            self.present()
            DebugLog.write("recover visible=\(self.touchBar.isVisible)")
        }
    }
}
