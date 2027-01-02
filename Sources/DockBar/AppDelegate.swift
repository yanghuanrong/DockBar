import AppKit
import ApplicationServices

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem?
    private weak var statusToggleItem: NSMenuItem?
    private let dock = DockBarController()
    private lazy var settingsPanel = SettingsPanelController(dock: dock)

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
            forName: Notification.Name("com.yanghuanrong.dockbar.debug.switch"),
            object: nil,
            queue: .main
        ) { note in
            let bundleID = (note.userInfo?["bundleID"] as? String) ?? "com.apple.finder"
            DebugLog.write("debug.notification bundleID=\(bundleID)")
            _ = AppSwitcher.launch(bundleIdentifier: bundleID, fallbackURL: nil)
        }

        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.yanghuanrong.dockbar.debug.probe-close"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.dock.debugProbeCloseControls()
        }

        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.yanghuanrong.dockbar.debug.simulate-fn-cycle"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.dock.debugSimulateFnCycleAndProbe()
        }

        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.yanghuanrong.dockbar.debug.show-settings"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.showSettings()
        }

        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.yanghuanrong.dockbar.debug.long-press"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.dock.debugSimulateLongPressActions()
        }

        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.yanghuanrong.dockbar.debug.probe-widgets"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.dock.debugProbeWidgets()
        }

        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.yanghuanrong.dockbar.debug.probe-dock"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.dock.debugProbeDock()
        }

        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.yanghuanrong.dockbar.debug.probe-mouse"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.dock.debugProbeMouse()
        }

        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.yanghuanrong.dockbar.debug.simulate-mouse"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.dock.debugSimulateMouse()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        dock.stop()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return false
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.image = NSImage(
                systemSymbolName: "rectangle.bottomthird.inset.filled",
                accessibilityDescription: "DockBar"
            )
            button.image?.isTemplate = true
        }
        // 菜单栏快捷入口：隐藏/显示 Dock、设置、退出
        // （此前为简化被整条移除，导致菜单栏无法隐藏 DockBar；恢复精简菜单）
        let menu = NSMenu()
        let toggle = NSMenuItem(title: "隐藏 Dock", action: #selector(toggleDockFromMenu), keyEquivalent: "h")
        toggle.target = self
        menu.addItem(toggle)
        statusToggleItem = toggle
        let settings = NSMenuItem(title: "设置…", action: #selector(showSettings), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "退出 DockBar", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
        menu.delegate = self
        item.menu = menu
        statusItem = item
    }

    /// 菜单弹出前同步开关文案（设置面板/菜单栏两侧改的都能反映）
    func menuNeedsUpdate(_ menu: NSMenu) {
        statusToggleItem?.title = Settings.enabled ? "隐藏 Dock" : "显示 Dock"
    }

    @objc private func toggleDockFromMenu() {
        let next = !Settings.enabled
        Settings.enabled = next
        dock.setEnabled(next)
        DebugLog.write("menubar.toggleDock enabled=\(next)")
    }

    @objc private func showSettings() {
        DebugLog.write("settingsPanel.show")
        settingsPanel.show()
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
        let bundleID = Bundle.main.bundleIdentifier ?? "com.yanghuanrong.dockbar"
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
        if let other = running.first {
            other.activate(options: [.activateIgnoringOtherApps])
            DistributedNotificationCenter.default().postNotificationName(
                Notification.Name("com.yanghuanrong.dockbar.debug.show-settings"),
                object: nil,
                userInfo: nil,
                deliverImmediately: true
            )
            return false
        }
        return true
    }
}
