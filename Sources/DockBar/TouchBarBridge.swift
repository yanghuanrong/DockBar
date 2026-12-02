import AppKit
import Darwin

/// 后台 App 常驻 Touch Bar 没有公开 API。
/// 通过运行时解析 DFRFoundation / NSTouchBar 私有接口；符号缺失时 `isAvailable == false`，不会崩溃。
enum TouchBarBridge {
    private typealias SetPresenceFn = @convention(c) (CFString, Bool) -> Void
    private typealias CloseBoxFn = @convention(c) (Bool) -> Void
    // tray 可为 nil：Control Strip 模式必须传 nil，否则左侧会残留 x
    private typealias PresentFn = @convention(c) (AnyClass, Selector, NSTouchBar, Int64, NSString?) -> Void

    private static let dfr = dlopen(
        "/System/Library/PrivateFrameworks/DFRFoundation.framework/DFRFoundation",
        RTLD_NOW
    )

    private static let setPresenceFn: SetPresenceFn? = dfr
        .flatMap { dlsym($0, "DFRElementSetControlStripPresenceForIdentifier") }
        .map { unsafeBitCast($0, to: SetPresenceFn.self) }

    private static let closeBoxFn: CloseBoxFn? = dfr
        .flatMap { dlsym($0, "DFRSystemModalShowsCloseBoxWhenFrontMost") }
        .map { unsafeBitCast($0, to: CloseBoxFn.self) }

    private static let presentSel = NSSelectorFromString(
        "presentSystemModalTouchBar:placement:systemTrayItemIdentifier:"
    )
    private static let presentFn: PresentFn? = class_getClassMethod(NSTouchBar.self, presentSel)
        .map { unsafeBitCast(method_getImplementation($0), to: PresentFn.self) }

    private static let dismissSel = NSSelectorFromString("dismissSystemModalTouchBar:")
    private static let addTraySel = NSSelectorFromString("addSystemTrayItem:")
    private static let removeTraySel = NSSelectorFromString("removeSystemTrayItem:")

    static let isAvailable: Bool = {
        let bar = NSTouchBar.self as AnyObject
        let item = NSTouchBarItem.self as AnyObject
        return setPresenceFn != nil
            && presentFn != nil
            && bar.responds(to: dismissSel)
            && item.responds(to: addTraySel)
            && item.responds(to: removeTraySel)
    }()

    static func hideCloseBox() {
        closeBoxFn?(false)
    }

    struct CloseControlInfo {
        let title: String
        let imageName: String
        let actionName: String
        let hidden: Bool
        let alpha: CGFloat
        let size: CGSize
    }

    /// 扫描 Function Row，找出疑似系统关闭钮（供自动测试断言）。
    static func findCloseControls() -> [CloseControlInfo] {
        var found: [CloseControlInfo] = []
        for root in functionRowRoots() {
            collectCloseControls(in: root, into: &found)
        }
        return found
    }

    /// 仍可见（未隐藏且有尺寸）的关闭钮数量。
    static func visibleCloseControlCount() -> Int {
        findCloseControls().filter { !$0.hidden && $0.alpha > 0.01 && ($0.size.width > 1 || $0.size.height > 1) }.count
    }

    static func logCloseControlProbe(tag: String) {
        let all = findCloseControls()
        let visible = all.filter { !$0.hidden && $0.alpha > 0.01 && ($0.size.width > 1 || $0.size.height > 1) }
        DebugLog.write(
            "CLOSE_PROBE tag=\(tag) total=\(all.count) visible=\(visible.count) detail=\(visible.map { "\($0.title)/\($0.imageName)/\($0.actionName)" }.joined(separator: ","))"
        )
    }

    /// DFR 开关不够时，藏掉 Function Row 上残留的系统关闭钮（切 F 键再切回常见）。
    /// 匹配范围收窄，避免误伤 Dock / 操作条导致黑屏。
    static func hideLingeringCloseControls() {
        hideCloseBox()
        for root in functionRowRoots() {
            hideCloseControls(in: root)
        }
    }

    static func functionRowRoots() -> [NSView] {
        guard let rowClass = NSClassFromString("NSFunctionRow") as? NSObject.Type else { return [] }
        let selectors = ["_topLevelFunctionRowViews", "_topLevelViews"]
        for name in selectors {
            let sel = NSSelectorFromString(name)
            guard rowClass.responds(to: sel),
                  let unmanaged = rowClass.perform(sel),
                  let array = unmanaged.takeUnretainedValue() as? [NSView]
            else { continue }
            return array
        }
        return []
    }

