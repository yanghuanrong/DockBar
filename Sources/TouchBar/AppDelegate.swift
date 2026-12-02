import AppKit
import ApplicationServices

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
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
            forName: Notification.Name("com.yanghuanrong.touchbar.debug.switch"),
            object: nil,
            queue: .main
        ) { note in
            let bundleID = (note.userInfo?["bundleID"] as? String) ?? "com.apple.finder"
            DebugLog.write("debug.notification bundleID=\(bundleID)")
            _ = AppSwitcher.launch(bundleIdentifier: bundleID, fallbackURL: nil)
        }

        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.yanghuanrong.touchbar.debug.probe-close"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.dock.debugProbeCloseControls()
        }

        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.yanghuanrong.touchbar.debug.simulate-fn-cycle"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.dock.debugSimulateFnCycleAndProbe()
        }

        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.yanghuanrong.touchbar.debug.show-settings"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.showSettings()
        }

        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.yanghuanrong.touchbar.debug.long-press"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.dock.debugSimulateLongPressActions()
        }

        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.yanghuanrong.touchbar.debug.probe-widgets"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.dock.debugProbeWidgets()
        }

        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.yanghuanrong.touchbar.debug.probe-dock"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.dock.debugProbeDock()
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
                accessibilityDescription: "TouchBar"
            )
            button.image?.isTemplate = true
            button.target = self
            button.action = #selector(showSettings)
        }
        // 不再挂菜单；点击直接打开设置面板
        item.menu = nil
        statusItem = item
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
        let bundleID = Bundle.main.bundleIdentifier ?? "com.yanghuanrong.touchbar"
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
        if let other = running.first {
            other.activate(options: [.activateIgnoringOtherApps])
            DistributedNotificationCenter.default().postNotificationName(
                Notification.Name("com.yanghuanrong.touchbar.debug.show-settings"),
                object: nil,
                userInfo: nil,
                deliverImmediately: true
            )
            return false
        }
        return true
    }
}
