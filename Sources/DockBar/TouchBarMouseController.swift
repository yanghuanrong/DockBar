import AppKit
import CoreGraphics

/// 支持从屏幕底边滑入的假鼠标指针交互的 Touch Bar 控件协议。
protocol TouchBarMouseInteractive: AnyObject {
    func setMouseHovered(_ hovered: Bool)
    func handleMouseClick()
    func handleMouseSecondaryClick()
    func handleMouseDragHovered(_ hovered: Bool)
    func handleMouseFileDrop(_ urls: [URL]) -> Bool
}

extension TouchBarMouseInteractive {
    func setMouseHovered(_ hovered: Bool) {}
    func handleMouseSecondaryClick() {}
    func handleMouseDragHovered(_ hovered: Bool) { setMouseHovered(hovered) }
    func handleMouseFileDrop(_ urls: [URL]) -> Bool { false }
}

/// 让鼠标从屏幕底边滑入 Touch Bar（参考 Pock 的 PKScreenEdgeController + PKTouchBarMouseController）：
/// 1. 在内建屏幕最底部放一条透明不抢焦点的 NSPanel（触发条）；
/// 2. 鼠标进入后，在 Touch Bar 顶层 NSFunctionRow 视图上叠加假鼠标指针与文件拖拽预览；
/// 3. 将移动 / 悬停 / 左键点击 / 长按 / 右键 / 滚轮 / 文件拖拽按坐标转发到 Touch Bar 控件。
final class TouchBarMouseController: NSObject {
    private enum Metrics {
        static let stripHeight: CGFloat = 8
        static let cursorHeight: CGFloat = 24
        static let dragBadgeSize: CGFloat = 20
        static let longPressDuration: TimeInterval = 0.45
        static let dragCancelDistance: CGFloat = 8
        static let edgeWidthRatio: CGFloat = 0.68
        static let cornerMargin: CGFloat = 120
        static let minEdgeWidth: CGFloat = 120
    }

    private struct TouchBarGeometry {
        let root: NSView
        let interactiveRect: NSRect
    }

    private struct MappedLocation {
        let root: NSView
        let interactiveRect: NSRect
        let point: NSPoint
    }

    var activeTouchBarViewsProvider: (() -> [NSView])?
    var isTouchBarActiveProvider: (() -> Bool)?
    var onInteraction: (() -> Void)?

    private var edgePanel: ScreenEdgePanel?
    private var edgeView: ScreenEdgeContentView?
    private var screenObserver: NSObjectProtocol?

    // 缓存当前活跃的 Touch Bar 根视图与交互区域，避免 60–120Hz mouseMoved 重复遍历视图树
    private weak var cachedRootView: NSView?
    private var cachedInteractiveRect: NSRect = .zero

    private weak var hostedRootView: NSView?
    private var cursorView: PassthroughCursorView?
    private var dragBadgeView: PassthroughDragBadgeView?
    private weak var hoveredTarget: (NSView & TouchBarMouseInteractive)?
    private weak var dragHoveredTarget: (NSView & TouchBarMouseInteractive)?

    private var isStarted = false
    private var lastPanelPoint: NSPoint?
    private var pressStartPoint: NSPoint?
    private var longPressTimer: Timer?
    private var longPressFired = false

    deinit {
        stop()
    }

