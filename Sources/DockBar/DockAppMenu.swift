import AppKit
import ApplicationServices

/// 长按 Dock 图标弹出的菜单（对齐系统 Dock 的常用项）。
enum DockAppMenu {
    struct WindowItem {
        let windowID: CGWindowID
        let title: String
        let isMinimized: Bool
    }

    static func windows(for tile: DockTile) -> [WindowItem] {
        guard tile.kind == .app,
              let bundleID = tile.bundleID,
              let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                .first(where: { $0.activationPolicy == .regular })
        else { return [] }

        let pid = app.processIdentifier
        var items: [WindowItem] = []

        if AXIsProcessTrusted() {
            let axApp = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(axApp, 0.25)
            var value: CFTypeRef?
            if AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &value) == .success {
                for element in (value as? [AXUIElement]) ?? [] {
                    var role: CFTypeRef?
                    AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
                    guard (role as? String) == (kAXWindowRole as String) else { continue }

                    var titleRef: CFTypeRef?
                    AXUIElementCopyAttributeValue(element, kAXTitleAttribute as CFString, &titleRef)
                    let title = (titleRef as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

                    var minimizedRef: CFTypeRef?
                    AXUIElementCopyAttributeValue(element, kAXMinimizedAttribute as CFString, &minimizedRef)
                    let minimized = (minimizedRef as? Bool) == true

                    let wid = SkyLightBridge.windowID(of: element) ?? 0
                    items.append(WindowItem(windowID: wid, title: title.isEmpty ? "窗口" : title, isMinimized: minimized))
                }
            }
        }

        if items.isEmpty {
            let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
            for info in list {
                guard info[kCGWindowOwnerPID as String] as? pid_t == pid,
                      info[kCGWindowLayer as String] as? Int == 0,
                      let wid = info[kCGWindowNumber as String] as? CGWindowID
                else { continue }
                let title = (info[kCGWindowName as String] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                items.append(WindowItem(windowID: wid, title: title.isEmpty ? "窗口" : title, isMinimized: false))
            }
        }

        return items
    }

    @discardableResult
    static func quit(tile: DockTile) -> Bool {
        guard let bundleID = tile.bundleID,
              let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                .first(where: { $0.activationPolicy == .regular })
        else { return false }
        return app.terminate()
    }

    @discardableResult
    static func hide(tile: DockTile) -> Bool {
        guard let bundleID = tile.bundleID,
              let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                .first(where: { $0.activationPolicy == .regular })
        else { return false }
        return app.hide()
    }

    @discardableResult
    static func showWindow(tile: DockTile, windowID: CGWindowID) -> Bool {
        guard let bundleID = tile.bundleID,
              let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                .first(where: { $0.activationPolicy == .regular })
        else { return false }
        let pid = app.processIdentifier
        if AXIsProcessTrusted() {
            let axApp = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(axApp, 0.25)
            var value: CFTypeRef?
            if AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &value) == .success {
                for element in (value as? [AXUIElement]) ?? [] {
                    if SkyLightBridge.windowID(of: element) == windowID {
                        AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
                        _ = AXUIElementPerformAction(element, kAXRaiseAction as CFString)
                        break
                    }
                }
            }
        }
        return AppSwitcher.reveal(bundleIdentifier: bundleID, fallbackURL: tile.url, windowID: windowID)
    }
}