    /// 估算 App 自定义区域可用宽度（含额度+Dock，止于右侧系统 `<` / Control Strip 之前）。
    /// 必须用 NSTouchBarView 宽度，不能用 FunctionRow 根宽：根宽略大时 item 总和一超标，
    /// 系统会把后面的 Dock `NSTouchBarItemContainerView` 直接 hidden + 0×0。
    static func measureAppRegionWidth() -> CGFloat? {
        let roots = functionRowRoots()
        guard !roots.isEmpty else { return nil }

        // 优先：找到系统 Control Strip 展开箭头 `<`，其左侧即 App 区右边界
        for root in roots {
            if let edge = controlStripLeadingEdge(in: root, root: root) {
                let width = edge - 2
                if width >= 500 { return width }
            }
        }

        // 其次：真实 item 画布 NSTouchBarView（本机约 820，比 root 828 更准）
        var touchBarViews: [CGFloat] = []
        for root in roots {
            collectTouchBarViewWidths(in: root, into: &touchBarViews)
        }
        if let best = touchBarViews.filter({ $0 >= 500 }).max() {
            return best
        }

        // 最后：root 宽度略收一点，避免 220+608 顶破画布
        if let rootWidth = roots.map(\.bounds.width).max(), rootWidth >= 500 {
            return max(500, rootWidth - 12)
        }
        return nil
    }

    private static func collectTouchBarViewWidths(in view: NSView, into widths: inout [CGFloat]) {
        let name = String(describing: type(of: view))
        if name.contains("NSTouchBarView"), !name.contains("Item") {
            widths.append(view.bounds.width)
        }
        for sub in view.subviews {
            collectTouchBarViewWidths(in: sub, into: &widths)
        }
    }

    /// 系统 Control Strip 左侧展开钮（`<`）在 root 坐标系中的 minX。
    private static func controlStripLeadingEdge(in view: NSView, root: NSView) -> CGFloat? {
        if let button = view as? NSButton, isControlStripChevron(button) {
            let frame = button.convert(button.bounds, to: root)
            return frame.minX
        }
        var found: CGFloat?
        for sub in view.subviews {
            if let edge = controlStripLeadingEdge(in: sub, root: root) {
                if let current = found {
                    found = min(current, edge)
                } else {
                    found = edge
                }
            }
        }
        return found
    }

    private static func isControlStripChevron(_ button: NSButton) -> Bool {
        let title = button.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if title == "<" || title == "‹" || title == "«" { return true }
        let imageName = button.image?.name()?.lowercased() ?? ""
        if imageName.contains("chevron") && (imageName.contains("left") || imageName.contains("back")) {
            return true
        }
        // 系统控制条展开控件常见 accessibility
        let label = button.accessibilityLabel()?.lowercased() ?? ""
        if label.contains("control strip") || label.contains("控制条") {
            return true
        }
        return false
    }

    static func logFunctionRowGeometry(tag: String) {
        let roots = functionRowRoots()
        let widths = roots.map { "\(Int($0.bounds.width))x\(Int($0.bounds.height))" }.joined(separator: ",")
        var chevronX = -1
        for root in roots {
            if let edge = controlStripLeadingEdge(in: root, root: root) {
                chevronX = Int(edge)
                break
            }
        }
        let measured = measureAppRegionWidth().map { Int($0) } ?? -1
        DebugLog.write(
            "TB_GEOM tag=\(tag) roots=\(roots.count) sizes=\(widths) chevronX=\(chevronX) measuredApp=\(measured)"
        )
    }

    private static func isCloseControl(_ button: NSButton) -> Bool {
        let title = button.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let imageName = button.image?.name()?.lowercased() ?? ""
        let actionName = button.action.map { NSStringFromSelector($0).lowercased() } ?? ""
        return title == "x"
            || title == "✕"
            || title == "×"
            || imageName == "nstouchbarclosebutton"
            || (imageName.contains("close") && actionName.contains("dismiss"))
            || actionName.contains("dismisssystemmodal")
    }