    func start() {
        guard !isStarted else { return }
        isStarted = true
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.syncVisibilityAndGeometry(reason: "screen-change")
        }
        syncVisibilityAndGeometry(reason: "start")
    }

    func stop() {
        guard isStarted else { return }
        isStarted = false
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
            self.screenObserver = nil
        }
        invalidateGeometryCache()
        clearOverlayAndHover()
        tearDownPanel()
    }

    /// 每次 Touch Bar 显隐、布局变化、设置切换时调用，同步底部触发条位置与显示状态。
    func syncVisibilityAndGeometry(reason: String) {
        guard isStarted else { return }
        invalidateGeometryCache()

        guard Settings.enabled,
              Settings.mouseSupportEnabled,
              (isTouchBarActiveProvider?() ?? false),
              let geometry = resolveTouchBarGeometry(useCache: false),
              let screen = builtinOrMainScreen()
        else {
            clearOverlayAndHover()
            edgePanel?.orderOut(nil)
            return
        }

        ensurePanel()
        guard let panel = edgePanel, let view = edgeView else { return }

        // 宽度对齐 MacBook 键盘物理跨度（留出左右角落给系统触发角），并至少覆盖交互区宽度
        let preferredWidth = max(geometry.interactiveRect.width, floor(screen.frame.width * Metrics.edgeWidthRatio))
        let maxWidth = max(Metrics.minEdgeWidth, screen.frame.width - Metrics.cornerMargin)
        let width = max(Metrics.minEdgeWidth, min(preferredWidth, maxWidth))
        let originX = screen.frame.minX + floor((screen.frame.width - width) / 2)
        let targetFrame = NSRect(x: originX, y: screen.frame.minY, width: width, height: Metrics.stripHeight)

        let frameChanged = panel.frame != targetFrame
        if frameChanged {
            panel.setFrame(targetFrame, display: true, animate: false)
        }
        view.showDebugHighlight = Settings.showMouseTrackingArea
        let wasHidden = !panel.isVisible
        if wasHidden || frameChanged || reason == "start" || reason == "settings" || reason == "screen-change" {
            panel.orderFrontRegardless()
        }

        if wasHidden || reason == "start" || reason == "settings" || reason == "screen-change" {
            DebugLog.write(
                "mouseEdge.sync reason=\(reason) restored=\(wasHidden) frame=\(Int(targetFrame.minX)),\(Int(targetFrame.minY)),\(Int(targetFrame.width))x\(Int(targetFrame.height)) interactive=\(Int(geometry.interactiveRect.minX)),\(Int(geometry.interactiveRect.width)) highlight=\(Settings.showMouseTrackingArea)"
            )
        }
    }

    // MARK: - 坐标映射与视图解析

    private func invalidateGeometryCache() {
        cachedRootView = nil
        cachedInteractiveRect = .zero
    }

    private func builtinOrMainScreen() -> NSScreen? {
        if let builtin = NSScreen.screens.first(where: { screen in
            guard let num = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
                return false
            }
            return CGDisplayIsBuiltin(CGDirectDisplayID(num.uint32Value)) != 0
        }) {
            return builtin
        }
        return NSScreen.screens.first ?? NSScreen.main
    }

    private func resolveTouchBarGeometry(useCache: Bool) -> TouchBarGeometry? {
        if useCache,
           let root = cachedRootView,
           root.window != nil,
           root.bounds.width > 1,
           cachedInteractiveRect.width > 10 {
            return TouchBarGeometry(root: root, interactiveRect: cachedInteractiveRect)
        }

        let activeViews = (activeTouchBarViewsProvider?() ?? []).filter { !$0.isHidden && $0.window != nil }
        let root: NSView? = activeViews.compactMap { $0.window?.contentView }.first
            ?? TouchBarBridge.functionRowRoots().last
        guard let rootView = root, rootView.bounds.width > 1, rootView.bounds.height > 1 else {
            invalidateGeometryCache()
            return nil
        }

        var unionRect = NSRect.null
        for view in activeViews where view.bounds.width > 1 && view.bounds.height > 1 && view.window === rootView.window {
            let converted = rootView.convert(view.bounds, from: view)
            unionRect = unionRect.isNull ? converted : unionRect.union(converted)
        }

        if unionRect.isNull || unionRect.width < 10 {
            if let tbView = findTouchBarView(in: rootView), tbView.bounds.width > 10 {
                unionRect = rootView.convert(tbView.bounds, from: tbView)
            } else {
                unionRect = rootView.bounds
            }
        }

        let clamped = unionRect.intersection(rootView.bounds)
        let interactiveRect = (!clamped.isNull && clamped.width > 10 && clamped.height > 1) ? clamped : rootView.bounds

        cachedRootView = rootView
        cachedInteractiveRect = interactiveRect
        return TouchBarGeometry(root: rootView, interactiveRect: interactiveRect)
    }

    private func findTouchBarView(in view: NSView) -> NSView? {
        let name = String(describing: type(of: view))
        if name.contains("NSTouchBarView"), !name.contains("Item") {
            return view
        }
        for sub in view.subviews {
            if let found = findTouchBarView(in: sub) {
                return found
            }
        }
        return nil
    }

    /// 将触发条内局部坐标映射到 Touch Bar 顶层 rootView 坐标。
    /// 鼠标贴紧屏幕最底边（ny = 0）滑动时，让假光标停在图标中上方（约 y = 19.5），
    /// 保证整枚 24pt 箭头完全可见、不被裁出 Touch Bar 底边；向上移回屏幕时平滑滑向顶边（y = 28）。
    private func mapToTouchBar(panelPoint: NSPoint, useCache: Bool = true) -> MappedLocation? {
        guard let view = edgeView,
              let geometry = resolveTouchBarGeometry(useCache: useCache)
        else { return nil }

        let panelBounds = view.bounds
        let nx = min(max(panelPoint.x / max(panelBounds.width, 1), 0), 1)
        let ny = min(max(panelPoint.y / max(panelBounds.height, 1), 0), 1)

        let rect = geometry.interactiveRect
        let tbX = rect.minX + nx * rect.width
        let bottomInset = min(Metrics.cursorHeight - 4, rect.height * 0.65)
        let topInset: CGFloat = 2
        let verticalSpan = max(1, rect.height - bottomInset - topInset)
        let tbY = geometry.root.isFlipped
            ? (rect.minY + topInset + (1 - ny) * verticalSpan)
            : (rect.minY + bottomInset + ny * verticalSpan)

        return MappedLocation(root: geometry.root, interactiveRect: rect, point: NSPoint(x: tbX, y: tbY))
    }

    // MARK: - 假光标与文件拖拽预览

    private func ensureCursor(in root: NSView, at point: NSPoint) {
        if hostedRootView !== root {
            cursorView?.removeFromSuperview()
            cursorView = nil
            hideDragBadge()
            hostedRootView = root
        }

        if cursorView == nil {
            let view = PassthroughCursorView(cursor: .arrow, targetHeight: Metrics.cursorHeight)
            root.addSubview(view)
            view.layer?.zPosition = 999
            cursorView = view
        } else if cursorView?.superview !== root, let cursorView {
            cursorView.removeFromSuperview()
            root.addSubview(cursorView)
            cursorView.layer?.zPosition = 999
        }

        positionCursor(at: point, in: root)
    }

    private func positionCursor(at point: NSPoint, in root: NSView) {
        guard let cursorView else { return }
        let originX = point.x - cursorView.scaledHotSpot.x
        let originY = root.isFlipped
            ? (point.y - cursorView.scaledHotSpot.y)
            : (point.y - (cursorView.bounds.height - cursorView.scaledHotSpot.y))

        let current = cursorView.frame.origin
        guard abs(current.x - originX) >= 0.25 || abs(current.y - originY) >= 0.25 else { return }
        cursorView.setFrameOrigin(NSPoint(x: originX, y: originY))
    }

    private func showDragBadge(urls: [URL], in root: NSView, at point: NSPoint) {
        guard let first = urls.first else {
            hideDragBadge()
            return
        }
        if dragBadgeView == nil || dragBadgeView?.superview !== root {
            hideDragBadge()
            let badge = PassthroughDragBadgeView(fileURL: first, count: urls.count, size: Metrics.dragBadgeSize)
            if let cursorView, cursorView.superview === root {
                root.addSubview(badge, positioned: .below, relativeTo: cursorView)
            } else {
                root.addSubview(badge)
            }
            badge.layer?.zPosition = 998
            dragBadgeView = badge
        }
        positionDragBadge(at: point, in: root)
    }

    private func positionDragBadge(at point: NSPoint, in root: NSView) {
        guard let badge = dragBadgeView else { return }
        let x = min(max(point.x + 8, 2), max(2, root.bounds.width - badge.bounds.width - 2))
        let y = min(max((root.bounds.height - badge.bounds.height) / 2, 1), max(1, root.bounds.height - badge.bounds.height - 1))
        let current = badge.frame.origin
        guard abs(current.x - x) >= 0.25 || abs(current.y - y) >= 0.25 else { return }
        badge.setFrameOrigin(NSPoint(x: x, y: y))
    }

    private func hideDragBadge() {
        dragBadgeView?.removeFromSuperview()
        dragBadgeView = nil
    }

    private func clearOverlayAndHover() {
        cancelLongPressTimer()
        pressStartPoint = nil
        longPressFired = false
        lastPanelPoint = nil

        hoveredTarget?.setMouseHovered(false)
        hoveredTarget = nil
        dragHoveredTarget?.handleMouseDragHovered(false)
        dragHoveredTarget = nil

        cursorView?.removeFromSuperview()
        cursorView = nil
        hideDragBadge()
        hostedRootView = nil
    }

    // MARK: - Hit-Test（兼容 NSClipView 滚动偏移与自定义层）

    private func hitPointForControls(_ mapped: MappedLocation) -> NSPoint {
        let rect = mapped.interactiveRect
        return NSPoint(
            x: min(max(mapped.point.x, rect.minX + 0.5), rect.maxX - 0.5),
            y: min(max(mapped.point.y, rect.minY + 2), rect.maxY - 2)
        )
    }

    private func deepestView(at pointInRoot: NSPoint, in root: NSView) -> NSView? {
        func search(_ view: NSView, localPoint: NSPoint) -> NSView? {
            if view.isHidden || view.alphaValue <= 0.01 || view is PassthroughOverlayView { return nil }
            guard view.bounds.contains(localPoint) else { return nil }
            for sub in view.subviews.reversed() {
                if let hit = search(sub, localPoint: sub.convert(localPoint, from: view)) {
                    return hit
                }
            }
            return view
        }
        return search(root, localPoint: pointInRoot)
    }

    private func interactiveAncestor(at point: NSPoint, in root: NSView) -> (NSView & TouchBarMouseInteractive)? {
        var node = deepestView(at: point, in: root)
        while let current = node {
            if let interactive = current as? (NSView & TouchBarMouseInteractive) {
                return interactive
            }
            if current === root { break }
            node = current.superview
        }
        return nil
    }

    private func interactiveTarget(for mapped: MappedLocation) -> (NSView & TouchBarMouseInteractive)? {
        let probe = hitPointForControls(mapped)
        if let direct = interactiveAncestor(at: probe, in: mapped.root) {
            return direct
        }
        // 兜底：若命中在图标外沿或间隙，用垂直中线再探测一次
        let midY = mapped.interactiveRect.midY
        guard abs(probe.y - midY) > 1 else { return nil }
        return interactiveAncestor(at: NSPoint(x: probe.x, y: midY), in: mapped.root)
    }

    private func enclosingScrollView(for mapped: MappedLocation) -> NSScrollView? {
        let probe = hitPointForControls(mapped)
        var node = deepestView(at: probe, in: mapped.root)
        while let current = node {
            if let scroll = current as? NSScrollView {
                return scroll
            }
            if current === mapped.root { break }
            node = current.superview
        }
        // 若落在 scrollView 边沿空隙，查找水平范围覆盖该 X 的活跃 scrollView
        let activeViews = activeTouchBarViewsProvider?() ?? []
        for view in activeViews where view.window === mapped.root.window {
            let rectInRoot = mapped.root.convert(view.bounds, from: view)
            guard probe.x >= rectInRoot.minX, probe.x <= rectInRoot.maxX else { continue }
            if let scroll = findFirstScrollView(in: view) {
                return scroll
            }
        }
        return nil
    }

    private func findFirstScrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        for sub in view.subviews {
            if let found = findFirstScrollView(in: sub) { return found }
        }
        return nil
    }

    private func updateHover(for mapped: MappedLocation) {
        let next = interactiveTarget(for: mapped)
        guard hoveredTarget !== next else { return }
        hoveredTarget?.setMouseHovered(false)
        hoveredTarget = next
        hoveredTarget?.setMouseHovered(true)
    }

    @discardableResult
    private func updateDragHover(for mapped: MappedLocation) -> (NSView & TouchBarMouseInteractive)? {
        let next = interactiveTarget(for: mapped)
        if dragHoveredTarget !== next {
            dragHoveredTarget?.handleMouseDragHovered(false)
            dragHoveredTarget = next
            dragHoveredTarget?.handleMouseDragHovered(true)
        }
        return next
    }

    @discardableResult
    private func moveCursorAndHover(at panelPoint: NSPoint, refreshGeometry: Bool = false) -> MappedLocation? {
        lastPanelPoint = panelPoint
        guard let mapped = mapToTouchBar(panelPoint: panelPoint, useCache: !refreshGeometry) else {
            return nil
        }
        ensureCursor(in: mapped.root, at: mapped.point)
        updateHover(for: mapped)
        return mapped
    }

    // MARK: - Panel 生命周期

    private func ensurePanel() {
        guard edgePanel == nil else { return }
        let content = ScreenEdgeContentView()
        content.delegate = self
        let panel = ScreenEdgePanel(contentView: content)
        edgePanel = panel
        edgeView = content
    }

    private func tearDownPanel() {
        edgeView?.delegate = nil
        edgePanel?.orderOut(nil)
        edgePanel?.close()
        edgePanel = nil
        edgeView = nil
    }

    private func cancelLongPressTimer() {
        longPressTimer?.invalidate()
        longPressTimer = nil
    }

    // MARK: - 自动化探测与模拟

    func debugProbeSnapshot() -> String {
        let panelFrame = edgePanel?.frame ?? .zero
        let panelVisible = edgePanel?.isVisible ?? false
        let geometry = resolveTouchBarGeometry(useCache: false)
        let rootSize = geometry?.root.bounds.size ?? .zero
        let interactive = geometry?.interactiveRect ?? .zero
        let hoveredName = hoveredTarget.map { String(describing: type(of: $0)) } ?? "nil"
        return "enabled=\(Settings.mouseSupportEnabled) panelVisible=\(panelVisible) panel=\(Int(panelFrame.minX)),\(Int(panelFrame.minY)),\(Int(panelFrame.width))x\(Int(panelFrame.height)) root=\(Int(rootSize.width))x\(Int(rootSize.height)) interactive=\(Int(interactive.minX)),\(Int(interactive.width)) cursor=\(cursorView != nil) hovered=\(hoveredName)"
    }

    /// 供自动化测试：模拟鼠标进入、移动到 Dock 图标上、退出，验证全链路。
    func debugSimulateSequence() -> String {
        syncVisibilityAndGeometry(reason: "debug-simulate")
        guard let view = edgeView, view.bounds.width > 10 else {
            return "fail=no-panel"
        }

        let enterPoint = NSPoint(x: view.bounds.width * 0.65, y: view.bounds.height * 0.5)
        screenEdgeView(view, mouseEnteredAt: enterPoint)
        let cursorAfterEnter = cursorView != nil && cursorView?.superview != nil
        let cursorOriginAfterEnter = cursorView?.frame.origin ?? .zero
        let hoveredAfterEnter = hoveredTarget.map { String(describing: type(of: $0)) } ?? "nil"

        let movePoint = NSPoint(x: view.bounds.width * 0.72, y: view.bounds.height * 0.3)
        screenEdgeView(view, mouseMovedTo: movePoint)
        let cursorOriginAfterMove = cursorView?.frame.origin ?? .zero
        let moved = abs(cursorOriginAfterMove.x - cursorOriginAfterEnter.x) > 1
        let hoveredAfterMove = hoveredTarget.map { String(describing: type(of: $0)) } ?? "nil"

        screenEdgeViewMouseExited(view)
        let cursorAfterExit = cursorView != nil
        let hoveredAfterExit = hoveredTarget != nil

        return "enterCursor=\(cursorAfterEnter) moved=\(moved) enterOrigin=\(Int(cursorOriginAfterEnter.x)),\(Int(cursorOriginAfterEnter.y)) moveOrigin=\(Int(cursorOriginAfterMove.x)),\(Int(cursorOriginAfterMove.y)) hoveredEnter=\(hoveredAfterEnter) hoveredMove=\(hoveredAfterMove) exitCleaned=\(!cursorAfterExit && !hoveredAfterExit)"
    }
}

