import AppKit

/// Touch Bar Dock。
/// 点击用 NSButton（Touch Bar 触摸最稳）；激活对齐 Pock 的 launch/activate。
final class DockBarController: NSObject, NSTouchBarDelegate {
    private enum Metrics {
        static let dividerWidth: CGFloat = 10
        static let barHeight: CGFloat = 30
        static let maxWidth: CGFloat = 1000
        static let keepAliveInterval: TimeInterval = 8.0
        static let badgePollInterval: TimeInterval = 3.0
        static let badgeTag = 91001
    }

    private var tileWidth: CGFloat { CGFloat(Settings.dockTileWidth) }
    private var iconSize: CGFloat { Settings.dockIconPointSize }
    private var iconSpacing: CGFloat { CGFloat(Settings.dockIconSpacing) }

    private enum Mode {
        case dock
        case actions
    }

    /// 避免 reconcileWidth → present → 再 reconcile 的反馈环
    private var suppressWidthReconcile = false
    private var lastIntegrityRepairAt = Date.distantPast

    private let trayID = NSTouchBarItem.Identifier("com.yanghuanrong.dockbar.tray")
    private let dockID = NSTouchBarItem.Identifier("com.yanghuanrong.dockbar.dock")
    private let actionsID = NSTouchBarItem.Identifier("com.yanghuanrong.dockbar.actions")
    /// 占住 Escape 槽，避免系统 modal 画默认关闭钮 x（零尺寸，不占视觉空间）。
    private let escSpacerID = NSTouchBarItem.Identifier("com.yanghuanrong.dockbar.esc.spacer")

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
        bar.escapeKeyReplacementItemIdentifier = escSpacerID
        return bar
    }()

    private let scrollView = NSScrollView()
    private let stackView = NSStackView()
    /// 固定视口宽度，防止系统把 Dock item 拉满整条导致无法滚动。
    private let dockViewport = FixedWidthTouchBarView()
    /// 必须缓存 item：每次 makeItem 新建会把同一 view 挪到新 container，旧 container 变 0×0+hidden，图标全没。
    private lazy var dockItem: NSCustomTouchBarItem = {
        let item = NSCustomTouchBarItem(identifier: dockID)
        item.view = dockViewport
        return item
    }()
    private lazy var actionsItem: NSCustomTouchBarItem = {
        let item = NSCustomTouchBarItem(identifier: actionsID)
        item.view = actionsViewport
        return item
    }()
    private let actionsScrollView = NSScrollView()
    private let actionsStackView = NSStackView()
    private let actionsViewport = FixedWidthTouchBarView()
    private var tiles: [DockTile] = []
    private var buttons: [DockTileButton] = []
    private var observers: [NSObjectProtocol] = []
    private var runningAppsObservation: NSKeyValueObservation?
    private var keepAliveTimer: Timer?
    private var badgeTimer: Timer?
    private var refreshWorkItem: DispatchWorkItem?
    private var appActivateWorkItem: DispatchWorkItem?
    private let badgeQueue = DispatchQueue(label: "com.yanghuanrong.dockbar.badges", qos: .utility)
    private var isPollingBadges = false
    private var isStarted = false
    private var lastInteractionAt = Date.distantPast
    private var lastBadgeFingerprint = ""
    private var launchingKeys = Set<String>()
    private var bounceTimer: Timer?
    private var bouncePhase = 0
    private var mode: Mode = .dock
    private var actionTile: DockTile?
    private var actionWindows: [DockAppMenu.WindowItem] = []
    private lazy var widgetHost: WidgetHost = {
        let host = WidgetHost(widgets: [
            QuotaBoardWidget(),
            NowPlayingWidget()
        ])
        host.onStripNeedsUpdate = { [weak self] in
            guard let self, self.isStarted, Settings.enabled, self.mode == .dock else { return }
            self.presentDock(forceDismiss: false)
        }
        return host
    }()
    private lazy var mouseController: TouchBarMouseController = {
        let controller = TouchBarMouseController()
        controller.activeTouchBarViewsProvider = { [weak self] in
            self?.activeTouchBarContentViews() ?? []
        }
        controller.isTouchBarActiveProvider = { [weak self] in
            guard let self else { return false }
            return self.isStarted
                && Settings.enabled
                && TouchBarBridge.isAvailable
                && !TouchBarSetup.frontmostForcesFunctionKeys
                && self.touchBar.isVisible
        }
        controller.onInteraction = { [weak self] in
            self?.lastInteractionAt = Date()
        }
        return controller
    }()

    func start() {
        guard !isStarted else { return }
        isStarted = true
        DebugLog.write("DockBarController.start available=\(TouchBarBridge.isAvailable) mode=\(TouchBarSetup.presentationMode ?? "nil")")

        TouchBarBridge.hideCloseBox()
        configureScrollView()
        configureActionsScrollView()
        syncTrayItem()
        widgetHost.start()
        startObserving()
        refresh(forceRebuild: true)

        if Settings.enabled {
            presentDock(forceDismiss: false)
            DebugLog.write(
                "DockBarController.presented visible=\(touchBar.isVisible) items=\(tiles.count) buttons=\(buttons.count) controlStrip=\(Settings.showControlStrip) frontFn=\(TouchBarSetup.frontmostForcesFunctionKeys) widgets=\(widgetHost.debugSnapshot())"
            )
        }
        mouseController.start()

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
        appActivateWorkItem?.cancel()
        stopObserving()
        mouseController.stop()
        widgetHost.stop()
        dismiss()
        TouchBarBridge.removeTrayItem(trayItem)
        DebugLog.write("DockBarController.stop")
    }

    func setEnabled(_ enabled: Bool) {
        if enabled { presentDock(forceDismiss: false) } else { dismiss() }
    }

    func reloadFromSettings() {
        widgetHost.reloadSettings()
        refresh(forceRebuild: true)
        if Settings.enabled { presentDock(forceDismiss: false) }
    }

    func reloadWidgets() {
        widgetHost.reloadSettings()
    }

    func reloadMouseSupport() {
        mouseController.syncVisibilityAndGeometry(reason: "settings")
    }

    func debugProbeMouse() {
        DebugLog.write("debugMouse \(mouseController.debugProbeSnapshot())")
    }

    func debugSimulateMouse() {
        let result = mouseController.debugSimulateSequence()
        DebugLog.write("debugSimulateMouse \(result)")
    }

    private func activeTouchBarContentViews() -> [NSView] {
        if mode == .actions {
            return [actionsViewport]
        }
        return widgetHost.widgets.filter(\.isEnabled).compactMap(\.contentView) + [dockViewport]
    }

    /// 只改额度/Dock 宽度：更新 intrinsic，不 dismiss（避免拖动时黑屏）。
    func applyWidthsFromSettings(present: Bool) {
        widgetHost.applyLayout()
        applyDockViewport(contentWidth: measuredDockContentWidth())
        if mode == .actions {
            applyActionsViewport(resetScroll: false)
        } else {
            touchBar.defaultItemIdentifiers = dockIdentifiers()
        }
        if present, Settings.enabled {
            presentNow(reason: "widths")
        }
    }

    /// 只改图标间距：立刻改 stack spacing 并重算内容宽，无需等 tile 变化。
    func applyIconSpacingFromSettings() {
        stackView.spacing = iconSpacing
        stackView.layoutSubtreeIfNeeded()
        applyDockViewport(contentWidth: measuredDockContentWidth())
        if Settings.enabled {
            presentNow(reason: "spacing")
        }
    }

    /// 自动测试：模拟「切到 F 键 App → 再切回」的 dismiss/present，并探测关闭钮。
    func debugSimulateFnCycleAndProbe() {
        let esc = touchBar.escapeKeyReplacementItemIdentifier?.rawValue ?? "nil"
        DebugLog.write("debugSimulateFnCycle begin escId=\(esc)")
        TouchBarBridge.logCloseControlProbe(tag: "before-dismiss")
        TouchBarBridge.dismiss(touchBar)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self else { return }
            // 切回后强制再挂一次 escape replacement，防止系统模态重建丢配置
            self.touchBar.escapeKeyReplacementItemIdentifier = self.escSpacerID
            self.presentNow(reason: "debug-fn-return")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                TouchBarBridge.hideLingeringCloseControls()
                TouchBarBridge.logCloseControlProbe(tag: "after-scrub")
                let escItem = self.touchBar.item(forIdentifier: self.escSpacerID)
                let escNow = self.touchBar.escapeKeyReplacementItemIdentifier?.rawValue ?? "nil"
                DebugLog.write(
                    "debugSimulateFnCycle done visibleClose=\(TouchBarBridge.visibleCloseControlCount()) escId=\(escNow) escItem=\(escItem != nil) barVisible=\(self.touchBar.isVisible)"
                )
            }
        }
    }

    func debugProbeCloseControls() {
        TouchBarBridge.hideLingeringCloseControls()
        TouchBarBridge.logCloseControlProbe(tag: "manual-probe")
        let esc = touchBar.escapeKeyReplacementItemIdentifier?.rawValue ?? "nil"
        let escItem = touchBar.item(forIdentifier: escSpacerID)
        DebugLog.write(
            "debugProbe visibleClose=\(TouchBarBridge.visibleCloseControlCount()) escId=\(esc) escItem=\(escItem != nil) visible=\(touchBar.isVisible)"
        )
    }

    /// 自动测试：对第一个可操作 tile 触发长按二级条。
    func debugSimulateLongPressActions() {
        guard let index = tiles.firstIndex(where: { $0.kind == .app || $0.kind == .folder || $0.kind == .trash }) else {
            DebugLog.write("debugLongPress fail=no-tile")
            return
        }
        let tile = tiles[index]
        DebugLog.write("debugLongPress begin index=\(index) app=\(tile.displayName)")
        presentActions(for: tile)
        let ids = touchBar.defaultItemIdentifiers.map(\.rawValue)
        let actionsView = Int(actionsViewport.fixedWidth)
        let actionsContent = Int(measuredActionsContentWidth())
        let scrollable = actionsContent > actionsView
        DebugLog.write(
            "debugLongPress done mode=\(mode == .actions ? "actions" : "dock") ids=\(ids) actionViews=\(actionsStackView.arrangedSubviews.count) actionsView=\(actionsView) actionsContent=\(actionsContent) dockView=\(Settings.dockViewportWidth) scrollable=\(scrollable) barVisible=\(touchBar.isVisible)"
        )
    }

    func debugProbeWidgets() {
        let ids = (mode == .dock ? dockIdentifiers() : [actionsID]).map(\.rawValue)
        DebugLog.write("debugWidgets mode=\(mode == .actions ? "actions" : "dock") ids=\(ids) host=\(widgetHost.debugSnapshot())")
    }

    func touchBar(_ touchBar: NSTouchBar, makeItemForIdentifier identifier: NSTouchBarItem.Identifier) -> NSTouchBarItem? {
        if identifier == escSpacerID {
            // 不能用零尺寸：系统会忽略 replacement，仍画默认 x
            let item = NSCustomTouchBarItem(identifier: identifier)
            let button = NSButton(frame: NSRect(x: 0, y: 0, width: 1, height: 30))
            button.title = ""
            button.image = nil
            button.isBordered = false
            button.isTransparent = true
            button.alphaValue = 0
            button.setButtonType(.momentaryLight)
            item.view = button
            return item
        }
        if let widgetItem = widgetHost.makeItem(for: identifier) {
            return widgetItem
        }
        if identifier == actionsID {
            return actionsItem
        }
        guard identifier == dockID else { return nil }
        return dockItem
    }

    private func dockIdentifiers() -> [NSTouchBarItem.Identifier] {
        widgetHost.leadingIdentifiers() + [dockID] + widgetHost.trailingIdentifiers()
    }

    private func presentDock(forceDismiss: Bool) {
        mode = .dock
        actionTile = nil
        actionWindows = []
        touchBar.defaultItemIdentifiers = dockIdentifiers()
        if forceDismiss {
            TouchBarBridge.dismiss(touchBar)
        }
        presentNow(reason: "dock")
    }

    private func presentActions(for tile: DockTile) {
        DebugLog.write("presentActions begin app=\(tile.displayName)")
        mode = .actions
        actionTile = tile
        actionWindows = tile.kind == .app ? DockAppMenu.windows(for: tile) : []
        rebuildActionsBar()
        TouchBarBridge.dismiss(touchBar)
        touchBar.defaultItemIdentifiers = [actionsID]
        presentNow(reason: "actions")
        DebugLog.write("presentActions ready windows=\(actionWindows.count)")
    }

    private func presentNow(reason: String) {
        guard TouchBarBridge.isAvailable, Settings.enabled else { return }
        // 尊重系统「按 App 显示 F1–F12」：前台是功能键模式就让出，不抢 Touch Bar
        if TouchBarSetup.frontmostForcesFunctionKeys {
            TouchBarBridge.dismiss(touchBar)
            mouseController.syncVisibilityAndGeometry(reason: "skip-fn-keys")
            DebugLog.write("presentNow skip-fn-keys reason=\(reason) front=\(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?")")
            return
        }
        // 系统 remount Touch Bar 时经常把 item.view.frame 清成 0，不恢复就只剩黑条、看不到 icon
        restoreDockViewportFrames()
        if mode == .actions {
            restoreActionsViewportFrames()
        }
        // 每次 present 前重新挂上，避免 dismiss/切 F 键后系统丢掉 Escape replacement
        touchBar.escapeKeyReplacementItemIdentifier = escSpacerID
        // 0 = 右侧保留系统 Control Strip（音量等）；1 = Dock 占满
        let placement: Int64 = Settings.showControlStrip ? 0 : 1
        TouchBarBridge.present(touchBar, trayIdentifier: trayID, placement: placement)
        // present 后系统可能再次把 frame 清 0，立刻补回
        restoreDockViewportFrames()
        if mode == .actions {
            restoreActionsViewportFrames()
        }
        let activeViewport = mode == .actions ? actionsViewport.frame.size : dockViewport.frame.size
        let activeScroll = mode == .actions ? actionsScrollView.frame.size : scrollView.frame.size
        DebugLog.write(
            "presentNow reason=\(reason) placement=\(placement) esc=\(escSpacerID.rawValue) buttons=\(buttons.count) stackSubviews=\(stackView.arrangedSubviews.count) viewport=\(activeViewport) scroll=\(activeScroll)"
        )
        // present 后实测 App 区宽度，把 Dock 顶到 Control Strip / `<` 之前，消除黑边
        guard !suppressWidthReconcile else {
            suppressWidthReconcile = false
            mouseController.syncVisibilityAndGeometry(reason: reason)
            return
        }
        DispatchQueue.main.async { [weak self] in
            self?.reconcileWidthToMeasuredAppRegion(reason: reason)
            self?.mouseController.syncVisibilityAndGeometry(reason: reason)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            self?.reconcileWidthToMeasuredAppRegion(reason: "\(reason)-delayed")
            self?.mouseController.syncVisibilityAndGeometry(reason: "\(reason)-delayed")
        }
        // 黑屏自检：present 后系统偶尔把右侧 item 容器 hidden / 清 0，发现即修复
        scheduleIntegrityCheck(reason: reason)
    }

    /// 检查所有 widget 与 Dock 链路的容器是否被系统隐藏 / 清零；发现异常则强制重挂（8s 冷却防循环）。
    private func scheduleIntegrityCheck(reason: String) {
        for delay in [0.4, 1.5] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.verifyItemsIntegrity(reason: "\(reason)-check\(Int(delay * 10))")
            }
        }
    }

    private func verifyItemsIntegrity(reason: String) {
        guard TouchBarBridge.isAvailable, Settings.enabled, mode == .dock, touchBar.isVisible else { return }

        var violations: [String] = []
        for widget in widgetHost.widgets where widget.isEnabled {
            guard let view = widget.contentView else { continue }
            // 视图不在窗口里，或祖先容器被 hidden / 宽度归零 → 黑屏
            if view.window == nil {
                violations.append("\(widget.widgetKey):off-window")
                continue
            }
            var current: NSView? = view
            var depth = 0
            while let node = current, depth < 8 {
                if String(describing: type(of: node)).contains("ItemContainer"),
                   node.isHidden || node.frame.width < 1 {
                    violations.append("\(widget.widgetKey):container-hidden")
                    break
                }
                current = node.superview
                depth += 1
            }
        }
        // Dock 链路同检
        var node: NSView? = dockViewport
        var depth = 0
        while let current = node, depth < 8 {
            if String(describing: type(of: current)).contains("ItemContainer"),
               current.isHidden || current.frame.width < 1 {
                violations.append("dock:container-hidden")
                break
            }
            node = current.superview
            depth += 1
        }

        guard !violations.isEmpty else { return }
        DebugLog.write("integrity reason=\(reason) violations=\(violations.joined(separator: ",")) -> repair")
        guard Date().timeIntervalSince(lastIntegrityRepairAt) > 8 else {
            DebugLog.write("integrity repair skipped (cooldown)")
            return
        }
        lastIntegrityRepairAt = Date()
        presentDock(forceDismiss: true)
    }

    private func reconcileWidthToMeasuredAppRegion(reason: String, verbose: Bool = true) {
        if verbose {
            TouchBarBridge.logFunctionRowGeometry(tag: reason)
        }
        guard let measured = TouchBarBridge.measureAppRegionWidth() else { return }
        let before = Settings.touchBarContentWidth
        Settings.updateMeasuredContentWidth(Int(measured.rounded()))
        let after = Settings.touchBarContentWidth
        let targetDock = CGFloat(Settings.dockViewportWidth)
        let targetActions = CGFloat(Settings.actionsViewportWidth)
        let activeMatches = mode == .actions
            ? abs(actionsViewport.fixedWidth - targetActions) < 2
            : abs(dockViewport.fixedWidth - targetDock) < 2
        // 仅当总宽或当前激活视口偏差明显时才改，避免 keepalive 循环 present
        if abs(after - before) < 2, activeMatches {
            return
        }
        if !verbose {
            TouchBarBridge.logFunctionRowGeometry(tag: reason)
        }
        DebugLog.write(
            "reconcileWidth reason=\(reason) mode=\(mode == .actions ? "actions" : "dock") measured=\(Int(measured)) before=\(before) after=\(after) dockView=\(Int(dockViewport.fixedWidth))->\(Int(targetDock)) actionsView=\(Int(actionsViewport.fixedWidth))->\(Int(targetActions))"
        )
        applyWidthsFromSettings(present: false)
        guard Settings.enabled else { return }
        // intrinsic 变了需要再挂一次；跳过下一次 reconcile，防止反馈环
        suppressWidthReconcile = true
        presentNow(reason: "reconcile-width")
    }

    /// Control Strip 模式不注入托盘图标（会挤在音量旁）；占满模式才保留，方便关掉后点回 Dock。
    private func syncTrayItem() {
        if Settings.showControlStrip {
            TouchBarBridge.removeTrayItem(trayItem)
        } else {
            TouchBarBridge.addTrayItem(trayItem)
        }
    }

    func reloadLayout() {
        syncTrayItem()
        let contentWidth = max(stackView.fittingSize.width, tileWidth)
        applyDockViewport(contentWidth: contentWidth)
        // placement / tray 变化才需要 dismiss；纯宽度走 applyWidthsFromSettings
        if Settings.enabled {
            presentDock(forceDismiss: true)
        }
    }

    private func dismiss() {
        TouchBarBridge.dismiss(touchBar)
        mouseController.syncVisibilityAndGeometry(reason: "dismiss")
    }

    @objc private func trayPressed() {
        DebugLog.write("trayPressed")
        presentDock(forceDismiss: false)
    }

    private func keepAlive() {
        guard Settings.enabled, TouchBarBridge.isAvailable else { return }
        if Date().timeIntervalSince(lastInteractionAt) < 1.5 { return }
        recoverPresentationIfNeeded(reason: "keepalive")
    }

    private func recoverPresentationIfNeeded(reason: String) {
        guard isStarted, Settings.enabled, TouchBarBridge.isAvailable else { return }
        if TouchBarSetup.frontmostForcesFunctionKeys {
            if touchBar.isVisible { TouchBarBridge.dismiss(touchBar) }
            mouseController.syncVisibilityAndGeometry(reason: "fn-keys")
            return
        }
        if !touchBar.isVisible || (mode == .dock && (dockViewport.window == nil || dockViewport.bounds.width <= 1)) {
            presentNow(reason: reason)
        } else {
            if mode == .dock {
                verifyItemsIntegrity(reason: reason)
            }
            // 系统动态增减 Control Strip 按钮（如麦克风/录屏/Esc）时，App 区宽度会在 748↔820 间波动；
            // 变窄时会触发重挂收缩，但变宽回来时不会溢出，需在此主动重测并重新吃满可用宽度。
            reconcileWidthToMeasuredAppRegion(reason: reason, verbose: false)
            // Touch Bar 休眠变成 0x30 时底边触发窗会被隐藏，唤醒后 touchBar.isVisible 仍为 true，
            // 这里主动自愈恢复触发窗，避免休眠后鼠标滑入失效。
            mouseController.syncVisibilityAndGeometry(reason: reason)
        }
    }

    private func configureScrollView() {
        stackView.orientation = .horizontal
        stackView.alignment = .centerY
        stackView.spacing = iconSpacing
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
        scrollView.autoresizingMask = [.width, .height]

        dockViewport.fixedWidth = visibleViewportWidth()
        dockViewport.fixedHeight = Metrics.barHeight
        dockViewport.onLayout = { [weak self] in
            self?.syncDockScrollFrame()
        }
        dockViewport.frame = NSRect(x: 0, y: 0, width: dockViewport.fixedWidth, height: Metrics.barHeight)
        scrollView.frame = dockViewport.bounds
        if scrollView.superview !== dockViewport {
            dockViewport.subviews.forEach { $0.removeFromSuperview() }
            dockViewport.addSubview(scrollView)
        }
        applyDockViewport(contentWidth: visibleViewportWidth(), resetScroll: true)
    }

    private func syncDockScrollFrame() {
        guard dockViewport.bounds.width > 1, dockViewport.bounds.height > 1 else { return }
        if scrollView.superview !== dockViewport {
            dockViewport.addSubview(scrollView)
        }
        if scrollView.frame != dockViewport.bounds {
            scrollView.frame = dockViewport.bounds
        }
        if stackView.frame.height != Metrics.barHeight || stackView.frame.width < tileWidth {
            let width = max(stackView.frame.width, measuredDockContentWidth(), dockViewport.bounds.width)
            stackView.setFrameSize(NSSize(width: width, height: Metrics.barHeight))
            stackView.setFrameOrigin(.zero)
        }
    }

    /// Dock 可视宽度由设置直接给出（不再用「可见数量 × 图标宽」）。
    private func visibleViewportWidth() -> CGFloat {
        CGFloat(Settings.dockViewportWidth)
    }

    /// 长按二级操作条独占自定义区，不扣除小部件宽度。
    private func actionsVisibleViewportWidth() -> CGFloat {
        CGFloat(Settings.actionsViewportWidth)
    }

    /// keepalive / app-activate 重挂前把 frame 从 0 拉回来（不重建 widget，避免打乱 Dock）。
    private func restoreDockViewportFrames() {
        if scrollView.superview !== dockViewport {
            dockViewport.subviews.forEach { $0.removeFromSuperview() }
            dockViewport.addSubview(scrollView)
        }
        if scrollView.documentView !== stackView {
            scrollView.documentView = stackView
        }
        applyDockViewport(contentWidth: measuredDockContentWidth(), log: false)
    }

    private func restoreActionsViewportFrames() {
        applyActionsViewport(resetScroll: false, log: false)
    }

    private func syncActionsScrollFrame() {
        guard actionsViewport.bounds.width > 1, actionsViewport.bounds.height > 1 else { return }
        if actionsScrollView.superview !== actionsViewport {
            actionsViewport.addSubview(actionsScrollView)
        }
        if actionsScrollView.frame != actionsViewport.bounds {
            actionsScrollView.frame = actionsViewport.bounds
        }
        let targetWidth = max(measuredActionsContentWidth(), actionsViewport.bounds.width)
        if actionsStackView.frame.height != Metrics.barHeight || abs(actionsStackView.frame.width - targetWidth) > 0.5 {
            actionsStackView.setFrameSize(NSSize(width: targetWidth, height: Metrics.barHeight))
            actionsStackView.setFrameOrigin(.zero)
        }
    }

    private func measuredActionsContentWidth() -> CGFloat {
        actionsStackView.layoutSubtreeIfNeeded()
        let visible = actionsStackView.arrangedSubviews.filter { !$0.isHidden }
        let widths = visible.reduce(CGFloat(0)) { partial, view in
            partial + max(view.fittingSize.width, view.intrinsicContentSize.width, 0)
        }
        let spacing = CGFloat(max(0, visible.count - 1)) * actionsStackView.spacing
        let insets = actionsStackView.edgeInsets.left + actionsStackView.edgeInsets.right
        return max(actionsStackView.fittingSize.width, widths + spacing + insets, 0)
    }

    private func applyActionsViewport(resetScroll: Bool, log: Bool = false) {
        let viewport = actionsVisibleViewportWidth()
        let contentWidth = measuredActionsContentWidth()
        let docWidth = max(contentWidth, viewport)
        let scrollable = contentWidth > viewport + 0.5

        actionsViewport.fixedWidth = viewport
        actionsViewport.fixedHeight = Metrics.barHeight
        actionsViewport.frame = NSRect(x: 0, y: 0, width: viewport, height: Metrics.barHeight)
        actionsViewport.invalidateIntrinsicContentSize()

        if actionsScrollView.superview !== actionsViewport {
            actionsViewport.subviews.forEach { $0.removeFromSuperview() }
            actionsViewport.addSubview(actionsScrollView)
        }
        if actionsScrollView.documentView !== actionsStackView {
            actionsScrollView.documentView = actionsStackView
        }
        actionsScrollView.horizontalScrollElasticity = scrollable ? .allowed : .none
        actionsScrollView.frame = actionsViewport.bounds
        actionsStackView.setFrameSize(NSSize(width: docWidth, height: Metrics.barHeight))
        actionsStackView.setFrameOrigin(.zero)

        let clip = actionsScrollView.contentView
        if resetScroll || !scrollable {
            clip.scroll(to: .zero)
        } else {
            let maxX = max(0, docWidth - viewport)
            let clampedX = min(max(0, clip.bounds.origin.x), maxX)
            if abs(clampedX - clip.bounds.origin.x) > 0.5 || abs(clip.bounds.origin.y) > 0.5 {
                clip.scroll(to: NSPoint(x: clampedX, y: 0))
            }
        }
        actionsScrollView.reflectScrolledClipView(clip)

        if log {
            DebugLog.write(
                "actionsViewport view=\(Int(viewport)) content=\(Int(contentWidth)) doc=\(Int(docWidth)) scrollable=\(scrollable) views=\(actionsStackView.arrangedSubviews.count)"
            )
        }
    }

    /// 按子视图约束宽累加，避免 fittingSize 被视口「反向压缩」后越设越小。
    private func measuredDockContentWidth() -> CGFloat {
        stackView.layoutSubtreeIfNeeded()
        let visible = stackView.arrangedSubviews.filter { !$0.isHidden }
        let widths = visible.reduce(CGFloat(0)) { partial, view in
            let w = max(view.fittingSize.width, view.bounds.width, tileWidth)
            return partial + w
        }
        let spacing = CGFloat(max(0, visible.count - 1)) * stackView.spacing
        let insets = stackView.edgeInsets.left + stackView.edgeInsets.right
        let estimated = CGFloat(buttons.count) * tileWidth
            + CGFloat(max(0, buttons.count - 1)) * stackView.spacing
            + insets
        return max(widths + spacing + insets, estimated, tileWidth)
    }

    private func applyDockViewport(contentWidth: CGFloat, log: Bool = true, resetScroll: Bool = false) {
        let viewport = min(max(visibleViewportWidth(), tileWidth), Metrics.maxWidth)
        let docWidth = max(contentWidth, measuredDockContentWidth(), viewport)

        dockViewport.fixedWidth = viewport
        dockViewport.fixedHeight = Metrics.barHeight
        dockViewport.frame = NSRect(x: 0, y: 0, width: viewport, height: Metrics.barHeight)
        dockViewport.invalidateIntrinsicContentSize()
        scrollView.frame = dockViewport.bounds
        // documentView 必须从 (0,0) 起算；只改 size，避免 AL stack 被压扁后 icon 全没
        stackView.setFrameSize(NSSize(width: docWidth, height: Metrics.barHeight))
        stackView.setFrameOrigin(.zero)

        let clip = scrollView.contentView
        if resetScroll {
            clip.scroll(to: .zero)
        } else {
            let maxX = max(0, docWidth - viewport)
            let clampedX = min(max(0, clip.bounds.origin.x), maxX)
            if abs(clampedX - clip.bounds.origin.x) > 0.5 || abs(clip.bounds.origin.y) > 0.5 {
                clip.scroll(to: NSPoint(x: clampedX, y: 0))
            }
        }
        scrollView.reflectScrolledClipView(clip)

        guard log else { return }
        let sample = buttons.prefix(3).map { b in
            "\(Int(b.frame.width))x\(Int(b.frame.height))/img=\(b.image != nil)"
        }.joined(separator: ",")
        DebugLog.write(
            "viewport spacing=\(Settings.dockIconSpacing) dock=\(Settings.dockViewportWidth) widget=\(Settings.quotaWidgetWidth) view=\(Int(viewport)) content=\(Int(docWidth)) scrollable=\(docWidth > viewport + 0.5) items=\(tiles.count) buttons=\(buttons.count) sample=[\(sample)] intrinsic=\(Int(dockViewport.intrinsicContentSize.width))"
        )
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
        actionsScrollView.autoresizingMask = [.width, .height]

        let width = actionsVisibleViewportWidth()
        actionsViewport.fixedWidth = width
        actionsViewport.fixedHeight = Metrics.barHeight
        actionsViewport.onLayout = { [weak self] in
            self?.syncActionsScrollFrame()
        }
        actionsViewport.frame = NSRect(x: 0, y: 0, width: width, height: Metrics.barHeight)
        actionsScrollView.frame = actionsViewport.bounds
        if actionsScrollView.superview !== actionsViewport {
            actionsViewport.subviews.forEach { $0.removeFromSuperview() }
            actionsViewport.addSubview(actionsScrollView)
        }
    }

    private func rebuildActionsBar() {
        actionsStackView.arrangedSubviews.forEach { $0.removeFromSuperview() }
        guard let tile = actionTile else { return }

        let back = TouchBarChipButton(title: "返回", style: .neutral)
        back.onTap = { [weak self] in
            self?.lastInteractionAt = Date()
            self?.presentDock(forceDismiss: false)
        }
        actionsStackView.addArrangedSubview(back)

        let titleLabel = NSTextField(labelWithString: tile.displayName.truncated(to: 10))
        titleLabel.textColor = .white
        titleLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        titleLabel.isBezeled = false
        titleLabel.drawsBackground = false
        actionsStackView.addArrangedSubview(titleLabel)

        switch tile.kind {
        case .app:
            let openTitle = tile.isRunning ? "显示" : "打开"
            actionsStackView.addArrangedSubview(chip(openTitle, style: .primary) { [weak self] in
                self?.runActionOpen(tile)
            })
            if tile.isRunning {
                actionsStackView.addArrangedSubview(chip("隐藏", style: .caution) { [weak self] in
                    self?.runActionHide(tile)
                })
                actionsStackView.addArrangedSubview(chip("退出", style: .destructive) { [weak self] in
                    self?.runActionQuit(tile)
                })
            }
            if !tile.isTemporary, tile.url != nil {
                actionsStackView.addArrangedSubview(chip("前移", style: .neutral) { [weak self] in
                    self?.movePinned(tile, direction: -1)
                    self?.presentDock(forceDismiss: false)
                })
                actionsStackView.addArrangedSubview(chip("后移", style: .neutral) { [weak self] in
                    self?.movePinned(tile, direction: 1)
                    self?.presentDock(forceDismiss: false)
                })
            }
            for window in actionWindows.prefix(10) {
                let name = window.isMinimized ? "\(window.title.truncated(to: 12))↓" : window.title.truncated(to: 14)
                let wid = window.windowID
                actionsStackView.addArrangedSubview(chip(name, style: .neutral) { [weak self] in
                    self?.lastInteractionAt = Date()
                    _ = DockAppMenu.showWindow(tile: tile, windowID: wid)
                    self?.presentDock(forceDismiss: false)
                    self?.scheduleRefresh(forceRebuild: false, debounce: 0.2)
                })
            }
        case .folder, .trash:
            actionsStackView.addArrangedSubview(chip("打开", style: .primary) { [weak self] in
                self?.runActionOpen(tile)
            })
            if tile.kind == .folder, let url = tile.url {
                actionsStackView.addArrangedSubview(chip("Finder", style: .neutral) { [weak self] in
                    self?.lastInteractionAt = Date()
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                    self?.presentDock(forceDismiss: false)
                })
            }
        case .divider:
            break
        }

        applyActionsViewport(resetScroll: true, log: true)
    }

    private func chip(
        _ title: String,
        style: TouchBarChipButton.Style = .neutral,
        action: @escaping () -> Void
    ) -> TouchBarChipButton {
        let button = TouchBarChipButton(title: title, style: style)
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
        presentDock(forceDismiss: false)
        scheduleRefresh(forceRebuild: false, debounce: 0.2)
    }

    private func runActionHide(_ tile: DockTile) {
        _ = DockAppMenu.hide(tile: tile)
        presentDock(forceDismiss: false)
        scheduleRefresh(forceRebuild: false, debounce: 0.2)
    }

    private func runActionQuit(_ tile: DockTile) {
        _ = DockAppMenu.quit(tile: tile)
        presentDock(forceDismiss: false)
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

        // forceRebuild 时必须走 rebuild（间距等设置变更），不能被 sameSlots 短路
        if !forceRebuild, sameSlots || interacting {
            tiles = next
            applyAppearances()
            if interacting, !sameSlots {
                scheduleRefresh(forceRebuild: true, debounce: 0.85)
            }
            return
        }

        tiles = next
        rebuildButtons()
        DebugLog.write("rebuildButtons count=\(tiles.count)")
    }

    private func rebuildButtons() {
        stackView.spacing = iconSpacing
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
        applyDockViewport(contentWidth: measuredDockContentWidth())
    }

    func debugProbeDock() {
        let sample = buttons.prefix(5).map { b in
            "frame=\(Int(b.frame.width))x\(Int(b.frame.height)) img=\(b.image?.size ?? .zero) alpha=\(String(format: "%.2f", b.alphaValue)) hidden=\(b.isHidden)"
        }.joined(separator: " | ")
        var chain: [String] = []
        var view: NSView? = dockViewport
        var depth = 0
        var containerHidden = false
        while let current = view, depth < 8 {
            let name = String(describing: type(of: current))
            if name.contains("ItemContainer") { containerHidden = current.isHidden || current.frame.width < 1 }
            chain.append(
                "\(name) \(Int(current.frame.width))x\(Int(current.frame.height)) hidden=\(current.isHidden)"
            )
            view = current.superview
            depth += 1
        }
        let inWindow = dockViewport.window != nil
        DebugLog.write(
            "debugDock inWindow=\(inWindow) visible=\(touchBar.isVisible) containerHidden=\(containerHidden) sum=\(Settings.quotaWidgetWidth + Settings.dockViewportWidth)/\(Settings.touchBarContentWidth) viewport=\(dockViewport.frame.size) buttons=\(buttons.count) sample=\(sample) chain=\(chain.joined(separator: " -> "))"
        )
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
        let width = tileWidth
        let button = DockTileButton(frame: NSRect(x: 0, y: 0, width: width, height: Metrics.barHeight))
        button.tileIndex = index
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.widthAnchor.constraint(equalToConstant: width),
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

        if let url = displayTile.url, let image = IconCache.image(for: url, pointSize: iconSize) {
            button.image = image
        } else if displayTile.kind == .folder {
            button.image = NSImage(systemSymbolName: "folder.fill", accessibilityDescription: "Folder")
        } else {
            button.image = nil
        }

        let idleAlpha: CGFloat = (displayTile.isRunning || displayTile.kind == .trash || displayTile.kind == .folder) ? 1 : 0.42
        // Touch Bar 上少动 layer transform，避免整条黑屏；弹跳只用透明度
        if displayTile.isLaunching {
            let bounce = abs(sin(Double(bouncePhase) * .pi / 5))
            button.alphaValue = CGFloat(0.55 + 0.45 * bounce)
        } else {
            button.alphaValue = idleAlpha
        }

        button.setFrontmostBackground(displayTile.isFrontmost)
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
        case .trash:
            var movedAny = false
            for url in urls {
                if (try? FileManager.default.trashItem(at: url, resultingItemURL: nil)) != nil {
                    movedAny = true
                }
            }
            return movedAny
        case .folder:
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
        button.addSubview(field)
        return field
    }

    private func pollBadges() {
        guard isStarted, Settings.enabled, !isPollingBadges else { return }
        isPollingBadges = true
        badgeQueue.async { [weak self] in
            let nextFingerprint = DockBadgeStore.badgesByBundleID()
                .map { "\($0.key):\($0.value)" }
                .sorted()
                .joined(separator: "|")
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.isPollingBadges = false
                guard self.isStarted, Settings.enabled, nextFingerprint != self.lastBadgeFingerprint else { return }
                self.lastBadgeFingerprint = nextFingerprint
                self.scheduleRefresh(forceRebuild: false, debounce: 0.05)
            }
        }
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
            guard let self else { return }
            self.scheduleRefresh(forceRebuild: false, debounce: 0.05)
            // 切到 F1–F12 App → 让出；切回 Touch Bar App → 再 present（防抖合并，避免短时连发）
            self.appActivateWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self] in
                self?.recoverPresentationIfNeeded(reason: "app-activate")
            }
            self.appActivateWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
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
            self.presentDock(forceDismiss: true)
            DebugLog.write("recover visible=\(self.touchBar.isVisible) buttons=\(self.buttons.count)")
        }
    }
}

private extension String {
    func truncated(to max: Int) -> String {
        guard count > max else { return self }
        return String(prefix(max - 1)) + "…"
    }
}
