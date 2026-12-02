import AppKit

/// 点击状态栏图标后出现的全局设置面板。
final class SettingsPanelController: NSObject, NSWindowDelegate {
    private weak var dock: DockBarController?
    private var window: NSWindow?

    private let enabledButton = NSButton(checkboxWithTitle: "在 Touch Bar 上显示 Dock", target: nil, action: nil)
    private let runningOnlyButton = NSButton(checkboxWithTitle: "只显示正在运行的 App", target: nil, action: nil)
    private let hideFinderButton = NSButton(checkboxWithTitle: "隐藏 Finder", target: nil, action: nil)
    private let showTrashButton = NSButton(checkboxWithTitle: "显示废纸篓", target: nil, action: nil)
    private let showControlStripButton = NSButton(checkboxWithTitle: "显示系统控制条（音量等）", target: nil, action: nil)
    private let maxVisiblePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let statusLabel = NSTextField(labelWithString: "")

    init(dock: DockBarController) {
        self.dock = dock
        super.init()
    }

    func show() {
        let win = window ?? makeWindow()
        window = win
        reloadFromSettings()
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
        win.center()
        DebugLog.write(
            "settingsPanel.visible=\(win.isVisible) title=\(win.title) enabled=\(Settings.enabled) maxVisible=\(Settings.maxVisibleApps)"
        )
    }

    private func makeWindow() -> NSWindow {
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 460),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.title = "TouchBar 设置"
        win.isReleasedWhenClosed = false
        win.delegate = self

        let root = NSView(frame: NSRect(x: 0, y: 0, width: 420, height: 460))
        win.contentView = root

        let title = NSTextField(labelWithString: "TouchBar")
        title.font = .systemFont(ofSize: 20, weight: .semibold)
        title.translatesAutoresizingMaskIntoConstraints = false

        let subtitle = NSTextField(labelWithString: "全局设置")
        subtitle.textColor = .secondaryLabelColor
        subtitle.font = .systemFont(ofSize: 12)
        subtitle.translatesAutoresizingMaskIntoConstraints = false

        let versionLabel = NSTextField(labelWithString: AppVersion.detailLine)
        versionLabel.textColor = .tertiaryLabelColor
        versionLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        versionLabel.translatesAutoresizingMaskIntoConstraints = false

        for button in [
            enabledButton, runningOnlyButton, hideFinderButton, showTrashButton, showControlStripButton
        ] {
            button.target = self
            button.action = #selector(toggleChanged(_:))
            button.translatesAutoresizingMaskIntoConstraints = false
        }
        enabledButton.tag = 1
        runningOnlyButton.tag = 2
        hideFinderButton.tag = 3
        showTrashButton.tag = 4
        showControlStripButton.tag = 5

        let visibleLabel = NSTextField(labelWithString: "可见 App 数量")
        visibleLabel.translatesAutoresizingMaskIntoConstraints = false

