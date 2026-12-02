import AppKit
import ApplicationServices

/// 切换策略（双屏分桌面实测）：
/// 1. 找到窗口所在 space → `SLSManagedDisplaySetCurrentSpace` 切那块屏的桌面
/// 2. SkyLight `makeFront` 聚焦窗口
/// 3. System Events / AppleScript 兜底
enum AppSwitcher {
    private static let queue = DispatchQueue(label: "com.yanghuanrong.touchbar.switcher", qos: .userInitiated)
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

        case .app:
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
            let raised = raiseAcrossSpaces(pid: pid, bundleID: bundleIdentifier, serial: serial)
            DebugLog.write("AppSwitcher.raiseAcrossSpaces pid=\(pid) ok=\(raised)")
            if raised { return }

            DispatchQueue.main.async {
                if activateViaSystemEvents(bundleIdentifier: bundleIdentifier) { return }
                if activateViaAppleScriptApp(bundleIdentifier: bundleIdentifier) { return }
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

        let candidates = windowsToRaise(of: pid)
        DebugLog.write(
            "AppSwitcher.candidates pid=\(pid) count=\(candidates.count) ids=\(candidates.prefix(8).map { "\($0.id):\($0.spaces)" }.joined(separator: ","))"
        )
        guard !candidates.isEmpty else { return false }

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

            // 2) 聚焦窗口
            let okFront = SkyLightBridge.makeFront(pid: pid, window: wid)
            DebugLog.write("AppSwitcher.makeFront wid=\(wid) spaces=\(targetSpaces) ok=\(okFront)")
            guard okFront else { continue }

            if AXIsProcessTrusted(), let element = axWindow(pid: pid, window: wid) {
                AXUIElementSetMessagingTimeout(element, 0.35)
                AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
                _ = AXUIElementPerformAction(element, kAXRaiseAction as CFString)
            }

            // 3) 校验：前台对 +（有目标桌面时）该屏当前桌面要对
            let started = Date()
            while Date().timeIntervalSince(started) < 1.5 {
                if isSuperseded(serial) { return true }
                let frontOK = frontmostBundleID() == bundleID
                let spaceOK: Bool = {
                    guard let target = targetSpaces.first else { return true }
                    return SkyLightBridge.currentSpace(onDisplayContaining: target) == target
                }()
                if frontOK && spaceOK {
                    DebugLog.write(
                        "AppSwitcher.raised front=\(frontmostBundleID() ?? "?") space=\(targetSpaces.first.map(String.init) ?? "-")"
                    )
                    return true
                }
                Thread.sleep(forTimeInterval: 0.05)
            }

            // 前台对了也算阶段性成功（桌面动画可能慢）
            if frontmostBundleID() == bundleID {
                if let target = targetSpaces.first {
                    _ = SkyLightBridge.switchToSpace(target)
                    Thread.sleep(forTimeInterval: 0.25)
                    _ = SkyLightBridge.makeFront(pid: pid, window: wid)
                }
                return frontmostBundleID() == bundleID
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
        return onOther + unknown + onCurrent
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

    private static var didPrompt = false

    static func ensurePermissions() {
        guard !didPrompt else { return }
        didPrompt = true
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(opts)
        DebugLog.write("AX trusted=\(trusted) sky=\(SkyLightBridge.isAvailable)")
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
          set frontmost of first process whose bundle identifier is "\(escaped)" to true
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
        DebugLog.write("AppSwitcher.SystemEvents returned=\(returned) ok=\(ok)")
        return ok
    }

    @discardableResult
    private static func activateViaAppleScriptApp(bundleIdentifier: String) -> Bool {
        let escaped = escape(bundleIdentifier)
        let source = """
        tell application id "\(escaped)" to activate
        delay 0.1
        tell application "System Events"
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
        DebugLog.write("AppSwitcher.app.id returned=\(returned) ok=\(ok)")
        return ok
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
