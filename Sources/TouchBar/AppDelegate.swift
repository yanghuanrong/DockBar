import AppKit
import ApplicationServices

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem?
    private let dock = DockBarController()

    private lazy var enabledItem = NSMenuItem(
        title: "在 Touch Bar 上显示 Dock",
        action: #selector(toggleEnabled),
        keyEquivalent: ""
    )
    private lazy var pinnedItem = NSMenuItem(
        title: "只显示正在运行的 App",
        action: #selector(togglePinned),
        keyEquivalent: ""
    )
    private lazy var hideFinderItem = NSMenuItem(
        title: "隐藏 Finder",
        action: #selector(toggleHideFinder),
        keyEquivalent: ""
    )
    private lazy var showTrashItem = NSMenuItem(
        title: "显示废纸篓",
        action: #selector(toggleShowTrash),
        keyEquivalent: ""
    )
    private lazy var showControlStripItem = NSMenuItem(
        title: "显示系统控制条",
        action: #selector(toggleShowControlStrip),
        keyEquivalent: ""
    )
    private lazy var permissionsItem = NSMenuItem(
        title: "检查切换权限…",
        action: #selector(checkPermissions),
        keyEquivalent: ""
    )
    private lazy var testFinderItem = NSMenuItem(
        title: "测试：切换到 Finder",
        action: #selector(testSwitchFinder),
        keyEquivalent: ""
    )
    private lazy var quitItem = NSMenuItem(
        title: "退出 TouchBar",
        action: #selector(NSApplication.terminate(_:)),
        keyEquivalent: "q"
    )

    func applicationDidFinishLaunching(_ notification: Notification) {
        if !ensureSingleInstance() {
            NSApp.terminate(nil)
            return
        }

        Settings.registerDefaults()
        setupStatusItem()

        if !TouchBarBridge.isAvailable {
            showAlert(
                title: "无法使用 Touch Bar 接口",
                message: "当前系统找不到 Touch Bar 私有接口，Dock 无法显示。请确认本机带有 Touch Bar。"
            )
        } else if TouchBarSetup.modeHidesDock {
            showAlert(
                title: "系统触控栏模式会挡住 Dock",
                message: "当前设置为「\(TouchBarSetup.modeDescription)」。\n请到 系统设置 → 键盘 → 触控栏显示，改为「App 控制」或「展开的控制条」，然后重新打开本应用。"
            )
        }

        dock.start()
        AppSwitcher.ensurePermissions()

        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.yanghuanrong.touchbar.debug.switch"),
            object: nil,
            queue: .main
        ) { note in
            let bundleID = (note.userInfo?["bundleID"] as? String) ?? "com.apple.finder"
            DebugLog.write("debug.notification bundleID=\(bundleID)")
            _ = AppSwitcher.launch(bundleIdentifier: bundleID, fallbackURL: nil)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        dock.stop()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        statusItem?.button?.performClick(nil)
        return false
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.image = NSImage(
                systemSymbolName: "rectangle.bottomthird.inset.filled",
                accessibilityDescription: "TouchBar"
            )
            button.image?.isTemplate = true
        }

        let menu = NSMenu()
        menu.delegate = self
        menu.addItem(enabledItem)
        menu.addItem(NSMenuItem.separator())
        menu.addItem(pinnedItem)
        menu.addItem(hideFinderItem)
        menu.addItem(showTrashItem)
        menu.addItem(showControlStripItem)
        menu.addItem(NSMenuItem.separator())
        menu.addItem(permissionsItem)
        menu.addItem(testFinderItem)
        menu.addItem(NSMenuItem.separator())
        menu.addItem(quitItem)
        item.menu = menu
        statusItem = item
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let available = TouchBarBridge.isAvailable
        enabledItem.isEnabled = available
        enabledItem.state = available && Settings.enabled ? .on : .off
        enabledItem.title = available
            ? "在 Touch Bar 上显示 Dock"
            : "当前系统不支持 Touch Bar 接口"

        pinnedItem.state = Settings.showPinned ? .off : .on
        hideFinderItem.state = Settings.hideFinder ? .on : .off
        showTrashItem.state = Settings.showTrash ? .on : .off
        showControlStripItem.state = Settings.showControlStrip ? .on : .off
    }

    @objc private func toggleEnabled() {
        Settings.enabled.toggle()
        dock.setEnabled(Settings.enabled)
    }

    @objc private func togglePinned() {
        Settings.showPinned.toggle()
        dock.reloadFromSettings()
    }

    @objc private func toggleHideFinder() {
        Settings.hideFinder.toggle()
        dock.reloadFromSettings()
    }

    @objc private func toggleShowTrash() {
        Settings.showTrash.toggle()
        dock.reloadFromSettings()
    }

    @objc private func toggleShowControlStrip() {
        Settings.showControlStrip.toggle()
        dock.reloadLayout()
    }

    @objc private func testSwitchFinder() {
        dock.debugSwitchToFinder()
    }

    @objc private func checkPermissions() {
        AppSwitcher.promptAccessibilityIfNeeded()
        let status = AppSwitcher.permissionStatus()
        DebugLog.write("permissions ax=\(status.ax) automation=\(status.automation) detail=\(status.detail)")

        let sky = SkyLightBridge.isAvailable
        if status.automation && sky && status.ax {
            showAlert(
                title: "权限状态",
                message: """
                自动化(System Events): 已开启
                跨桌面接口(SkyLight): 可用
                辅助功能: 已开启

                可以切换 App，也能从托盘恢复最小化窗口。
                """
            )
        } else {
            showAlert(
                title: "权限不完整",
                message: """
                自动化: \(status.automation ? "已开启" : "未开启")
                跨桌面接口: \(sky ? "可用" : "不可用")
                辅助功能: \(status.ax ? "已开启" : "未开启") ← 恢复最小化窗口必需

                请到 系统设置 → 隐私与安全性：
                1. 自动化：勾选 TouchBar →「系统事件」
                2. 辅助功能：勾选 /Applications/TouchBar.app

                注意：开发期每次重新 codesign 后，辅助功能可能要重新勾选一次。
                """
            )
            openPrivacySettings()
        }
    }

    private func openPrivacySettings() {
        let urls = [
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility",
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation"
        ]
        for raw in urls {
            if let url = URL(string: raw) {
                NSWorkspace.shared.open(url)
            }
        }
    }

    private func showAlert(title: String, message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .informational
        alert.addButton(withTitle: "好")
        alert.runModal()
    }

    private func ensureSingleInstance() -> Bool {
        let bundleID = Bundle.main.bundleIdentifier ?? "com.yanghuanrong.touchbar"
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
        if let other = running.first {
            other.activate(options: [.activateIgnoringOtherApps])
            return false
        }
        return true
    }
}
