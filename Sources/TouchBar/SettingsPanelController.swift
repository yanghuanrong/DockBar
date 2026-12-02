import AppKit

/// 点击状态栏图标后出现的全局设置面板（按页签区分：通用 / 布局 / 额度）。
final class SettingsPanelController: NSObject, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private weak var dock: DockBarController?
    private var window: NSWindow?

    private let enabledButton = NSButton(checkboxWithTitle: "在 Touch Bar 上显示 Dock", target: nil, action: nil)
    private let runningOnlyButton = NSButton(checkboxWithTitle: "只显示正在运行的 App", target: nil, action: nil)
    private let hideFinderButton = NSButton(checkboxWithTitle: "隐藏 Finder", target: nil, action: nil)
    private let showTrashButton = NSButton(checkboxWithTitle: "显示废纸篓", target: nil, action: nil)
    private let showControlStripButton = NSButton(checkboxWithTitle: "显示系统控制条（音量等）", target: nil, action: nil)
    private let showQuotaWidgetsButton = NSButton(checkboxWithTitle: "显示平台额度（Magpie）", target: nil, action: nil)

    private let layoutStrip = TouchBarLayoutStripView()
    private let layoutValueLabel = NSTextField(labelWithString: "")
    private let spacingSlider = NSSlider()
    private let spacingValueLabel = NSTextField(labelWithString: "")
    private let statusLabel = NSTextField(labelWithString: "")

    private let orderScroll = NSScrollView()
    private let orderTable = NSTableView()
    private let moveUpButton = NSButton(title: "上移", target: nil, action: nil)
    private let moveDownButton = NSButton(title: "下移", target: nil, action: nil)
    private var orderEntries: [MagpieQuotaEntry] = []

    private let tabView = NSTabView()

    init(dock: DockBarController) {
        self.dock = dock
        super.init()
    }

    func show() {
        let win = window ?? makeWindow()
        window = win
        reloadFromSettings()
        reloadQuotaOrderList()
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
        win.center()
        DebugLog.write(
            "settingsPanel.visible=\(win.isVisible) title=\(win.title) enabled=\(Settings.enabled) widget=\(Settings.quotaWidgetWidth) dock=\(Settings.dockViewportWidth) spacing=\(Settings.dockIconSpacing) order=\(Settings.quotaOrderKeys.count)"
        )
    }

    private func makeWindow() -> NSWindow {
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 520),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.title = "TouchBar 设置"
        win.isReleasedWhenClosed = false
        win.delegate = self

        let root = NSView(frame: NSRect(x: 0, y: 0, width: 460, height: 520))
        win.contentView = root

        let title = NSTextField(labelWithString: "TouchBar")
        title.font = .systemFont(ofSize: 20, weight: .semibold)
        title.translatesAutoresizingMaskIntoConstraints = false

        let versionLabel = NSTextField(labelWithString: AppVersion.detailLine)
        versionLabel.textColor = .tertiaryLabelColor
        versionLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        versionLabel.translatesAutoresizingMaskIntoConstraints = false

        wireToggles()
        wireLayoutControls()
        configureOrderTable()
        wireOrderButtons()

        tabView.translatesAutoresizingMaskIntoConstraints = false
        tabView.tabViewType = .topTabsBezelBorder
        tabView.addTabViewItem(NSTabViewItem(identifier: "general").then {
            $0.label = "通用"
            $0.view = makeGeneralPage()
        })
        tabView.addTabViewItem(NSTabViewItem(identifier: "layout").then {
            $0.label = "布局"
            $0.view = makeLayoutPage()
        })
        tabView.addTabViewItem(NSTabViewItem(identifier: "quota").then {
            $0.label = "额度"
            $0.view = makeQuotaPage()
        })

        root.addSubview(title)
        root.addSubview(versionLabel)
        root.addSubview(tabView)

        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: root.topAnchor, constant: 18),
            title.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 22),
            versionLabel.centerYAnchor.constraint(equalTo: title.centerYAnchor),
            versionLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -22),
            tabView.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 14),
            tabView.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            tabView.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            tabView.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16)
        ])

        return win
    }

    // MARK: - Pages

    private func makeGeneralPage() -> NSView {
        let permissionsButton = NSButton(title: "检查切换权限…", target: self, action: #selector(checkPermissions))
        permissionsButton.bezelStyle = .rounded
        permissionsButton.translatesAutoresizingMaskIntoConstraints = false

        let quitButton = NSButton(title: "退出 TouchBar", target: self, action: #selector(quitApp))
        quitButton.bezelStyle = .rounded
        quitButton.translatesAutoresizingMaskIntoConstraints = false

        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.maximumNumberOfLines = 3
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView(views: [
            sectionLabel("Dock 显示"),
            enabledButton,
            runningOnlyButton,
            hideFinderButton,
            showTrashButton,
            showControlStripButton,
            separator(),
            sectionLabel("系统"),
            statusLabel,
            permissionsButton,
            quitButton
        ])
        return paddedPage(stack, extra: [
            permissionsButton.widthAnchor.constraint(equalToConstant: 140),
            quitButton.widthAnchor.constraint(equalToConstant: 140)
        ])
    }

    private func makeLayoutPage() -> NSView {
        let hint = NSTextField(labelWithString: "拖动分隔条只改额度宽度；Dock 自动吃满到 Control Strip")
        hint.textColor = .secondaryLabelColor
        hint.font = .systemFont(ofSize: 11)
        hint.translatesAutoresizingMaskIntoConstraints = false

        let spacingTitle = sectionLabel("图标间距")
        layoutValueLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        layoutValueLabel.textColor = .secondaryLabelColor
        layoutValueLabel.translatesAutoresizingMaskIntoConstraints = false
        spacingValueLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        spacingValueLabel.textColor = .secondaryLabelColor
        spacingValueLabel.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView(views: [
            sectionLabel("Touch Bar 分区"),
            hint,
            layoutStrip,
            layoutValueLabel,
            separator(),
            spacingTitle,
            row(spacingSlider, spacingValueLabel)
        ])
        return paddedPage(stack, extra: [
            layoutStrip.heightAnchor.constraint(equalToConstant: 44),
            spacingSlider.widthAnchor.constraint(greaterThanOrEqualToConstant: 220)
        ])
    }

    private func makeQuotaPage() -> NSView {
        let hint = NSTextField(labelWithString: "选中平台后点上移/下移；顺序会记住，新平台出现在末尾")
        hint.textColor = .secondaryLabelColor
        hint.font = .systemFont(ofSize: 11)
        hint.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView(views: [
            sectionLabel("显示"),
            showQuotaWidgetsButton,
            separator(),
            sectionLabel("平台顺序"),
            hint,
            orderScroll,
            row(moveUpButton, moveDownButton)
        ])
        return paddedPage(stack, extra: [
            orderScroll.heightAnchor.constraint(equalToConstant: 220)
        ])
    }

    private func paddedPage(_ stack: NSStackView, extra: [NSLayoutConstraint] = []) -> NSView {
        let page = NSView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        page.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: page.topAnchor, constant: 16),
            stack.leadingAnchor.constraint(equalTo: page.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: page.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: page.bottomAnchor, constant: -16),
            stack.widthAnchor.constraint(equalTo: page.widthAnchor, constant: -32)
        ] + extra)
        return page
    }

    private func sectionLabel(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }

    // MARK: - Wiring

    private func wireToggles() {
        for button in [
            enabledButton, runningOnlyButton, hideFinderButton, showTrashButton, showControlStripButton,
            showQuotaWidgetsButton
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
        showQuotaWidgetsButton.tag = 6
    }

    private func wireLayoutControls() {
        layoutStrip.translatesAutoresizingMaskIntoConstraints = false
        layoutStrip.onWidgetWidthChanged = { [weak self] widget in
            self?.applyWidgetWidth(widget, present: false)
        }
        layoutStrip.onWidgetWidthCommitted = { [weak self] widget in
            self?.applyWidgetWidth(widget, present: true)
        }

        spacingSlider.minValue = Double(Settings.dockIconSpacingRange.lowerBound)
        spacingSlider.maxValue = Double(Settings.dockIconSpacingRange.upperBound)
        spacingSlider.isContinuous = true
        spacingSlider.target = self
        spacingSlider.action = #selector(spacingSliderChanged(_:))
        spacingSlider.translatesAutoresizingMaskIntoConstraints = false
    }

    private func wireOrderButtons() {
        moveUpButton.bezelStyle = .rounded
        moveUpButton.target = self
        moveUpButton.action = #selector(moveQuotaUp)
        moveUpButton.translatesAutoresizingMaskIntoConstraints = false
        moveDownButton.bezelStyle = .rounded
        moveDownButton.target = self
        moveDownButton.action = #selector(moveQuotaDown)
        moveDownButton.translatesAutoresizingMaskIntoConstraints = false
    }

    private func configureOrderTable() {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("quota"))
        column.title = "平台"
        column.width = 360
        orderTable.addTableColumn(column)
        orderTable.headerView = nil
        orderTable.allowsEmptySelection = false
        orderTable.allowsMultipleSelection = false
        orderTable.rowHeight = 24
        orderTable.dataSource = self
        orderTable.delegate = self
        orderTable.translatesAutoresizingMaskIntoConstraints = false

        orderScroll.documentView = orderTable
        orderScroll.hasVerticalScroller = true
        orderScroll.hasHorizontalScroller = false
        orderScroll.autohidesScrollers = true
        orderScroll.borderType = .bezelBorder
        orderScroll.translatesAutoresizingMaskIntoConstraints = false
    }

    private func reloadFromSettings() {
        let available = TouchBarBridge.isAvailable
        enabledButton.isEnabled = available
        enabledButton.state = available && Settings.enabled ? .on : .off
        enabledButton.title = available
            ? "在 Touch Bar 上显示 Dock"
            : "当前系统不支持 Touch Bar 接口"

        runningOnlyButton.state = Settings.showPinned ? .off : .on
        hideFinderButton.state = Settings.hideFinder ? .on : .off
        showTrashButton.state = Settings.showTrash ? .on : .off
        showControlStripButton.state = Settings.showControlStrip ? .on : .off
        showQuotaWidgetsButton.state = Settings.showQuotaWidgets ? .on : .off

        layoutStrip.setWidgetWidth(CGFloat(Settings.quotaWidgetWidth))
        spacingSlider.doubleValue = Double(Settings.dockIconSpacing)
        refreshValueLabels()

        statusLabel.stringValue = "触控栏模式：\(TouchBarSetup.modeDescription)\n\(AppVersion.detailLine)"
    }

    private func refreshValueLabels() {
        layoutValueLabel.stringValue =
            "额度 \(Settings.quotaWidgetWidth)pt · Dock \(Settings.dockViewportWidth)pt（总宽 \(Settings.touchBarContentWidth)）"
        spacingValueLabel.stringValue = "\(Settings.dockIconSpacing)pt"
        layoutStrip.setWidgetWidth(CGFloat(Settings.quotaWidgetWidth))
    }

    private func applyWidgetWidth(_ widget: CGFloat, present: Bool) {
        Settings.quotaWidgetWidth = Int(widget.rounded())
        refreshValueLabels()
        dock?.applyWidthsFromSettings(present: present)
    }

    @objc private func spacingSliderChanged(_ sender: NSSlider) {
        Settings.dockIconSpacing = Int(sender.doubleValue.rounded())
        refreshValueLabels()
        dock?.applyIconSpacingFromSettings()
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
        case 6:
            Settings.showQuotaWidgets = sender.state == .on
            dock?.reloadWidgets()
        default:
            break
        }
        reloadFromSettings()
    }

    private func reloadQuotaOrderList() {
        MagpieQuotaStore.shared.refresh(force: true) { [weak self] entries in
            guard let self else { return }
            if Settings.quotaOrderKeys.isEmpty, !entries.isEmpty {
                Settings.quotaOrderKeys = entries.map(\.key)
            } else if !entries.isEmpty {
                Settings.quotaOrderKeys = Settings.orderedQuotaEntries(entries).map(\.key)
            }
            self.orderEntries = Settings.orderedQuotaEntries(entries)
            self.orderTable.reloadData()
            if self.orderTable.numberOfRows > 0, self.orderTable.selectedRow < 0 {
                self.orderTable.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            }
        }
    }

    private func persistOrderAndRefreshTouchBar() {
        Settings.quotaOrderKeys = orderEntries.map(\.key)
        orderTable.reloadData()
        dock?.reloadWidgets()
        DebugLog.write("quotaOrder keys=\(Settings.quotaOrderKeys.joined(separator: "|"))")
    }

    @objc private func moveQuotaUp() {
        let row = orderTable.selectedRow
        guard row > 0, row < orderEntries.count else { return }
        orderEntries.swapAt(row, row - 1)
        persistOrderAndRefreshTouchBar()
        orderTable.selectRowIndexes(IndexSet(integer: row - 1), byExtendingSelection: false)
    }

    @objc private func moveQuotaDown() {
        let row = orderTable.selectedRow
        guard row >= 0, row < orderEntries.count - 1 else { return }
        orderEntries.swapAt(row, row + 1)
        persistOrderAndRefreshTouchBar()
        orderTable.selectRowIndexes(IndexSet(integer: row + 1), byExtendingSelection: false)
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        orderEntries.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row >= 0, row < orderEntries.count else { return nil }
        let entry = orderEntries[row]
        let id = NSUserInterfaceItemIdentifier("quotaCell")
        let cell = (tableView.makeView(withIdentifier: id, owner: self) as? NSTableCellView) ?? {
            let view = NSTableCellView()
            view.identifier = id
            let field = NSTextField(labelWithString: "")
            field.translatesAutoresizingMaskIntoConstraints = false
            field.lineBreakMode = .byTruncatingTail
            view.addSubview(field)
            view.textField = field
            NSLayoutConstraint.activate([
                field.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 4),
                field.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -4),
                field.centerYAnchor.constraint(equalTo: view.centerYAnchor)
            ])
            return view
        }()
        let plan = entry.plan.isEmpty ? "" : " · \(entry.plan)"
        let user = entry.user.isEmpty ? "" : " (\(entry.user))"
        cell.textField?.stringValue = "\(entry.displayName)\(plan)\(user)"
        return cell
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
        box.widthAnchor.constraint(equalToConstant: 396).isActive = true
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