        maxVisiblePopup.removeAllItems()
        for count in Settings.maxVisibleAppsOptions {
            maxVisiblePopup.addItem(withTitle: "\(count) 个")
            maxVisiblePopup.lastItem?.tag = count
        }
        maxVisiblePopup.target = self
        maxVisiblePopup.action = #selector(maxVisibleChanged(_:))
        maxVisiblePopup.translatesAutoresizingMaskIntoConstraints = false

        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.maximumNumberOfLines = 3
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        let permissionsButton = NSButton(title: "检查切换权限…", target: self, action: #selector(checkPermissions))
        permissionsButton.bezelStyle = .rounded
        permissionsButton.translatesAutoresizingMaskIntoConstraints = false

        let quitButton = NSButton(title: "退出 TouchBar", target: self, action: #selector(quitApp))
        quitButton.bezelStyle = .rounded
        quitButton.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView(views: [
            title,
            subtitle,
            versionLabel,
            separator(),
            enabledButton,
            runningOnlyButton,
            hideFinderButton,
            showTrashButton,
            showControlStripButton,
            row(visibleLabel, maxVisiblePopup),
            separator(),
            statusLabel,
            permissionsButton,
            quitButton
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: 20),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 22),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -22),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: root.bottomAnchor, constant: -20),
            maxVisiblePopup.widthAnchor.constraint(greaterThanOrEqualToConstant: 96),
            permissionsButton.widthAnchor.constraint(equalToConstant: 140),
            quitButton.widthAnchor.constraint(equalToConstant: 140)
        ])

        return win
    }

    private func reloadFromSettings() {
        let available = TouchBarBridge.isAvailable
        enabledButton.isEnabled = available
        enabledButton.state = available && Settings.enabled ? .on : .off
        enabledButton.title = available
            ? "在 Touch Bar 上显示 Dock"
            : "当前系统不支持 Touch Bar 接口"

        // showPinned=true 表示显示固定；勾选「只显示正在运行」时为 false
        runningOnlyButton.state = Settings.showPinned ? .off : .on
        hideFinderButton.state = Settings.hideFinder ? .on : .off
        showTrashButton.state = Settings.showTrash ? .on : .off
        showControlStripButton.state = Settings.showControlStrip ? .on : .off

        if let index = maxVisiblePopup.itemArray.firstIndex(where: { $0.tag == Settings.maxVisibleApps }) {
            maxVisiblePopup.selectItem(at: index)
        }

        statusLabel.stringValue = "触控栏模式：\(TouchBarSetup.modeDescription)\n\(AppVersion.detailLine)"
    }

    @objc private func toggleChanged(_ sender: NSButton) {
        switch sender.tag {
        case 1:
            Settings.enabled = sender.state == .on
            dock?.setEnabled(Settings.enabled)
        case 2:
            Settings.showPinned = sender.state != .on
            dock?.reloadFromSettings()
        case 3:
            Settings.hideFinder = sender.state == .on
            dock?.reloadFromSettings()
        case 4:
            Settings.showTrash = sender.state == .on
            dock?.reloadFromSettings()
        case 5:
            Settings.showControlStrip = sender.state == .on
            dock?.reloadLayout()
        default:
            break
        }
        reloadFromSettings()
    }

    @objc private func maxVisibleChanged(_ sender: NSPopUpButton) {
        guard let selected = sender.selectedItem else { return }
        Settings.maxVisibleApps = selected.tag
        dock?.reloadFromSettings()
    }

    @objc private func checkPermissions() {
        AppSwitcher.promptAccessibilityIfNeeded()
        let status = AppSwitcher.permissionStatus()
        DebugLog.write("permissions ax=\(status.ax) automation=\(status.automation) detail=\(status.detail)")

        let sky = SkyLightBridge.isAvailable
        let alert = NSAlert()
        if status.automation && sky && status.ax {
            alert.messageText = "权限状态"
            alert.informativeText = """
            自动化(System Events): 已开启
            跨桌面接口(SkyLight): 可用
            辅助功能: 已开启

            可以切换 App，也能从托盘恢复最小化窗口。
            """
        } else {
            alert.messageText = "权限不完整"
            alert.informativeText = """
            自动化: \(status.automation ? "已开启" : "未开启")
            跨桌面接口: \(sky ? "可用" : "不可用")
            辅助功能: \(status.ax ? "已开启" : "未开启") ← 恢复最小化窗口必需

            请到 系统设置 → 隐私与安全性：
            1. 自动化：勾选 TouchBar →「系统事件」
            2. 辅助功能：勾选 /Applications/TouchBar.app

            注意：开发期每次重新 codesign 后，辅助功能可能要重新勾选一次。
            """
            openPrivacySettings()
        }
        alert.alertStyle = .informational
        alert.addButton(withTitle: "好")
        if let window {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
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

    private func separator() -> NSBox {
        let box = NSBox()
        box.boxType = .separator
        box.translatesAutoresizingMaskIntoConstraints = false
        box.widthAnchor.constraint(equalToConstant: 376).isActive = true
        return box
    }

    private func row(_ left: NSView, _ right: NSView) -> NSView {
        let row = NSStackView(views: [left, right])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 12
        row.translatesAutoresizingMaskIntoConstraints = false
        return row
    }
}