    private static func collectCloseControls(in view: NSView, into out: inout [CloseControlInfo]) {
        if let button = view as? NSButton, isCloseControl(button) {
            out.append(
                CloseControlInfo(
                    title: button.title,
                    imageName: button.image?.name() ?? "",
                    actionName: button.action.map { NSStringFromSelector($0) } ?? "",
                    hidden: button.isHidden,
                    alpha: button.alphaValue,
                    size: button.frame.size
                )
            )
        }
        if let stack = view as? NSStackView {
            for arranged in stack.arrangedSubviews {
                collectCloseControls(in: arranged, into: &out)
            }
        }
        for subview in view.subviews {
            collectCloseControls(in: subview, into: &out)
        }
    }

    private static func hideCloseControls(in view: NSView) {
        if let button = view as? NSButton, isCloseControl(button) {
            button.isHidden = true
            button.alphaValue = 0
            button.setFrameSize(.zero)
        }

        if let stack = view as? NSStackView {
            for arranged in stack.arrangedSubviews {
                hideCloseControls(in: arranged)
            }
        }
        for subview in view.subviews {
            hideCloseControls(in: subview)
        }
    }

    static func addTrayItem(_ item: NSTouchBarItem) {
        guard isAvailable else { return }
        NSTouchBarItem.perform(addTraySel, with: item)
        setPresenceFn?(item.identifier.rawValue as CFString, true)
    }

    static func removeTrayItem(_ item: NSTouchBarItem) {
        guard isAvailable else { return }
        setPresenceFn?(item.identifier.rawValue as CFString, false)
        NSTouchBarItem.perform(removeTraySel, with: item)
    }

    /// placement：0 = 保留 Control Strip；1 = 占满。
    /// Control Strip 模式 tray 传 nil，避免左侧 x 占位（与 Pock 一致）。
    static func present(
        _ bar: NSTouchBar,
        trayIdentifier: NSTouchBarItem.Identifier,
        placement: Int64 = 1
    ) {
        guard isAvailable, let presentFn else { return }
        hideCloseBox()
        let tray: NSString? = (placement == 0) ? nil : (trayIdentifier.rawValue as NSString)
        presentFn(
            NSTouchBar.self,
            presentSel,
            bar,
            placement,
            tray
        )
        DebugLog.write(
            "TouchBarBridge.present placement=\(placement) tray=\(tray != nil) visible=\(bar.isVisible)"
        )
        DispatchQueue.main.async {
            hideLingeringCloseControls()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            hideLingeringCloseControls()
        }
    }

    static func dismiss(_ bar: NSTouchBar) {
        guard isAvailable else { return }
        NSTouchBar.perform(dismissSel, with: bar)
    }
}

enum TouchBarSetup {
    private static let domain = "com.apple.touchbar.agent" as CFString
    private static let modeKey = "PresentationModeGlobal" as CFString
    private static let perAppKey = "PresentationModePerApp" as CFString

    static var presentationMode: String? {
        CFPreferencesAppSynchronize(domain)
        return CFPreferencesCopyAppValue(modeKey, domain) as? String
    }

    static var modeHidesDock: Bool {
        presentationMode == "functionKeys"
    }

    static var modeDescription: String {
        switch presentationMode {
        case "functionKeys": return "F1、F2 等键"
        case "fullControlStrip": return "展开的控制条"
        case "appWithControlStrip", nil: return "App 控制 + 控制条"
        case "app": return "仅 App 控制"
        case let other?: return other
        }
    }

    /// 只读：尊重系统「按 App」设置，不改写用户偏好。
    static func perAppMode(for bundleID: String) -> String? {
        CFPreferencesAppSynchronize(domain)
        guard let dict = CFPreferencesCopyAppValue(perAppKey, domain) as? [String: String] else {
            return nil
        }
        return dict[bundleID]
    }

    /// 前台 App 被设成 F1–F12 时，应让出 Touch Bar，不要盖住系统功能键。
    static var frontmostForcesFunctionKeys: Bool {
        guard let bundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier else {
            return false
        }
        // 自己在前台时不算「挡 Dock」
        if bundleID == Bundle.main.bundleIdentifier { return false }
        return perAppMode(for: bundleID) == "functionKeys"
    }

    /// 先保证能显示：不改系统 PresentationMode / 不碰 PresentationModePerApp。
    @discardableResult
    static func applyLayout(showControlStrip: Bool) -> Bool {
        DebugLog.write(
            "TouchBarSetup.applyLayout skip-force current=\(presentationMode ?? "nil") wantStrip=\(showControlStrip) frontFn=\(frontmostForcesFunctionKeys)"
        )
        return true
    }
}