// MARK: - ScreenEdgeViewDelegate

extension TouchBarMouseController: ScreenEdgeViewDelegate {
    fileprivate func screenEdgeView(_ view: ScreenEdgeContentView, mouseEnteredAt point: NSPoint) {
        moveCursorAndHover(at: point, refreshGeometry: true)
    }

    fileprivate func screenEdgeView(_ view: ScreenEdgeContentView, mouseMovedTo point: NSPoint) {
        moveCursorAndHover(at: point)
    }

    fileprivate func screenEdgeViewMouseExited(_ view: ScreenEdgeContentView) {
        clearOverlayAndHover()
    }

    fileprivate func screenEdgeView(_ view: ScreenEdgeContentView, mouseDownAt point: NSPoint) {
        pressStartPoint = point
        longPressFired = false
        onInteraction?()
        moveCursorAndHover(at: point)

        cancelLongPressTimer()
        let timer = Timer(timeInterval: Metrics.longPressDuration, repeats: false) { [weak self] _ in
            guard let self, let currentPoint = self.lastPanelPoint else { return }
            self.longPressFired = true
            self.onInteraction?()
            guard let mapped = self.mapToTouchBar(panelPoint: currentPoint),
                  let target = self.interactiveTarget(for: mapped)
            else { return }
            self.hoveredTarget?.setMouseHovered(false)
            self.hoveredTarget = nil
            target.handleMouseSecondaryClick()
        }
        longPressTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    fileprivate func screenEdgeView(_ view: ScreenEdgeContentView, mouseDraggedTo point: NSPoint) {
        if let start = pressStartPoint,
           hypot(point.x - start.x, point.y - start.y) > Metrics.dragCancelDistance {
            cancelLongPressTimer()
        }
        moveCursorAndHover(at: point)
    }

    fileprivate func screenEdgeView(_ view: ScreenEdgeContentView, mouseUpAt point: NSPoint) {
        defer {
            cancelLongPressTimer()
            pressStartPoint = nil
            longPressFired = false
        }
        lastPanelPoint = point
        onInteraction?()
        guard !longPressFired else { return }
        // 按住后拖回主屏再松手视为取消点击，避免误触
        guard view.bounds.insetBy(dx: -4, dy: -6).contains(point) else { return }
        guard let mapped = mapToTouchBar(panelPoint: point) else { return }
        ensureCursor(in: mapped.root, at: mapped.point)
        interactiveTarget(for: mapped)?.handleMouseClick()
    }

    fileprivate func screenEdgeView(_ view: ScreenEdgeContentView, rightMouseUpAt point: NSPoint) {
        cancelLongPressTimer()
        lastPanelPoint = point
        onInteraction?()
        guard view.bounds.insetBy(dx: -4, dy: -6).contains(point),
              let mapped = mapToTouchBar(panelPoint: point),
              let target = interactiveTarget(for: mapped)
        else { return }
        ensureCursor(in: mapped.root, at: mapped.point)
        hoveredTarget?.setMouseHovered(false)
        hoveredTarget = nil
        target.handleMouseSecondaryClick()
    }

    fileprivate func screenEdgeView(_ view: ScreenEdgeContentView, scrollWheel event: NSEvent, at point: NSPoint) {
        lastPanelPoint = point
        onInteraction?()
        guard let mapped = mapToTouchBar(panelPoint: point) else { return }
        ensureCursor(in: mapped.root, at: mapped.point)

        guard let scrollView = enclosingScrollView(for: mapped),
              let documentView = scrollView.documentView
        else { return }

        let rawX = event.scrollingDeltaX
        let rawY = event.scrollingDeltaY
        let scale: CGFloat = event.hasPreciseScrollingDeltas ? 1.0 : 14.0
        let delta = (abs(rawX) >= abs(rawY) * 0.5 && abs(rawX) > 0.01) ? (rawX * scale) : (rawY * scale)
        guard abs(delta) > 0.01 else { return }

        let clip = scrollView.contentView
        let maxX = max(0, documentView.bounds.width - clip.bounds.width)
        guard maxX > 0.5 else { return }

        let nextX = min(max(0, clip.bounds.origin.x - delta), maxX)
        clip.scroll(to: NSPoint(x: nextX, y: clip.bounds.origin.y))
        scrollView.reflectScrolledClipView(clip)
        updateHover(for: mapped)
    }

    fileprivate func screenEdgeView(_ view: ScreenEdgeContentView, dragUpdated urls: [URL], at point: NSPoint) -> NSDragOperation {
        guard !urls.isEmpty, let mapped = mapToTouchBar(panelPoint: point) else { return [] }
        onInteraction?()
        ensureCursor(in: mapped.root, at: mapped.point)
        showDragBadge(urls: urls, in: mapped.root, at: mapped.point)
        let target = updateDragHover(for: mapped)
        return (target is DockTileButton) ? .copy : []
    }

    fileprivate func screenEdgeView(_ view: ScreenEdgeContentView, performDrop urls: [URL], at point: NSPoint) -> Bool {
        defer { clearOverlayAndHover() }
        guard !urls.isEmpty, let mapped = mapToTouchBar(panelPoint: point) else { return false }
        onInteraction?()
        return interactiveTarget(for: mapped)?.handleMouseFileDrop(urls) ?? false
    }

    fileprivate func screenEdgeViewDragEnded(_ view: ScreenEdgeContentView) {
        clearOverlayAndHover()
    }
}

// MARK: - 屏幕底边透明触发窗

private protocol ScreenEdgeViewDelegate: AnyObject {
    func screenEdgeView(_ view: ScreenEdgeContentView, mouseEnteredAt point: NSPoint)
    func screenEdgeView(_ view: ScreenEdgeContentView, mouseMovedTo point: NSPoint)
    func screenEdgeViewMouseExited(_ view: ScreenEdgeContentView)
    func screenEdgeView(_ view: ScreenEdgeContentView, mouseDownAt point: NSPoint)
    func screenEdgeView(_ view: ScreenEdgeContentView, mouseDraggedTo point: NSPoint)
    func screenEdgeView(_ view: ScreenEdgeContentView, mouseUpAt point: NSPoint)
    func screenEdgeView(_ view: ScreenEdgeContentView, rightMouseUpAt point: NSPoint)
    func screenEdgeView(_ view: ScreenEdgeContentView, scrollWheel event: NSEvent, at point: NSPoint)
    func screenEdgeView(_ view: ScreenEdgeContentView, dragUpdated urls: [URL], at point: NSPoint) -> NSDragOperation
    func screenEdgeView(_ view: ScreenEdgeContentView, performDrop urls: [URL], at point: NSPoint) -> Bool
    func screenEdgeViewDragEnded(_ view: ScreenEdgeContentView)
}

private final class ScreenEdgePanel: NSPanel {
    init(contentView: NSView) {
        super.init(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        self.contentView = contentView
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        isExcludedFromWindowsMenu = true
        isReleasedWhenClosed = false
        ignoresMouseEvents = false
        hidesOnDeactivate = false
        canHide = false
        level = .mainMenu
        animationBehavior = .none
        hasShadow = false
        isOpaque = false
        backgroundColor = .clear
        alphaValue = 1
        acceptsMouseMovedEvents = true
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class ScreenEdgeContentView: NSView {
    weak var delegate: ScreenEdgeViewDelegate?

    var showDebugHighlight = false {
        didSet {
            guard oldValue != showDebugHighlight else { return }
            updateHighlightLayer()
        }
    }

    private var trackingArea: NSTrackingArea?
    private var cachedDraggedURLs: [URL] = []

    private static let transparentCursor: NSCursor = {
        let img = NSImage(size: NSSize(width: 1, height: 1))
        return NSCursor(image: img, hotSpot: .zero)
    }()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 4
        layer?.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        layer?.masksToBounds = true
        updateHighlightLayer()
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    private func updateHighlightLayer() {
        layer?.backgroundColor = showDebugHighlight
            ? NSColor.systemBlue.withAlphaComponent(0.38).cgColor
            : NSColor.clear.cgColor
    }

    private func currentPoint(for event: NSEvent) -> NSPoint {
        if let window {
            return convert(window.mouseLocationOutsideOfEventStream, from: nil)
        }
        return convert(event.locationInWindow, from: nil)
    }

    override func cursorUpdate(with event: NSEvent) {
        Self.transparentCursor.set()
    }

    override func mouseEntered(with event: NSEvent) {
        Self.transparentCursor.set()
        delegate?.screenEdgeView(self, mouseEnteredAt: currentPoint(for: event))
    }

    override func mouseMoved(with event: NSEvent) {
        delegate?.screenEdgeView(self, mouseMovedTo: currentPoint(for: event))
    }

    override func mouseExited(with event: NSEvent) {
        NSCursor.arrow.set()
        delegate?.screenEdgeViewMouseExited(self)
    }

    override func mouseDown(with event: NSEvent) {
        delegate?.screenEdgeView(self, mouseDownAt: convert(event.locationInWindow, from: nil))
    }

    override func mouseDragged(with event: NSEvent) {
        delegate?.screenEdgeView(self, mouseDraggedTo: convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        delegate?.screenEdgeView(self, mouseUpAt: convert(event.locationInWindow, from: nil))
    }

    override func rightMouseDown(with event: NSEvent) {
        // 阻止事件穿透，抬起时触发次级菜单
    }

    override func rightMouseUp(with event: NSEvent) {
        delegate?.screenEdgeView(self, rightMouseUpAt: convert(event.locationInWindow, from: nil))
    }

    override func scrollWheel(with event: NSEvent) {
        delegate?.screenEdgeView(self, scrollWheel: event, at: currentPoint(for: event))
    }

    // MARK: NSDraggingDestination

    override func wantsPeriodicDraggingUpdates() -> Bool { false }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        cachedDraggedURLs = extractFileURLs(from: sender)
        let point = convert(sender.draggingLocation, from: nil)
        return delegate?.screenEdgeView(self, dragUpdated: cachedDraggedURLs, at: point) ?? []
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let urls = cachedDraggedURLs.isEmpty ? extractFileURLs(from: sender) : cachedDraggedURLs
        let point = convert(sender.draggingLocation, from: nil)
        return delegate?.screenEdgeView(self, dragUpdated: urls, at: point) ?? []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        cachedDraggedURLs = []
        delegate?.screenEdgeViewDragEnded(self)
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        cachedDraggedURLs = []
        delegate?.screenEdgeViewDragEnded(self)
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        !(cachedDraggedURLs.isEmpty ? extractFileURLs(from: sender) : cachedDraggedURLs).isEmpty
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = cachedDraggedURLs.isEmpty ? extractFileURLs(from: sender) : cachedDraggedURLs
        cachedDraggedURLs = []
        let point = convert(sender.draggingLocation, from: nil)
        return delegate?.screenEdgeView(self, performDrop: urls, at: point) ?? false
    }

    private func extractFileURLs(from info: NSDraggingInfo) -> [URL] {
        info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [
            .urlReadingFileURLsOnly: true
        ]) as? [URL] ?? []
    }
}

// MARK: - Touch Bar 顶层叠加视图（不拦截原生触摸）

private class PassthroughOverlayView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private final class PassthroughCursorView: PassthroughOverlayView {
    let scaledHotSpot: NSPoint
    private let imageView: NSImageView

    init(cursor: NSCursor, targetHeight: CGFloat) {
        let rawSize = cursor.image.size
        let scale = targetHeight / max(rawSize.height, 1)
        let size = NSSize(width: max(12, ceil(rawSize.width * scale)), height: targetHeight)
        self.scaledHotSpot = NSPoint(x: cursor.hotSpot.x * scale, y: cursor.hotSpot.y * scale)
        self.imageView = NSImageView(frame: NSRect(origin: .zero, size: size))
        super.init(frame: NSRect(origin: .zero, size: size))

        wantsLayer = true
        imageView.image = cursor.image
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.autoresizingMask = [.width, .height]
        addSubview(imageView)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

private final class PassthroughDragBadgeView: PassthroughOverlayView {
    init(fileURL: URL, count: Int, size: CGFloat) {
        let totalWidth = count > 1 ? size + 12 : size
        super.init(frame: NSRect(x: 0, y: 0, width: totalWidth, height: size))
        wantsLayer = true

        let icon = NSWorkspace.shared.icon(forFile: fileURL.path)
        icon.size = NSSize(width: size, height: size)
        let iconView = NSImageView(frame: NSRect(x: 0, y: 0, width: size, height: size))
        iconView.image = icon
        iconView.imageScaling = .scaleProportionallyUpOrDown
        addSubview(iconView)

        if count > 1 {
            let pill = NSTextField(labelWithString: "\(count)")
            pill.font = .systemFont(ofSize: 8, weight: .bold)
            pill.textColor = .white
            pill.alignment = .center
            pill.drawsBackground = true
            pill.backgroundColor = .systemBlue
            pill.wantsLayer = true
            pill.layer?.cornerRadius = 5
            pill.layer?.masksToBounds = true
            pill.frame = NSRect(x: size - 4, y: size - 10, width: 14, height: 10)
            addSubview(pill)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
