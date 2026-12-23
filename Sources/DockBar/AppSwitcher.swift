import AppKit
import ApplicationServices

/// 切换策略（双屏分桌面实测）：
/// 1. 找到窗口所在 space → `SLSManagedDisplaySetCurrentSpace` 切那块屏的桌面
/// 2. SkyLight `makeFront` 聚焦窗口
/// 3. System Events / AppleScript 兜底
enum AppSwitcher {
    private static let queue = DispatchQueue(label: "com.yanghuanrong.dockbar.switcher", qos: .userInitiated)
    private static var clickSerial = 0
    private static let clickLock = NSLock()

    @discardableResult
    static func open(_ tile: DockTile) -> Bool {
        DebugLog.write("AppSwitcher.open kind=\(tile.kind) bundle=\(tile.bundleID ?? "nil") url=\(tile.url?.path ?? "nil")")

        switch tile.kind {
        case .trash:
            let path = tile.url?.path
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash").path
            return NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: path)

        case .folder:
            guard let url = tile.url else { return false }
            return NSWorkspace.shared.open(url)

        case .app:
            // 对齐系统 Dock：再点当前前台 App → 隐藏
            if tile.isFrontmost, let bundleID = tile.bundleID, !bundleID.isEmpty {
                let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                    .filter { $0.activationPolicy == .regular }
                if let app = running.first, app.isActive {
                    // 窗口全部最小化/收起时不隐藏，落到下方恢复路径（对齐系统 Dock 行为）
                    if hasVisibleWindow(pid: app.processIdentifier) {
                        let ok = app.hide()
                        DebugLog.write("AppSwitcher.hide frontmost id=\(bundleID) ok=\(ok)")
                        return ok
                    }
                    DebugLog.write("AppSwitcher.skip-hide no-visible-window id=\(bundleID)")
                }
            }
            if let bundleID = tile.bundleID, !bundleID.isEmpty {
                return launch(bundleIdentifier: bundleID, fallbackURL: tile.url)
            }
            if let url = tile.url {
                return openURL(url)
            }
            return false

        case .divider:
            return false
        }
    }

    /// 供长按「显示窗口」强制前置，不走「再点隐藏」。
    @discardableResult
    static func reveal(bundleIdentifier: String, fallbackURL: URL?, windowID: CGWindowID?) -> Bool {
        ensurePermissions()
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
            .filter { $0.activationPolicy == .regular }
        guard let app = running.first else {
            return launch(bundleIdentifier: bundleIdentifier, fallbackURL: fallbackURL)
        }
        _ = app.unhide()
        let pid = app.processIdentifier
        clickLock.lock()
        clickSerial += 1
        let serial = clickSerial
        clickLock.unlock()
        queue.async {
            if let windowID, windowID != 0 {
                let spaces = SkyLightBridge.spaces(of: windowID)
                if let target = spaces.first {
                    _ = SkyLightBridge.switchToSpace(target)
                    Thread.sleep(forTimeInterval: 0.25)
                }
                _ = SkyLightBridge.makeFront(pid: pid, window: windowID)
                _ = raiseViaAX(pid: pid, window: windowID)
                _ = deminimizeWindows(pid: pid, bundleID: bundleIdentifier, bringFront: false)
            } else {
                _ = raiseAcrossSpaces(pid: pid, bundleID: bundleIdentifier, serial: serial)
            }
        }
        return true
    }

    @discardableResult
    static func launch(bundleIdentifier: String, fallbackURL: URL?) -> Bool {
        ensurePermissions()

        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
            .filter { $0.activationPolicy == .regular }
        DebugLog.write(
            "AppSwitcher.launch id=\(bundleIdentifier) running=\(running.count) sky=\(SkyLightBridge.isAvailable) ax=\(AXIsProcessTrusted())"
        )

        guard let app = running.first else {
            if let fallbackURL { return openURL(fallbackURL) }
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) {
                return openURL(url)
            }
            return false
        }

        _ = app.unhide()
        let pid = app.processIdentifier
        let url = fallbackURL ?? app.bundleURL

        clickLock.lock()
        clickSerial += 1
        let serial = clickSerial
        clickLock.unlock()

        // 跨桌面必须先切 Space，不能先 SE（会把焦点留在当前桌面）
        queue.async {
            // 无辅助功能权限且窗口全部不可见（最小化/Cmd+W 收起）时：
            // SE/AppleScript activate/reopen 都唤不回窗口（微信对 reopen 无响应），
            // 直接走 LaunchServices reopen —— 系统 Dock 点图标的等价语义，无需任何权限
            if !AXIsProcessTrusted() {
                let candidates = normalWindows(of: pid)
                if !candidates.isEmpty && !candidates.contains(where: { isWindowOnscreen($0) }) {
                    DebugLog.write("AppSwitcher.restore-via-LS pid=\(pid) id=\(bundleIdentifier)")
                    if let url {
                        _ = openURL(url)
                        return
                    }
                }
            }
            let raised = raiseAcrossSpaces(pid: pid, bundleID: bundleIdentifier, serial: serial)
            DebugLog.write("AppSwitcher.raiseAcrossSpaces pid=\(pid) ok=\(raised)")
            if raised { return }

            DispatchQueue.main.async {
                if activateViaSystemEvents(bundleIdentifier: bundleIdentifier) { return }
                if activateViaAppleScriptApp(bundleIdentifier: bundleIdentifier) { return }
                if reopenApplication(bundleIdentifier: bundleIdentifier) { return }
                if let url { _ = openURL(url) }
            }
        }
        return true
    }

    // MARK: - Cross-space

    private static func raiseAcrossSpaces(pid: pid_t, bundleID: String, serial: Int) -> Bool {
        guard SkyLightBridge.isAvailable else {
            DebugLog.write("AppSwitcher.sky unavailable")
            return false
        }

        // 先 AX 还原（不抢前台）；System Events 放到 makeFront 之后，避免未切 Space 就激活
        if AXIsProcessTrusted() {
            let early = deminimizeViaAX(pid: pid)
            DebugLog.write("AppSwitcher.deminimize.earlyAX ok=\(early)")
        }

        let candidates = windowsToRaise(of: pid)
        DebugLog.write(
            "AppSwitcher.candidates pid=\(pid) count=\(candidates.count) ids=\(candidates.prefix(8).map { "\($0.id):\($0.spaces)" }.joined(separator: ","))"
        )
        guard !candidates.isEmpty else {
            let restored = deminimizeWindows(pid: pid, bundleID: bundleID, bringFront: true)
            // 仅有「前台 + App 身份」不够：窗口全关（非最小化）时图标会亮但无窗口，
            // 必须要求确有可见窗口，否则交给 fallback（reopen / LaunchServices）恢复
            return restored && frontmostBundleID() == bundleID && hasVisibleWindow(pid: pid)
        }

        var restoreAttempted = false
        for item in candidates.prefix(8) {
            if isSuperseded(serial) { return true }

            let wid = item.id
            let targetSpaces = item.spaces

            // 1) 若窗口有明确桌面，且该屏当前不是这个桌面 → 先切屏
            if let target = targetSpaces.first {
                let displayCurrent = SkyLightBridge.currentSpace(onDisplayContaining: target)
                if displayCurrent != target {
                    let switched = SkyLightBridge.switchToSpace(target)
                    DebugLog.write(
                        "AppSwitcher.switchToSpace \(target) displayWas=\(displayCurrent.map(String.init) ?? "?") ok=\(switched)"
                    )
                    // 等动画
                    Thread.sleep(forTimeInterval: 0.35)
                } else {
                    DebugLog.write("AppSwitcher.alreadyOnSpace \(target)")
                }
            }

            // 2) 聚焦窗口，并再清一次最小化（切 Space 后状态可能仍粘着）
            let okFront = SkyLightBridge.makeFront(pid: pid, window: wid)
            // SkyLight 私有事件在部分系统上只激活 App、不抬窗口 z-order，
            // 再用 AX raise 把目标窗口明确抬到最前（有辅助功能权限时）
            let axRaised = raiseViaAX(pid: pid, window: wid)
            DebugLog.write("AppSwitcher.makeFront wid=\(wid) spaces=\(targetSpaces) ok=\(okFront) axRaise=\(axRaised)")
            guard okFront || axRaised else { continue }
            // 还原脚本是 App 级的（对整个 App 的窗口生效），只需为首个候选跑一次
            var restored = false
            if !restoreAttempted {
                restored = deminimizeWindows(pid: pid, bundleID: bundleID, bringFront: false)
                if AXIsProcessTrusted() && hasMinimizedWindow(pid: pid) {
                    _ = reopenApplication(bundleIdentifier: bundleID)
                    restored = deminimizeWindows(pid: pid, bundleID: bundleID, bringFront: false) || restored
                } else if !AXIsProcessTrusted() && !restored {
                    _ = reopenApplication(bundleIdentifier: bundleID)
                }
                restoreAttempted = true
            }

            // 3) 校验：前台对 +（有目标桌面时）该屏当前桌面要对
            //    有 AX 时可确认窗口已取消最小化；无 AX 时只能尽力 deminimize/reopen
            // 无 AX 时还原手段有限，缩短校验等待；有 AX 时保留动画余量
            let verifyTimeout: TimeInterval = AXIsProcessTrusted() ? 1.5 : 0.4
            let started = Date()
            while Date().timeIntervalSince(started) < verifyTimeout {
                if isSuperseded(serial) { return true }
                let frontOK = frontmostBundleID() == bundleID
                let spaceOK: Bool = {
                    guard let target = targetSpaces.first else { return true }
                    return SkyLightBridge.currentSpace(onDisplayContaining: target) == target
                }()
                // 目标窗口自身的 onscreen 判定（无需权限）：
                // 最小化 / 被收起（orderOut）/ 在其他桌面 都算不可见；
                // 只看本窗口，避免 App 的隐藏 helper 窗口被误当成「已唤起」
                let visibleOK = isWindowOnscreen(wid)
                if frontOK && spaceOK && visibleOK {
                    DebugLog.write(
                        "AppSwitcher.raised front=\(frontmostBundleID() ?? "?") space=\(targetSpaces.first.map(String.init) ?? "-") restored=\(restored)"
                    )
                    return true
                }
                Thread.sleep(forTimeInterval: 0.05)
            }

            // 前台对了也算阶段性成功（桌面动画可能慢）；但窗口仍不可见不算成功，
            // 交由兜底链路（reopen / openURL）恢复，避免「前台了却没窗口」的假成功
            if frontmostBundleID() == bundleID {
                _ = deminimizeWindows(pid: pid, bundleID: bundleID, bringFront: false)
                if let target = targetSpaces.first {
                    _ = SkyLightBridge.switchToSpace(target)
                    Thread.sleep(forTimeInterval: 0.25)
                    _ = SkyLightBridge.makeFront(pid: pid, window: wid)
                    _ = raiseViaAX(pid: pid, window: wid)
                }
                if isWindowOnscreen(wid) { return true }
                DebugLog.write("AppSwitcher.front-but-invisible pid=\(pid) id=\(bundleID) → fallback")
                if !AXIsProcessTrusted() { warnIfAccessibilityMissing() }
                return false
            }
        }
        return false
    }

    private struct Candidate {
        let id: CGWindowID
        let spaces: [UInt64]
    }

    private static func windowsToRaise(of pid: pid_t) -> [Candidate] {
        let all = normalWindows(of: pid)
        var onOther: [Candidate] = []
        var onCurrent: [Candidate] = []
        var unknown: [Candidate] = []

        for wid in all {
            let spaces = SkyLightBridge.spaces(of: wid)
            let item = Candidate(id: wid, spaces: spaces)
            guard let target = spaces.first else {
                unknown.append(item)
                continue
            }
            let displayCurrent = SkyLightBridge.currentSpace(onDisplayContaining: target)
            if displayCurrent == target {
                onCurrent.append(item)
            } else {
                onOther.append(item)
            }
        }
        // 有明确 Space 的窗口优先；空 spaces 常是占位/最小化残留，最后再试
        return onOther + onCurrent + unknown
    }

    /// 还原最小化窗口。优先 AX；无 AX 时走 System Events（同样需要辅助功能授权）。
    @discardableResult
    private static func deminimizeWindows(pid: pid_t, bundleID: String, bringFront: Bool) -> Bool {
        if AXIsProcessTrusted() {
            _ = deminimizeViaAX(pid: pid)
            if hasMinimizedWindow(pid: pid) {
                _ = deminimizeViaSystemEvents(bundleIdentifier: bundleID, bringFront: bringFront)
            }
            return !hasMinimizedWindow(pid: pid)
        }

        // 无 AX 时无法可靠探测；SE 脚本无报错即视为完成（含「本来就没最小化」）
        return deminimizeViaSystemEvents(bundleIdentifier: bundleID, bringFront: bringFront)
    }

    @discardableResult
    private static func deminimizeViaAX(pid: pid_t) -> Bool {
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.8)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &value) == .success else {
            return false
        }
        var changed = false
        for element in (value as? [AXUIElement]) ?? [] {
            var minimized: CFTypeRef?
            AXUIElementCopyAttributeValue(element, kAXMinimizedAttribute as CFString, &minimized)
            guard (minimized as? Bool) == true else { continue }
            if AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString, kCFBooleanFalse) == .success {
                _ = AXUIElementPerformAction(element, kAXRaiseAction as CFString)
                changed = true
            }
        }
        return changed
    }

    @discardableResult
    private static func deminimizeViaSystemEvents(bundleIdentifier: String, bringFront: Bool) -> Bool {
        let escaped = escape(bundleIdentifier)
        let frontLine = bringFront ? "set frontmost to true" : ""
        let source = """
        tell application "System Events"
          tell (first process whose bundle identifier is "\(escaped)")
            \(frontLine)
            set restoredCount to 0
            repeat with w in windows
              try
                if value of attribute "AXMinimized" of w is true then
                  set value of attribute "AXMinimized" of w to false
                  set restoredCount to restoredCount + 1
                end if
              end try
            end repeat
            return restoredCount
          end tell
        end tell
        """
        var error: NSDictionary?
        let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
        if let error {
            DebugLog.write("AppSwitcher.deminimize.SE error=\(error)")
            if String(describing: error).contains("-25211") {
                warnIfAccessibilityMissing()
            }
            return false
        }
        let restoredCount = Int(result?.int32Value ?? 0)
        DebugLog.write("AppSwitcher.deminimize.SE restoredCount=\(restoredCount) bringFront=\(bringFront)")
        return true
    }

    /// 部分 App 对 `reopen` 会自己取消最小化（不依赖辅助功能，作为弱兜底）。
    @discardableResult
    private static func reopenApplication(bundleIdentifier: String) -> Bool {
        let escaped = escape(bundleIdentifier)
        let source = """
        tell application id "\(escaped)"
          try
            reopen
          end try
          activate
        end tell
        """
        var error: NSDictionary?
        _ = NSAppleScript(source: source)?.executeAndReturnError(&error)
        if let error {
            DebugLog.write("AppSwitcher.reopen error=\(error)")
            return false
        }
        // reopen 无脚本报错不等于窗口已出现，等窗口真正上屏才算成功
        let visible = regularAppPid(bundleIdentifier: bundleIdentifier)
            .map { waitForVisibleWindow(pid: $0, timeout: 0.6) } ?? false
        DebugLog.write("AppSwitcher.reopen ok id=\(bundleIdentifier) visible=\(visible)")
        return visible
    }

    private static func hasMinimizedWindow(pid: pid_t) -> Bool {
        // AX 可读时直接查；不可信时保守返回 false，避免挡住 makeFront 成功路径
        guard AXIsProcessTrusted() else { return false }
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.35)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &value) == .success else {
            return false
        }
        for element in (value as? [AXUIElement]) ?? [] {
            var minimized: CFTypeRef?
            AXUIElementCopyAttributeValue(element, kAXMinimizedAttribute as CFString, &minimized)
            if (minimized as? Bool) == true { return true }
        }
        return false
    }

    /// 指定窗口当前是否在屏上可见（无需任何权限；最小化/被收起的窗口不算）。
    private static func isWindowOnscreen(_ windowID: CGWindowID) -> Bool {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.contains { ($0[kCGWindowNumber as String] as? CGWindowID) == windowID }
    }

    /// 等待 App 出现可见常规窗口（给 reopen / LaunchServices 建窗留时间）。
    private static func waitForVisibleWindow(pid: pid_t, timeout: TimeInterval) -> Bool {
        let started = Date()
        while Date().timeIntervalSince(started) < timeout {
            if hasVisibleWindow(pid: pid) { return true }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return hasVisibleWindow(pid: pid)
    }

    private static func regularAppPid(bundleIdentifier: String) -> pid_t? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
            .first { $0.activationPolicy == .regular }?
            .processIdentifier
    }

    /// App 当前在任一屏幕上有可见的常规窗口（无需任何权限；最小化/被收起的窗口不算）。
    private static func hasVisibleWindow(pid: pid_t) -> Bool {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.contains { info in
            info[kCGWindowOwnerPID as String] as? pid_t == pid
                && info[kCGWindowLayer as String] as? Int == 0
                && (info[kCGWindowAlpha as String] as? Double ?? 1) > 0
        }
    }

    private static func normalWindows(of pid: pid_t) -> [CGWindowID] {
        let list = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { info in
            guard info[kCGWindowOwnerPID as String] as? pid_t == pid,
                  info[kCGWindowLayer as String] as? Int == 0,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let bounds = info[kCGWindowBounds as String] as? [String: CGFloat],
                  (bounds["Width"] ?? 0) > 40,
                  (bounds["Height"] ?? 0) > 40 else { return nil }
            return info[kCGWindowNumber as String] as? CGWindowID
        }
    }

    private static func axWindow(pid: pid_t, window: CGWindowID) -> AXUIElement? {
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.8)
        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &value) == .success {
            for element in (value as? [AXUIElement]) ?? [] {
                if SkyLightBridge.windowID(of: element) == window {
                    return containingWindow(of: element) ?? element
                }
            }
        }
        for elementID in UInt64(0)..<600 {
            guard let element = SkyLightBridge.element(pid: pid, elementID: elementID) else { continue }
            if SkyLightBridge.windowID(of: element) == window {
                return containingWindow(of: element) ?? element
            }
        }
        return nil
    }

    /// AX 层把指定窗口抬到最前并设为焦点窗口。
    /// `SkyLightBridge.makeFront` 只保证 App 成为前台，窗口 z-order 需 AX raise 兜底。
    @discardableResult
    private static func raiseViaAX(pid: pid_t, window: CGWindowID) -> Bool {
        guard AXIsProcessTrusted() else { return false }
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.8)
        AXUIElementSetAttributeValue(appElement, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        guard let element = axWindow(pid: pid, window: window) else { return false }
        AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        let raised = AXUIElementPerformAction(element, kAXRaiseAction as CFString) == .success
        AXUIElementSetAttributeValue(element, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        return raised
    }

    private static func containingWindow(of element: AXUIElement) -> AXUIElement? {
        var role: CFTypeRef?
        AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
        if (role as? String) == (kAXWindowRole as String) { return element }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXWindowAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func frontmostBundleID() -> String? {
        DispatchQueue.main.sync {
            NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        }
    }

    private static func isSuperseded(_ serial: Int) -> Bool {
        clickLock.lock()
        defer { clickLock.unlock() }
        return clickSerial != serial
    }

    // MARK: - Permissions / fallbacks

    private static var didWarnAccessibilityThisRun = false

    /// 只静默检查，绝不在启动时弹出系统「辅助功能」对话框。
    /// （每次 ad-hoc 重签会换代码签名，系统弹窗也不会真正记住勾选。）
    static func ensurePermissions() {
        DebugLog.write("AX trusted=\(AXIsProcessTrusted()) sky=\(SkyLightBridge.isAvailable)")
    }

    /// 用户点「检查切换权限」时才主动请求系统提示。
    static func promptAccessibilityIfNeeded() {
        guard !AXIsProcessTrusted() else { return }
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(opts)
    }

    /// 还原最小化/收起失败时提醒（每次进程启动最多一次；自定义 Alert，不是系统 TCC 弹窗）。
    static func warnIfAccessibilityMissing() {
        guard !AXIsProcessTrusted() else { return }
        guard !didWarnAccessibilityThisRun else { return }
        didWarnAccessibilityThisRun = true
        DispatchQueue.main.async {
            let alert = NSAlert()
            alert.messageText = "需要辅助功能权限"
            alert.informativeText = """
            恢复最小化/收起的窗口需要「辅助功能」。

            请到 系统设置 → 隐私与安全性 → 辅助功能：
            1. 若列表已有 DockBar，先删除（减号）——重新编译后签名变化会让旧勾选静默失效；
            2. 点「+」添加 /Applications/DockBar.app 并开启。

            （本次未授权时，点击会走系统 Dock 同等的 LaunchServices 路径，
            仍能唤回窗口，只是多花约 1 秒。）
            """
            alert.alertStyle = .warning
            alert.addButton(withTitle: "打开设置")
            alert.addButton(withTitle: "稍后")
            if alert.runModal() == .alertFirstButtonReturn {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                    NSWorkspace.shared.open(url)
                }
            }
        }
    }

    static func permissionStatus() -> (ax: Bool, automation: Bool, detail: String) {
        let ax = AXIsProcessTrusted()
        var error: NSDictionary?
        _ = NSAppleScript(source: """
        tell application "System Events"
          return name of first process
        end tell
        """)?.executeAndReturnError(&error)
        return (ax, error == nil, error.map { "\($0)" } ?? "ok")
    }

    @discardableResult
    private static func activateViaSystemEvents(bundleIdentifier: String) -> Bool {
        let escaped = escape(bundleIdentifier)
        let source = """
        tell application "System Events"
          tell (first process whose bundle identifier is "\(escaped)")
            set frontmost to true
            repeat with w in windows
              try
                if value of attribute "AXMinimized" of w is true then
                  set value of attribute "AXMinimized" of w to false
                end if
              end try
            end repeat
          end tell
          delay 0.05
          return bundle identifier of first process whose frontmost is true
        end tell
        """
        var error: NSDictionary?
        let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
        if let error {
            DebugLog.write("AppSwitcher.SystemEvents error=\(error)")
            return false
        }
        let returned = result?.stringValue ?? "?"
        let ok = returned == bundleIdentifier
        // 只校验 frontmost 会把「已聚焦但无窗口」当成功，导致后续 reopen/openURL 不执行
        let visible = regularAppPid(bundleIdentifier: bundleIdentifier)
            .map { waitForVisibleWindow(pid: $0, timeout: 0.3) } ?? false
        DebugLog.write("AppSwitcher.SystemEvents returned=\(returned) ok=\(ok) visible=\(visible)")
        return ok && visible
    }

    @discardableResult
    private static func activateViaAppleScriptApp(bundleIdentifier: String) -> Bool {
        let escaped = escape(bundleIdentifier)
        let source = """
        tell application id "\(escaped)" to activate
        delay 0.1
        tell application "System Events"
          tell (first process whose bundle identifier is "\(escaped)")
            repeat with w in windows
              try
                if value of attribute "AXMinimized" of w is true then
                  set value of attribute "AXMinimized" of w to false
                end if
              end try
            end repeat
          end tell
          return bundle identifier of first process whose frontmost is true
        end tell
        """
        var error: NSDictionary?
        let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
        if let error {
            DebugLog.write("AppSwitcher.app.id error=\(error)")
            return false
        }
        let returned = result?.stringValue ?? "?"
        let ok = returned == bundleIdentifier
        let visible = regularAppPid(bundleIdentifier: bundleIdentifier)
            .map { waitForVisibleWindow(pid: $0, timeout: 0.3) } ?? false
        DebugLog.write("AppSwitcher.app.id returned=\(returned) ok=\(ok) visible=\(visible)")
        return ok && visible
    }

    private static func escape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    @discardableResult
    private static func openURL(_ url: URL) -> Bool {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: config) { app, error in
            if let error {
                DebugLog.write("AppSwitcher.openURL error=\(error.localizedDescription)")
                return
            }
            if let id = app?.bundleIdentifier, let pid = app?.processIdentifier {
                queue.async {
                    _ = raiseAcrossSpaces(pid: pid, bundleID: id, serial: clickSerial)
                }
            }
            DebugLog.write("AppSwitcher.openURL launched=\(app?.bundleIdentifier ?? "?")")
        }
        DebugLog.write("AppSwitcher.openURL queued path=\(url.path)")
        return true
    }
}