// MARK: - Helpers

private extension NSTabViewItem {
    func then(_ block: (NSTabViewItem) -> Void) -> NSTabViewItem {
        block(self)
        return self
    }
}

// MARK: - Layout strip

/// 可视化 Touch Bar 分区：总宽固定为可自定义区域；拖分隔条只改额度宽，Dock 吃剩余。
private final class TouchBarLayoutStripView: NSView {
    var onWidgetWidthChanged: ((CGFloat) -> Void)?
    var onWidgetWidthCommitted: ((CGFloat) -> Void)?

    private var widgetWidth: CGFloat = 220
    private var dragging = false
    private let handleWidth: CGFloat = 8

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    private var contentWidth: CGFloat { CGFloat(Settings.touchBarContentWidth) }

    func setWidgetWidth(_ width: CGFloat) {
        widgetWidth = width
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let bounds = self.bounds.insetBy(dx: 0, dy: 4)
        let total = max(contentWidth, 1)
        let widgetShare = bounds.width * (widgetWidth / total)
        let handleX = min(max(widgetShare - handleWidth / 2, 0), bounds.width - handleWidth)

        let widgetRect = NSRect(x: bounds.minX, y: bounds.minY, width: max(0, handleX), height: bounds.height)
        let dockRect = NSRect(
            x: handleX + handleWidth,
            y: bounds.minY,
            width: max(0, bounds.maxX - handleX - handleWidth),
            height: bounds.height
        )
        let handleRect = NSRect(x: handleX, y: bounds.minY, width: handleWidth, height: bounds.height)

        NSColor.systemBlue.withAlphaComponent(0.22).setFill()
        widgetRect.fill()
        NSColor.systemGray.withAlphaComponent(0.20).setFill()
        dockRect.fill()

        NSColor.white.withAlphaComponent(0.55).setFill()
        handleRect.fill()

        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.labelColor.withAlphaComponent(0.85)
        ]
        ("额度" as NSString).draw(
            at: NSPoint(x: widgetRect.minX + 8, y: widgetRect.midY - 7),
            withAttributes: attrs
        )
        ("Dock（顶满）" as NSString).draw(
            at: NSPoint(x: dockRect.minX + 8, y: dockRect.midY - 7),
            withAttributes: attrs
        )

        let path = NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8)
        NSColor.separatorColor.setStroke()
        path.lineWidth = 1
        path.stroke()
    }

    override func mouseDown(with event: NSEvent) {
        dragging = true
        update(from: event, commit: false)
    }

    override func mouseDragged(with event: NSEvent) {
        guard dragging else { return }
        update(from: event, commit: false)
    }

    override func mouseUp(with event: NSEvent) {
        guard dragging else { return }
        dragging = false
        update(from: event, commit: true)
    }

    private func update(from event: NSEvent, commit: Bool) {
        let point = convert(event.locationInWindow, from: nil)
        let total = max(contentWidth, 1)
        let minWidget = CGFloat(Settings.quotaWidgetWidthRange.lowerBound)
        let maxWidget = CGFloat(min(
            Settings.quotaWidgetWidthRange.upperBound,
            Settings.touchBarContentWidth - Settings.dockMinWidth
        ))

        var nextWidget = total * (point.x / max(bounds.width, 1))
        nextWidget = min(max(nextWidget, minWidget), maxWidget)

        widgetWidth = nextWidget
        needsDisplay = true
        if commit {
            onWidgetWidthCommitted?(widgetWidth)
        } else {
            onWidgetWidthChanged?(widgetWidth)
        }
    }
}
