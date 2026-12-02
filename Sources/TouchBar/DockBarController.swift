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
        static let badgePollInterval: TimeInterval = 1.0
        static let badgeTag = 91001
    }

    private enum Mode {
        case dock
        case actions
    }

    private let trayID = NSTouchBarItem.Identifier("com.yanghuanrong.touchbar.tray")
    private let dockID = NSTouchBarItem.Identifier("com.yanghuanrong.touchbar.dock")
    private let actionsID = NSTouchBarItem.Identifier("com.yanghuanrong.touchbar.actions")
    private let escSpacerID = NSTouchBarItem.Identifier("com.yanghuanrong.touchbar.esc.spacer")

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
        bar.escapeKeyReplacementItemIdentifier = escSpacerID
        return bar
    }()

    private let scrollView = NSScrollView()
    private let stackView = NSStackView()
    private let actionsScrollView = NSScrollView()
    private let actionsStackView = NSStackView()
    private var tiles: [DockTile] = []
    private var buttons: [DockTileButton] = []
    private var observers: [NSObjectProtocol] = []
    private var runningAppsObservation: NSKeyValueObservation?
    private var keepAliveTimer: Timer?
    private var badgeTimer: Timer?
    private var refreshWorkItem: DispatchWorkItem?
    private var isStarted = false
    private var lastInteractionAt = Date.distantPast
    private var lastBadgeFingerprint = ""
    private var launchingKeys = Set<String>()
    private var bounceTimer: Timer?
    private var bouncePhase = 0
    private var mode: Mode = .dock
    private var actionTile: DockTile?
    private var actionWindows: [DockAppMenu.WindowItem] = []

    func start() {
        guard !isStarted else { return }
        isStarted = true
        DebugLog.write("DockBarController.start available=\(TouchBarBridge.isAvailable) mode=\(TouchBarSetup.presentationMode ?? "nil")")

        TouchBarBridge.hideCloseBox()
        configureScrollView()
        configureActionsScrollView()
        startObserving()
        refresh(forceRebuild: true)
        TouchBarSetup.applyLayout(showControlStrip: Settings.showControlStrip)
        syncTrayItem()

        if Settings.enabled {
            presentDock()
            DebugLog.write(
                "DockBarController.presented visible=\(touchBar.isVisible) items=\(tiles.count) controlStrip=\(Settings.showControlStrip)"
            )
        }

        keepAliveTimer = Timer.scheduledTimer(withTimeInterval: Metrics.keepAliveInterval, repeats: true) { [weak self] _ in
            self?.keepAlive()
        }
        badgeTimer = Timer.scheduledTimer(withTimeInterval: Metrics.badgePollInterval, repeats: true) { [weak self] _ in
            self?.pollBadges()
        }
    }

    func stop() {
        guard isStarted else { return }
        isStarted = false
        keepAliveTimer?.invalidate()
        keepAliveTimer = nil
        badgeTimer?.invalidate()
        badgeTimer = nil
        bounceTimer?.invalidate()
        bounceTimer = nil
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
        if enabled { presentDock() } else { dismiss() }
    }

    func reloadFromSettings() {
        refresh(forceRebuild: true)
        if Settings.enabled { presentDock() }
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
        if identifier == actionsID {
            let item = NSCustomTouchBarItem(identifier: identifier)
            item.view = actionsScrollView
            return item
        }
        guard identifier == dockID else { return nil }
        let item = NSCustomTouchBarItem(identifier: identifier)
        item.view = scrollView
        return item
    }

    private func presentDock() {
        mode = .dock
        actionTile = nil
        actionWindows = []
        switchPresentedIdentifiers([dockID], reason: "dock")
    }

    private func presentActions(for tile: DockTile) {
        DebugLog.write("presentActions begin app=\(tile.displayName)")
        mode = .actions
        actionTile = tile
        actionWindows = tile.kind == .app ? DockAppMenu.windows(for: tile) : []
        rebuildActionsBar()
        switchPresentedIdentifiers([actionsID], reason: "actions")
        DebugLog.write("presentActions ready windows=\(actionWindows.count)")
    }

    private func switchPresentedIdentifiers(_ ids: [NSTouchBarItem.Identifier], reason: String) {
        guard TouchBarBridge.isAvailable, Settings.enabled else { return }
        let placement: Int64 = Settings.showControlStrip ? 0 : 1
        // 先 dismiss 再改 identifiers，再 present，避免黑屏
        TouchBarBridge.dismiss(touchBar)
        touchBar.defaultItemIdentifiers = ids
        TouchBarBridge.hideCloseBox()
        TouchBarBridge.present(touchBar, trayIdentifier: trayID, placement: placement)
        DebugLog.write("switchPresented reason=\(reason) ids=\(ids.map(\.rawValue)) placement=\(placement)")
    }

    private func presentCurrent() {
        guard TouchBarBridge.isAvailable, Settings.enabled else { return }
        let placement: Int64 = Settings.showControlStrip ? 0 : 1
        TouchBarBridge.hideCloseBox()
        TouchBarBridge.present(touchBar, trayIdentifier: trayID, placement: placement)
    }

    func reloadLayout() {
        TouchBarSetup.applyLayout(showControlStrip: Settings.showControlStrip)
        syncTrayItem()
        dismiss()
        if Settings.enabled {
            presentDock()
        }
    }

    private func dismiss() {
        TouchBarBridge.dismiss(touchBar)
    }

    @objc private func trayPressed() {
        DebugLog.write("trayPressed")
        presentDock()
    }

    private func keepAlive() {
        guard Settings.enabled, TouchBarBridge.isAvailable else { return }
        if Date().timeIntervalSince(lastInteractionAt) < 1.5 { return }
        presentCurrent()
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

    private func configureActionsScrollView() {
        actionsStackView.orientation = .horizontal
        actionsStackView.alignment = .centerY
        actionsStackView.spacing = 6
        actionsStackView.edgeInsets = NSEdgeInsets(top: 0, left: 4, bottom: 0, right: 8)

        actionsScrollView.documentView = actionsStackView
        actionsScrollView.hasHorizontalScroller = false
        actionsScrollView.hasVerticalScroller = false
        actionsScrollView.horizontalScrollElasticity = .allowed
        actionsScrollView.verticalScrollElasticity = .none
        actionsScrollView.borderType = .noBorder
        actionsScrollView.drawsBackground = false
        actionsScrollView.scrollerStyle = .overlay
        actionsScrollView.autohidesScrollers = true
        actionsScrollView.frame = NSRect(x: 0, y: 0, width: Metrics.maxWidth, height: Metrics.barHeight)
    }

    private func rebuildActionsBar() {
        actionsStackView.arrangedSubviews.forEach { $0.removeFromSuperview() }
        guard let tile = actionTile else { return }

        let back = TouchBarChipButton(title: "返回")
        back.onTap = { [weak self] in
            self?.lastInteractionAt = Date()
            self?.presentDock()
        }
        actionsStackView.addArrangedSubview(back)

        let titleLabel = NSTextField(labelWithString: tile.displayName.truncated(to: 10))
        titleLabel.textColor = .white
        titleLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        titleLabel.isBezeled = false
        titleLabel.drawsBackground = false
        titleLabel.allowedTouchTypes = []
        actionsStackView.addArrangedSubview(titleLabel)

        switch tile.kind {
        case .app:
            let openTitle = tile.isRunning ? "显示" : "打开"
            actionsStackView.addArrangedSubview(chip(openTitle) { [weak self] in
                self?.runActionOpen(tile)
            })
            if tile.isRunning {
                actionsStackView.addArrangedSubview(chip("隐藏") { [weak self] in
                    self?.runActionHide(tile)
                })
                actionsStackView.addArrangedSubview(chip("退出") { [weak self] in
                    self?.runActionQuit(tile)
                })
            }
            if !tile.isTemporary, tile.url != nil {
                actionsStackView.addArrangedSubview(chip("前移") { [weak self] in
                    self?.movePinned(tile, direction: -1)
                    self?.presentDock()
                })
                actionsStackView.addArrangedSubview(chip("后移") { [weak self] in
                    self?.movePinned(tile, direction: 1)
                    self?.presentDock()
                })
            }
            for window in actionWindows.prefix(10) {
                let name = window.isMinimized ? "\(window.title.truncated(to: 12))↓" : window.title.truncated(to: 14)
                let wid = window.windowID
                actionsStackView.addArrangedSubview(chip(name) { [weak self] in
                    self?.lastInteractionAt = Date()
                    _ = DockAppMenu.showWindow(tile: tile, windowID: wid)
                    self?.presentDock()
                    self?.scheduleRefresh(forceRebuild: false, debounce: 0.2)
                })
            }
        case .folder, .trash:
            actionsStackView.addArrangedSubview(chip("打开") { [weak self] in
                self?.runActionOpen(tile)
            })
            if tile.kind == .folder, let url = tile.url {
                actionsStackView.addArrangedSubview(chip("Finder") { [weak self] in
                    self?.lastInteractionAt = Date()
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                    self?.presentDock()
                })
            }
        case .divider:
            break
        }

        actionsStackView.layoutSubtreeIfNeeded()
        let width = max(actionsStackView.fittingSize.width, 200)
        actionsStackView.setFrameSize(NSSize(width: width, height: Metrics.barHeight))
    }

    private func chip(_ title: String, action: @escaping () -> Void) -> TouchBarChipButton {
        let button = TouchBarChipButton(title: title)
        button.onTap = { [weak self] in
            self?.lastInteractionAt = Date()
            action()
        }
        return button
    }

    private func runActionOpen(_ tile: DockTile) {
        if tile.kind == .app, !tile.isRunning, let key = launchingKey(for: tile) {
            launchingKeys.insert(key)
            startBounce()
        }
        AppSwitcher.open(tile)
        presentDock()
        scheduleRefresh(forceRebuild: false, debounce: 0.2)
    }

    private func runActionHide(_ tile: DockTile) {
        _ = DockAppMenu.hide(tile: tile)
        presentDock()
        scheduleRefresh(forceRebuild: false, debounce: 0.2)
    }

    private func runActionQuit(_ tile: DockTile) {
        _ = DockAppMenu.quit(tile: tile)
        presentDock()
        scheduleRefresh(forceRebuild: false, debounce: 0.3)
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
            case .app, .trash, .folder:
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

    private func makeButton(tile: DockTile, index: Int) -> DockTileButton {
        let button = DockTileButton(frame: NSRect(x: 0, y: 0, width: Metrics.tileWidth, height: Metrics.barHeight))
        button.tileIndex = index
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: Metrics.tileWidth),
            button.heightAnchor.constraint(equalToConstant: Metrics.barHeight)
        ])

        button.onTap = { [weak self] sender in
            self?.tileClicked(sender)
        }
        button.onLongPress = { [weak self] sender in
            self?.tileLongPressed(sender)
        }
        button.onDropURLs = { [weak self] index, urls in
            self?.handleDrop(at: index, urls: urls) ?? false
        }

        applyAppearance(to: button, tile: tile)
        return button
    }

    private func applyAppearances() {
        var buttonIndex = 0
        for (index, tile) in tiles.enumerated() {
            guard tile.kind == .app || tile.kind == .trash || tile.kind == .folder else { continue }
            guard buttonIndex < buttons.count else { break }
            let button = buttons[buttonIndex]
            button.tileIndex = index
            applyAppearance(to: button, tile: tile)
            buttonIndex += 1
        }
    }

    private func applyAppearance(to button: DockTileButton, tile: DockTile) {
        var displayTile = tile
        if tile.kind == .app, let key = launchingKey(for: tile), launchingKeys.contains(key) {
            displayTile.isLaunching = true
            if tile.isRunning {
                launchingKeys.remove(key)
                displayTile.isLaunching = false
                stopBounceIfIdle()
            }
        }

        if let url = displayTile.url, let image = IconCache.image(for: url, pointSize: Metrics.iconSize) {
            button.image = image
        } else if displayTile.kind == .folder {
            button.image = NSImage(systemSymbolName: "folder.fill", accessibilityDescription: "Folder")
        } else {
            button.image = nil
        }

        let idleAlpha: CGFloat = (displayTile.isRunning || displayTile.kind == .trash || displayTile.kind == .folder) ? 1 : 0.42
        button.wantsLayer = true
        if displayTile.isLaunching {
            let bounce = abs(sin(Double(bouncePhase) * .pi / 5))
            button.alphaValue = CGFloat(0.55 + 0.45 * bounce)
            button.layer?.transform = CATransform3DMakeTranslation(0, CGFloat(bounce * 3 - 1.5), 0)
        } else {
            button.alphaValue = idleAlpha
            button.layer?.transform = CATransform3DIdentity
        }

        button.layer?.cornerRadius = 6
        button.layer?.backgroundColor = displayTile.isFrontmost
            ? NSColor.darkGray.cgColor
            : NSColor.clear.cgColor
        applyBadge(to: button, label: displayTile.badgeLabel)
        button.toolTip = displayTile.displayName
    }

    private func handleDrop(at index: Int, urls: [URL]) -> Bool {
        guard index >= 0, index < tiles.count, !urls.isEmpty else { return false }
        let tile = tiles[index]
        lastInteractionAt = Date()

        switch tile.kind {
        case .app:
            guard let appURL = tile.url else { return false }
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.open(urls, withApplicationAt: appURL, configuration: config) { _, error in
                if let error {
                    DebugLog.write("drop.open error=\(error.localizedDescription)")
                }
            }
            return true
        case .folder, .trash:
            guard let folder = tile.url else { return false }
            for url in urls {
                let dest = folder.appendingPathComponent(url.lastPathComponent)
                try? FileManager.default.copyItem(at: url, to: dest)
            }
            return true
        case .divider:
            return false
        }
    }

    private func applyBadge(to button: DockTileButton, label: String?) {
        let badge = badgeView(on: button)
        let text = label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !text.isEmpty else {
            badge.isHidden = true
            badge.stringValue = ""
            return
        }

        let display = text.count > 3 ? "…" : text
        badge.stringValue = display
        badge.isHidden = false
        badge.sizeToFit()
        let width = max(badge.bounds.width + 4, 12)
        let height: CGFloat = 12
        badge.frame = NSRect(
            x: button.bounds.width - width - 1,
            y: button.bounds.height - height - 1,
            width: width,
            height: height
        )
    }

    private func badgeView(on button: DockTileButton) -> NSTextField {
        if let existing = button.viewWithTag(Metrics.badgeTag) as? NSTextField {
            return existing
        }
        let field = NSTextField(labelWithString: "")
        field.tag = Metrics.badgeTag
        field.isBezeled = false
        field.isEditable = false
        field.isSelectable = false
        field.drawsBackground = true
        field.backgroundColor = NSColor.systemRed
        field.textColor = .white
        field.font = .systemFont(ofSize: 8, weight: .bold)
        field.alignment = .center
        field.wantsLayer = true
        field.layer?.cornerRadius = 6
        field.layer?.masksToBounds = true
        field.isHidden = true
        // 角标不拦截触摸
        field.allowedTouchTypes = []
        button.addSubview(field)
        return field
    }

    private func pollBadges() {
        guard isStarted, Settings.enabled else { return }
        let nextFingerprint = DockBadgeStore.badgesByBundleID()
            .map { "\($0.key):\($0.value)" }
            .sorted()
            .joined(separator: "|")
        guard nextFingerprint != lastBadgeFingerprint else { return }
        lastBadgeFingerprint = nextFingerprint
        scheduleRefresh(forceRebuild: false, debounce: 0.05)
    }

    @objc private func tileClicked(_ sender: DockTileButton) {
        lastInteractionAt = Date()
        let index = sender.tileIndex
        guard index >= 0, index < tiles.count else {
            DebugLog.write("tileClicked invalid tag=\(index)")
            return
        }
        let tile = tiles[index]
        DebugLog.write("tileClicked index=\(index) bundle=\(tile.bundleID ?? tile.url?.lastPathComponent ?? "?")")
        if tile.kind == DockTile.Kind.app, !tile.isRunning, let key = launchingKey(for: tile) {
            launchingKeys.insert(key)
            startBounce()
        }
        AppSwitcher.open(tile)
        scheduleRefresh(forceRebuild: false, debounce: 0.2)
    }

    private func tileLongPressed(_ button: DockTileButton) {
        lastInteractionAt = Date()
        let index = button.tileIndex
        guard index >= 0, index < tiles.count else { return }
        let tile = tiles[index]
        guard tile.kind == .app || tile.kind == .folder || tile.kind == .trash else { return }
        DebugLog.write("tileLongPressed index=\(index) bundle=\(tile.bundleID ?? tile.url?.lastPathComponent ?? "?")")
        presentActions(for: tile)
    }

    private func movePinned(_ tile: DockTile, direction: Int) {
        guard let url = tile.url else { return }
        let pinned = tiles.filter { $0.kind == .app && !$0.isTemporary && $0.url != nil }
        guard let index = pinned.firstIndex(where: { $0.url == url }) else { return }
        let targetIndex = index + direction
        guard pinned.indices.contains(targetIndex), let targetURL = pinned[targetIndex].url else { return }
        _ = DockOrderStore.movePinnedApp(from: url, to: targetURL)
        scheduleRefresh(forceRebuild: true, debounce: 0.5)
    }

    private func launchingKey(for tile: DockTile) -> String? {
        tile.bundleID ?? tile.url?.path
    }

    private func startBounce() {
        guard bounceTimer == nil else { return }
        bouncePhase = 0
        bounceTimer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.bouncePhase += 1
            if self.launchingKeys.isEmpty {
                self.stopBounceIfIdle()
                return
            }
            // 超时 12s 清掉卡死的 launching 状态
            if self.bouncePhase > 150 {
                self.launchingKeys.removeAll()
                self.stopBounceIfIdle()
                return
            }
            self.applyAppearances()
            self.scheduleRefresh(forceRebuild: false, debounce: 0.2)
        }
    }

    private func stopBounceIfIdle() {
        guard launchingKeys.isEmpty else { return }
        bounceTimer?.invalidate()
        bounceTimer = nil
        bouncePhase = 0
        applyAppearances()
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
            self.presentDock()
            DebugLog.write("recover visible=\(self.touchBar.isVisible)")
        }
    }
}

private extension String {
    func truncated(to max: Int) -> String {
        guard count > max else { return self }
        return String(prefix(max - 1)) + "…"
    }
}
