import AppKit
import Darwin

/// 后台 App 常驻 Touch Bar 没有公开 API。
/// 通过运行时解析 DFRFoundation / NSTouchBar 私有接口；符号缺失时 `isAvailable == false`，不会崩溃。
enum TouchBarBridge {
    private typealias SetPresenceFn = @convention(c) (CFString, Bool) -> Void
    private typealias CloseBoxFn = @convention(c) (Bool) -> Void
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

    /// DFR 开关不够时，直接藏掉 Function Row 上残留的 x / close 占位（展开 Control Strip 后再关掉常见）。
    static func hideLingeringCloseControls() {
        hideCloseBox()
        guard let rowClass = NSClassFromString("NSFunctionRow") as? NSObject.Type else { return }

        let selectors = ["_topLevelFunctionRowViews", "_topLevelViews"]
        var views: [NSView] = []
        for name in selectors {
            let sel = NSSelectorFromString(name)
            guard rowClass.responds(to: sel),
                  let unmanaged = rowClass.perform(sel),
                  let array = unmanaged.takeUnretainedValue() as? [NSView]
            else { continue }
            views = array
            break
        }

        for root in views {
            hideCloseControls(in: root)
        }
    }

    private static func hideCloseControls(in view: NSView) {
        if let button = view as? NSButton {
            let title = button.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let imageName = button.image?.name()?.lowercased() ?? ""
            let actionName = button.action.map { NSStringFromSelector($0).lowercased() } ?? ""
            let looksLikeClose =
                title == "x"
                || title == "✕"
                || title == "×"
                || imageName.contains("close")
                || imageName.contains("dismiss")
                || actionName.contains("dismiss")
                || actionName.contains("close")
            if looksLikeClose {
                button.isHidden = true
                button.alphaValue = 0
                button.setFrameSize(.zero)
            }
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

    /// placement：0 = 保留右侧 Control Strip（音量等）；1 = 占满整条。
    /// 与 Pock 一致：present 时 trayIdentifier 传 nil，避免系统 modal 左侧留下 x 占位。
    static func present(
        _ bar: NSTouchBar,
        trayIdentifier: NSTouchBarItem.Identifier?,
        placement: Int64 = 0
    ) {
        guard isAvailable else { return }
        hideCloseBox()
        // Control Strip 模式不传 tray id；占满模式仍可传，便于从托盘按钮恢复。
        let tray: NSString? = (placement == 0) ? nil : trayIdentifier.map { $0.rawValue as NSString }
        presentFn?(
            NSTouchBar.self,
            presentSel,
            bar,
            placement,
            tray
        )
        DispatchQueue.main.async {
            hideLingeringCloseControls()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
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

    /// 对齐 Pock：显示 Control Strip 时切到 `appWithControlStrip`，占满时用 `app`。
    @discardableResult
    static func applyLayout(showControlStrip: Bool) -> Bool {
        let target = showControlStrip ? "appWithControlStrip" : "app"
        if presentationMode == target { return true }
        CFPreferencesSetAppValue(modeKey, target as CFString, domain)
        let ok = CFPreferencesAppSynchronize(domain)
        reloadControlStrip()
        DebugLog.write("TouchBarSetup.applyLayout mode=\(target) ok=\(ok)")
        return ok
    }

    static func reloadControlStrip() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        process.arguments = ["ControlStrip"]
        try? process.run()
    }
}
