import AppKit

/// 运行时接入 macOS 26+ 系统玻璃材质（Liquid Glass）。
/// 项目 SDK（15.x）低于玻璃 API 门控版本，编译期无 NSGlassEffectView，
/// 直接写死旧材质会让面板在 macOS 26/27 上不是系统玻璃样式；
/// 这里按类名动态创建 + KVC 设置 contentView（实测 glass 会自动把 contentView 撳满自身）。
/// 旧系统无此类时回退窗口背景毛玻璃，样式退化为旧版但不破版。
private enum GlassSurface {
    static var available: Bool { NSClassFromString("NSGlassEffectView") != nil }

    /// 整窗玻璃底：content 装入后自动填满宿主。
    static func host(content: NSView) -> NSView {
        if let glassType = NSClassFromString("NSGlassEffectView") as? NSView.Type {
            let glass = glassType.init()
            glass.translatesAutoresizingMaskIntoConstraints = false
            glass.setValue(content, forKey: "contentView")
            return glass
        }
        let effect = NSVisualEffectView()
        effect.material = .windowBackground
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.translatesAutoresizingMaskIntoConstraints = false
        effect.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: effect.topAnchor),
            content.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: effect.trailingAnchor)
        ])
        return effect
    }
}

/// DockBar 设置面板：macOS 系统 Settings 侧边栏风（v2 精修）。
/// 无内容区大标题（页面身份 = 侧边栏选中态）、侧边栏悬停态、
/// 行高 36、分隔线内缩对齐文字、版本/状态收进侧边栏底部、退出为弱化红字行。
/// 业务逻辑与旧版一致。
final class SettingsPanelController: NSObject, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private weak var dock: DockBarController?
    private var window: NSWindow?
    private var navRows: [NavRowView] = []
    private let accent = NSColor.controlAccentColor

    // MARK: 开关（NSSwitch：state == .on 语义与原 checkbox 一致）
    private let enabledSwitch = NSSwitch()
    private let runningOnlySwitch = NSSwitch()
    private let hideFinderSwitch = NSSwitch()
    private let showTrashSwitch = NSSwitch()
    private let showControlStripSwitch = NSSwitch()
    private let showQuotaSwitch = NSSwitch()
    /// 额度页上的同名开关：NSSwitch 不能同时挂在两个父视图（会“被偷走”）,
    /// 两页各一个实例，toggleChanged → reloadFromSettings 统一回填状态。
    private let quotaPageSwitch = NSSwitch()
    private let showNowPlayingSwitch = NSSwitch()
    private let mouseSupportSwitch = NSSwitch()
    private let showTrackingAreaSwitch = NSSwitch()

    private let layoutStrip = TouchBarLayoutStripView()
    private let layoutValueLabel = NSTextField(labelWithString: "")
    private let spacingSlider = NSSlider()
    private let spacingValueLabel = NSTextField(labelWithString: "")
    private let statusFooterLabel = NSTextField(labelWithString: "")
    private let versionFooterLabel = NSTextField(labelWithString: "")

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
            "settingsPanel.visible=\(win.isVisible) enabled=\(Settings.enabled) widget=\(Settings.quotaWidgetWidth) dock=\(Settings.dockViewportWidth) spacing=\(Settings.dockIconSpacing) order=\(Settings.quotaOrderKeys.count)"
        )
    }

    // MARK: - 窗口骨架

    private func makeWindow() -> NSWindow {
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 660, height: 540),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        win.title = "DockBar 设置"
        win.titlebarAppearsTransparent = true
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.minSize = NSSize(width: 620, height: 400)

        let root = NSView()
        root.translatesAutoresizingMaskIntoConstraints = false
        // 整窗 Liquid Glass 底（SDK 旧时回退毛玻璃材质）；root 变为玻璃的 contentView
        let backdrop = GlassSurface.host(content: root)

        // 侧边栏（透明浮层：整窗玻璃底下导航行直接浮在玻璃上，对齐 System Settings；
        // 旧系统回退时为无背景普通视图，不破版）
        let sidebar = NSView()
        sidebar.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(sidebar)

        let appTitle = NSTextField(labelWithString: "DockBar")
        appTitle.font = .systemFont(ofSize: 14, weight: .semibold)
        appTitle.translatesAutoresizingMaskIntoConstraints = false
        sidebar.addSubview(appTitle)

        let navs: [(String, String)] = [("通用", "gearshape"), ("布局", "slider.horizontal.3"), ("额度", "gauge")]
        for (i, nav) in navs.enumerated() {
            let row = makeNavRow(title: nav.0, icon: nav.1, index: i)
            row.translatesAutoresizingMaskIntoConstraints = false
            sidebar.addSubview(row)
            navRows.append(row)
            NSLayoutConstraint.activate([
                row.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 10),
                row.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: -10),
                row.topAnchor.constraint(equalTo: sidebar.topAnchor, constant: 82 + CGFloat(i) * 38),
                row.heightAnchor.constraint(equalToConstant: 30)
            ])
        }

        // 侧边栏底部 footer：状态 + 版本（成熟产品惯例位置）
        let footerSeparator = AppearanceAwareLine()
        footerSeparator.wantsLayer = true
        footerSeparator.translatesAutoresizingMaskIntoConstraints = false
        sidebar.addSubview(footerSeparator)

        statusFooterLabel.font = .systemFont(ofSize: 10)
        statusFooterLabel.textColor = .secondaryLabelColor
        statusFooterLabel.lineBreakMode = .byTruncatingTail
        statusFooterLabel.translatesAutoresizingMaskIntoConstraints = false
        sidebar.addSubview(statusFooterLabel)

        versionFooterLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        versionFooterLabel.textColor = .secondaryLabelColor
        versionFooterLabel.translatesAutoresizingMaskIntoConstraints = false
        sidebar.addSubview(versionFooterLabel)

        // 内容区（无大标题，页面身份 = 侧边栏选中态）
        tabView.tabViewType = .noTabsNoBorder
        tabView.translatesAutoresizingMaskIntoConstraints = false
        tabView.addTabViewItem(makeTab(id: "general", label: "通用", page: makeGeneralPage()))
        tabView.addTabViewItem(makeTab(id: "layout", label: "布局", page: makeLayoutPage()))
        tabView.addTabViewItem(makeTab(id: "quota", label: "额度", page: makeQuotaPage()))
        root.addSubview(tabView)

        NSLayoutConstraint.activate([
            sidebar.topAnchor.constraint(equalTo: root.topAnchor),
            sidebar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            sidebar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            sidebar.widthAnchor.constraint(equalToConstant: 176),

            appTitle.topAnchor.constraint(equalTo: sidebar.topAnchor, constant: 46),
            appTitle.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 16),

            footerSeparator.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 12),
            footerSeparator.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: -12),
            footerSeparator.bottomAnchor.constraint(equalTo: sidebar.bottomAnchor, constant: -46),
            footerSeparator.heightAnchor.constraint(equalToConstant: 1),

            statusFooterLabel.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 16),
            statusFooterLabel.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: -12),
            statusFooterLabel.bottomAnchor.constraint(equalTo: sidebar.bottomAnchor, constant: -30),

            versionFooterLabel.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 16),
            versionFooterLabel.bottomAnchor.constraint(equalTo: sidebar.bottomAnchor, constant: -12),

            tabView.topAnchor.constraint(equalTo: root.topAnchor, constant: 40),
            tabView.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: 24),
            tabView.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -24),
            tabView.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14)
        ])

        win.contentView = backdrop

        wireToggles()
        wireLayoutControls()
        configureOrderTable()
        wireOrderButtons()
        selectNav(0)
        return win
    }

    private func makeTab(id: String, label: String, page: NSView) -> NSTabViewItem {
        let item = NSTabViewItem(identifier: id)
        item.label = label
        item.view = page
        return item
    }

    // MARK: - 侧边栏导航（含悬停态）

    private final class NavRowView: NSView {
        var onSelect: (() -> Void)?
        var rowIndex: Int = -1
        private var isSelectedRow = false
        private var isHovered = false
        private var accentColor: NSColor = .controlAccentColor
        private var tracking: NSTrackingArea?
        let iconView = NSImageView()
        let titleLabel = NSTextField(labelWithString: "")

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            layer?.cornerRadius = 7
            translatesAutoresizingMaskIntoConstraints = false
            iconView.translatesAutoresizingMaskIntoConstraints = false
            titleLabel.font = .systemFont(ofSize: 13, weight: .medium)
            titleLabel.translatesAutoresizingMaskIntoConstraints = false
            addSubview(iconView)
            addSubview(titleLabel)
            NSLayoutConstraint.activate([
                iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
                iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
                titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 8),
                titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor)
            ])
            let click = NSClickGestureRecognizer(target: self, action: #selector(clicked))
            addGestureRecognizer(click)
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if tracking == nil {
                tracking = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self)
                addTrackingArea(tracking!)
            }
        }

        override func mouseEntered(with event: NSEvent) {
            isHovered = true
            applyBackground()
        }

        override func mouseExited(with event: NSEvent) {
            isHovered = false
            applyBackground()
        }

        /// 悬停/选中背景跟随外观刷新（含系统切深浅色时重算）
        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            applyBackground()
        }

        private func applyBackground() {
            if isSelectedRow {
                layer?.backgroundColor = accentColor.cgColor
            } else {
                layer?.backgroundColor = isHovered
                    ? NSColor.labelColor.withAlphaComponent(0.06).cgColor
                    : NSColor.clear.cgColor
            }
        }

        @objc private func clicked() { onSelect?() }

        func setSelected(_ selected: Bool, accent: NSColor) {
            isSelectedRow = selected
            accentColor = accent
            applyBackground()
            titleLabel.textColor = selected ? .white : .labelColor
            iconView.contentTintColor = selected ? .white : .secondaryLabelColor
        }
    }

    private func makeNavRow(title: String, icon: String, index: Int) -> NavRowView {
        let row = NavRowView()
        row.rowIndex = index
        row.iconView.image = tintedSymbol(named: icon, pointSize: 12, color: .secondaryLabelColor)
        row.titleLabel.stringValue = title
        row.onSelect = { [weak self] in self?.selectNav(index) }
        return row
    }

    private func selectNav(_ index: Int) {
        for (i, row) in navRows.enumerated() {
            row.setSelected(i == index, accent: accent)
        }
        tabView.selectTabViewItem(at: index)
    }

    // MARK: - 页面构建（分组卡片）

    private func sectionLabel(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 11)
        label.textColor = .secondaryLabelColor
        return label
    }

    /// 行：图标 + 文字（或自定义视图）+ 弹性空白 + 附件（开关/按钮）
    private func makeRow(icon: String, title: String? = nil, titleColor: NSColor = .labelColor,
                         custom: NSView? = nil, accessory: NSView? = nil) -> NSView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false

        let iconView = NSImageView(image: tintedSymbol(named: icon, pointSize: 12, color: accent) ?? NSImage())
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.widthAnchor.constraint(equalToConstant: 18).isActive = true
        row.addArrangedSubview(iconView)
        if let title {
            let label = NSTextField(labelWithString: title)
            label.font = .systemFont(ofSize: 13)
            label.textColor = titleColor
            row.addArrangedSubview(label)
        }
        if let custom {
            row.addArrangedSubview(custom)
        }
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        row.addArrangedSubview(spacer)
        if let accessory {
            row.addArrangedSubview(accessory)
        }
        return row
    }

    /// layer 颜色跟随外观变化：cgColor 是一次性快照，设置窗口复用（window ?? makeWindow），
    /// 系统切深浅色后不重绘就会白底白字/黑底黑字。
    private final class AppearanceAwareCard: NSView {
        override var wantsUpdateLayer: Bool { true }
        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
        }
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }
        override func updateLayer() {
            layer?.cornerRadius = 10
            layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
            layer?.borderWidth = 1
            layer?.borderColor = NSColor.separatorColor.cgColor
        }
    }

    private final class AppearanceAwareLine: NSView {
        override var wantsUpdateLayer: Bool { true }
        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
        }
        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }
        override func updateLayer() {
            layer?.backgroundColor = NSColor.separatorColor.cgColor
        }
    }

    /// 行高 36；分隔线从文字起点开始（System Settings 细节）
    private func makeCard(rows: [(NSView, CGFloat)]) -> NSView {
        let card = AppearanceAwareCard()
        card.translatesAutoresizingMaskIntoConstraints = false

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 0
        stack.edgeInsets = NSEdgeInsets(top: 5, left: 16, bottom: 5, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 5),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -5)
        ])

        for (i, entry) in rows.enumerated() {
            let row = entry.0
            stack.addArrangedSubview(row)
            NSLayoutConstraint.activate([
                row.widthAnchor.constraint(equalTo: stack.widthAnchor),
                row.heightAnchor.constraint(equalToConstant: entry.1)
            ])
            if i < rows.count - 1 {
                let wrapper = NSView()
                wrapper.translatesAutoresizingMaskIntoConstraints = false
                let line = AppearanceAwareLine()
                line.wantsLayer = true
                line.translatesAutoresizingMaskIntoConstraints = false
                wrapper.addSubview(line)
                stack.addArrangedSubview(wrapper)
                NSLayoutConstraint.activate([
                    wrapper.widthAnchor.constraint(equalTo: stack.widthAnchor),
                    wrapper.heightAnchor.constraint(equalToConstant: 1),
                    // 内缩：从图标+间距之后的文字起点开始（图标 18 + 间距 8）
                    line.leadingAnchor.constraint(equalTo: wrapper.leadingAnchor, constant: 26),
                    line.trailingAnchor.constraint(equalTo: wrapper.trailingAnchor),
                    line.centerYAnchor.constraint(equalTo: wrapper.centerYAnchor),
                    line.heightAnchor.constraint(equalToConstant: 1)
                ])
            }
        }
        return card
    }

    private final class FlippedPageDocumentView: NSView {
        override var isFlipped: Bool { true }
    }

    private func page(_ views: [NSView]) -> NSView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        views.forEach { stack.addArrangedSubview($0) }
        // 卡片等宽元素填满页面宽度
        for view in views where !(view is NSTextField) {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        let doc = FlippedPageDocumentView()
        doc.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: doc.topAnchor, constant: 6),
            stack.leadingAnchor.constraint(equalTo: doc.leadingAnchor, constant: 4),
            stack.trailingAnchor.constraint(equalTo: doc.trailingAnchor, constant: -4),
            stack.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -10)
        ])

        let scroll = NSScrollView()
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.horizontalScrollElasticity = .none
        scroll.autohidesScrollers = true
        scroll.documentView = doc

        NSLayoutConstraint.activate([
            doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor)
        ])
        return scroll
    }

    // MARK: - Pages

    private func makeGeneralPage() -> NSView {
        let permissionsRow = makeRow(icon: "lock.shield", title: "检查切换权限…", titleColor: accent)
        let permGesture = NSClickGestureRecognizer(target: self, action: #selector(checkPermissions))
        permissionsRow.addGestureRecognizer(permGesture)

        let quitRow = makeRow(icon: "power", title: "退出 DockBar", titleColor: .systemRed)
        let quitGesture = NSClickGestureRecognizer(target: self, action: #selector(quitApp))
        quitRow.addGestureRecognizer(quitGesture)

        return page([
            sectionLabel("Dock 显示"),
            makeCard(rows: [
                (makeRow(icon: "dock.rectangle", title: "在 Touch Bar 上显示 Dock", accessory: enabledSwitch), 36),
                (makeRow(icon: "rectangle.stack", title: "只显示正在运行的 App", accessory: runningOnlySwitch), 36),
                (makeRow(icon: "macwindow", title: "隐藏 Finder", accessory: hideFinderSwitch), 36),
                (makeRow(icon: "trash", title: "显示废纸篓", accessory: showTrashSwitch), 36),
                (makeRow(icon: "slider.horizontal.3", title: "显示系统控制条（音量等）", accessory: showControlStripSwitch), 36)
            ]),
            sectionLabel("鼠标交互（滑到底边进入 Touch Bar）"),
            makeCard(rows: [
                (makeRow(icon: "cursorarrow.motionlines", title: "允许鼠标滑入 Touch Bar", accessory: mouseSupportSwitch), 36),
                (makeRow(icon: "rectangle.bottomthird.inset.filled", title: "高亮显示底边触发区域", accessory: showTrackingAreaSwitch), 36)
            ]),
            sectionLabel("左侧组件"),
            makeCard(rows: [
                (makeRow(icon: "gauge", title: "显示平台额度（Magpie）", accessory: showQuotaSwitch), 36),
                (makeRow(icon: "music.note", title: "显示正在播放（音乐，任意播放器）", accessory: showNowPlayingSwitch), 36)
            ]),
            sectionLabel("系统"),
            makeCard(rows: [
                (permissionsRow, 36),
                (quitRow, 36)
            ])
        ])
    }

    private func makeLayoutPage() -> NSView {
        let hint = NSTextField(labelWithString: "拖分隔条改额度宽度；拖组件色块换顺序、跨过 Dock 区换左右侧")
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        layoutValueLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        layoutValueLabel.textColor = .secondaryLabelColor
        spacingValueLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        spacingValueLabel.textColor = .secondaryLabelColor

        let stripCard = makeCard(rows: [
            (makeRow(icon: "hand.draw", title: "拖分隔条改宽度；拖色块换顺序 / 左右侧"), 26),
            (layoutStrip, 44),
            (makeRow(icon: "ruler", custom: layoutValueLabel), 22)
        ])

        let spacingRow = makeRow(icon: "arrow.left.and.right", title: "图标间距", custom: spacingSlider, accessory: spacingValueLabel)

        return page([
            sectionLabel("Touch Bar 分区"),
            stripCard,
            sectionLabel("图标间距"),
            makeCard(rows: [(spacingRow, 36)])
        ])
    }

    private func makeQuotaPage() -> NSView {
        let hint = NSTextField(labelWithString: "选中平台后点上移/下移；顺序会记住，新平台出现在末尾")
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor

        let orderRow = makeRow(icon: "list.number", custom: orderScroll)
        // NSScrollView 无 intrinsic 宽度，水平 StackView 会把它压成 0 宽导致列表整块不可见：
        // 显式撜满（扣除图标 18 + 间距 8），高度在 180 行高内留边距。
        NSLayoutConstraint.activate([
            orderScroll.widthAnchor.constraint(equalTo: orderRow.widthAnchor, constant: -26),
            orderScroll.heightAnchor.constraint(equalToConstant: 168)
        ])

        let buttonRow = NSStackView(views: [moveUpButton, moveDownButton])
        buttonRow.orientation = .horizontal
        buttonRow.spacing = 8
        buttonRow.translatesAutoresizingMaskIntoConstraints = false

        return page([
            sectionLabel("显示"),
            makeCard(rows: [
                (makeRow(icon: "gauge", title: "显示平台额度（Magpie）", accessory: quotaPageSwitch), 36)
            ]),
            sectionLabel("平台顺序"),
            makeCard(rows: [
                (orderRow, 180),
                (makeRow(icon: "arrow.up.arrow.down", title: "调整顺序", accessory: buttonRow), 36)
            ]),
            hint
        ])
    }

    // MARK: - Wiring

    private func wireToggles() {
        for sw in [enabledSwitch, runningOnlySwitch, hideFinderSwitch, showTrashSwitch,
                   showControlStripSwitch, showQuotaSwitch, quotaPageSwitch, showNowPlayingSwitch,
                   mouseSupportSwitch, showTrackingAreaSwitch] {
            sw.target = self
            sw.action = #selector(toggleChanged(_:))
        }
        enabledSwitch.tag = 1
        runningOnlySwitch.tag = 2
        hideFinderSwitch.tag = 3
        showTrashSwitch.tag = 4
        showControlStripSwitch.tag = 5
        showQuotaSwitch.tag = 6
        quotaPageSwitch.tag = 6
        showNowPlayingSwitch.tag = 7
        mouseSupportSwitch.tag = 8
        showTrackingAreaSwitch.tag = 9
    }

    private func wireLayoutControls() {
        layoutStrip.translatesAutoresizingMaskIntoConstraints = false
        layoutStrip.onWidgetWidthChanged = { [weak self] widget in
            self?.applyWidgetWidth(widget, present: false)
        }
        layoutStrip.onWidgetWidthCommitted = { [weak self] widget in
            self?.applyWidgetWidth(widget, present: true)
        }
        layoutStrip.onLayoutCommitted = { [weak self] in
            self?.dock?.reloadWidgets()
        }

        spacingSlider.minValue = Double(Settings.dockIconSpacingRange.lowerBound)
        spacingSlider.maxValue = Double(Settings.dockIconSpacingRange.upperBound)
        spacingSlider.isContinuous = true
        spacingSlider.target = self
        spacingSlider.action = #selector(spacingSliderChanged(_:))
        spacingSlider.translatesAutoresizingMaskIntoConstraints = false
        spacingSlider.widthAnchor.constraint(greaterThanOrEqualToConstant: 180).isActive = true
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

        orderScroll.borderType = .noBorder
        orderScroll.backgroundColor = .clear
        orderScroll.drawsBackground = false
        orderScroll.translatesAutoresizingMaskIntoConstraints = false
    }

    private func configureOrderTable() {
        orderTable.dataSource = self
        orderTable.delegate = self
        orderTable.rowHeight = 26
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("quota"))
        column.title = ""
        orderTable.addTableColumn(column)
        orderTable.headerView = nil
        orderTable.allowsMultipleSelection = false
        orderTable.backgroundColor = .clear
        orderScroll.documentView = orderTable
        orderScroll.hasVerticalScroller = true
    }

    private func reloadFromSettings() {
        let available = TouchBarBridge.isAvailable
        enabledSwitch.isEnabled = available
        enabledSwitch.state = available && Settings.enabled ? .on : .off

        runningOnlySwitch.state = Settings.showPinned ? .off : .on
        hideFinderSwitch.state = Settings.hideFinder ? .on : .off
        showTrashSwitch.state = Settings.showTrash ? .on : .off
        showControlStripSwitch.state = Settings.showControlStrip ? .on : .off
        showQuotaSwitch.state = Settings.showQuotaWidgets ? .on : .off
        quotaPageSwitch.state = showQuotaSwitch.state
        showNowPlayingSwitch.state = Settings.showNowPlaying ? .on : .off
        mouseSupportSwitch.state = Settings.mouseSupportEnabled ? .on : .off
        showTrackingAreaSwitch.state = Settings.showMouseTrackingArea ? .on : .off
        showTrackingAreaSwitch.isEnabled = Settings.mouseSupportEnabled

        layoutStrip.setWidgetWidth(CGFloat(Settings.quotaWidgetWidth))
        spacingSlider.doubleValue = Double(Settings.dockIconSpacing)
        refreshValueLabels()

        statusFooterLabel.stringValue = "触控栏模式：\(TouchBarSetup.modeDescription)"
        versionFooterLabel.stringValue = AppVersion.detailLine
    }

    private func refreshValueLabels() {
        layoutValueLabel.stringValue =
            "额度 \(Settings.quotaWidgetWidth)pt · 音乐 \(Settings.showNowPlaying ? Settings.nowPlayingWidgetWidth : 0)pt · Dock \(Settings.dockViewportWidth)pt（总宽 \(Settings.touchBarContentWidth)）"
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

    @objc private func toggleChanged(_ sender: NSSwitch) {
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
        case 7:
            Settings.showNowPlaying = sender.state == .on
            dock?.reloadWidgets()
        case 8:
            Settings.mouseSupportEnabled = sender.state == .on
            dock?.reloadMouseSupport()
        case 9:
            Settings.showMouseTrackingArea = sender.state == .on
            dock?.reloadMouseSupport()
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
        let cell: NSTableCellView
        if let reused = tableView.makeView(withIdentifier: id, owner: self) as? NSTableCellView {
            cell = reused
        } else {
            let view = NSTableCellView()
            view.identifier = id
            // 代码创建的 NSTableCellView 不会自动挂 textField（IB 里才自动连线）
            let label = NSTextField(labelWithString: "")
            label.font = .systemFont(ofSize: 12)
            label.lineBreakMode = .byTruncatingTail
            label.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(label)
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 4),
                label.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -4),
                label.centerYAnchor.constraint(equalTo: view.centerYAnchor)
            ])
            view.textField = label
            cell = view
        }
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
        alert.messageText = "权限状态"
        alert.informativeText = """
        自动化(System Events): \(status.automation ? "已开启" : "未开启")
        跨桌面接口(SkyLight): \(sky ? "可用" : "不可用")
        辅助功能: \(status.ax ? "已开启" : "未开启") ← 恢复最小化窗口必需

        未开启时请到 系统设置 → 隐私与安全性 勾选 DockBar。
        """
        alert.alertStyle = status.automation && sky && status.ax ? .informational : .warning
        alert.addButton(withTitle: "好")
        if !(status.automation && sky && status.ax) {
            alert.addButton(withTitle: "打开隐私设置")
        }
        if let window {
            alert.beginSheetModal(for: window) { resp in
                if resp == .alertSecondButtonReturn {
                    self.openPrivacySettings()
                }
            }
        } else {
            let resp = alert.runModal()
            if resp == .alertSecondButtonReturn {
                self.openPrivacySettings()
            }
        }
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }

    private func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
}

// MARK: - Layout strip

/// 可视化 Touch Bar 分区（所见即所得拖拽画布）：
/// [ 左侧组件色块 ] [ 拖分隔条改额度宽 ] [ Dock（顶满） ] [ 右侧组件色块 ] ‹ 控制条
/// 组件色块可横向拖动：换顺序、拖过 Dock 区换左右侧；松手落定并回调重排 Touch Bar。
private final class TouchBarLayoutStripView: NSView {
    var onWidgetWidthChanged: ((CGFloat) -> Void)?
    var onWidgetWidthCommitted: ((CGFloat) -> Void)?
    /// 拖拽落定（顺序或左右侧变化）后回调，Touch Bar 立即重排
    var onLayoutCommitted: (() -> Void)?

    private var widgetWidth: CGFloat = 220
    private let handleWidth: CGFloat = 8

    private enum DragMode {
        case none
        case resize
        case chip(key: String, cursorX: CGFloat)
    }

    private var dragMode: DragMode = .none
    /// 拖拽中的落点预览：side + 插入序号
    private var dropPreview: (side: String, index: Int)?

    override var isFlipped: Bool { true }

    private var contentWidth: CGFloat { CGFloat(Settings.touchBarContentWidth) }
    private var scale: CGFloat { bounds.width / max(contentWidth, 1) }

    private struct Chip {
        let key: String
        let name: String
        let width: CGFloat
        let color: NSColor
    }

    /// 当前展示的组件芯片（按启用状态 + 设置顺序）
    private var chips: [Chip] {
        var list: [Chip] = []
        if Settings.showQuotaWidgets {
            list.append(Chip(key: "quotas", name: "额度", width: CGFloat(Settings.quotaWidgetWidth), color: .systemBlue))
        }
        if Settings.showNowPlaying {
            list.append(Chip(key: "nowplaying", name: "音乐", width: CGFloat(Settings.nowPlayingWidgetWidth), color: .systemPurple))
        }
        return Settings.orderedWidgetKeys(list.map(\.key)).compactMap { key in list.first { $0.key == key } }
    }

    func setWidgetWidth(_ width: CGFloat) {
        widgetWidth = width
        needsDisplay = true
    }

    // MARK: - 布局几何

    private struct ChipRect {
        let chip: Chip
        let rect: NSRect
        let side: String
    }

    /// 当前（或预览态）的芯片矩形 + Dock 区；拖拽中的芯片从原区抽出。
    private func geometry() -> (chips: [ChipRect], dockRect: NSRect, handleRect: NSRect?, quotaEdgeX: CGFloat?) {
        let inner = bounds.insetBy(dx: 1, dy: 4)
        let height = inner.height

        var visible = chips
        if case let .chip(key, _) = dragMode {
            visible = visible.filter { $0.key != key }
        }

        // 芯片总宽超限（挤压 Dock）时按比例压缩绘制宽度，避免画布溢出
        let totalPt = visible.reduce(CGFloat(0)) { $0 + $1.width }
        let availablePt = contentWidth - CGFloat(Settings.dockMinWidth)
        let chipScale = totalPt > availablePt ? availablePt / max(totalPt, 1) : 1

        var leftRects: [ChipRect] = []
        var rightRects: [ChipRect] = []
        for chip in visible {
            let side = Settings.widgetSide(for: chip.key)
            let rect = NSRect(x: 0, y: 0, width: chip.width * scale * chipScale, height: height)
            if side == "right" { rightRects.append(ChipRect(chip: chip, rect: rect, side: side)) }
            else { leftRects.append(ChipRect(chip: chip, rect: rect, side: side)) }
        }

        // 从左往右摆放
        var x = inner.minX
        for index in leftRects.indices {
            var rect = leftRects[index].rect
            rect.origin.x = x
            rect.origin.y = inner.minY
            leftRects[index] = ChipRect(chip: leftRects[index].chip, rect: rect, side: "left")
            x += rect.width
        }
        let leftEnd = x

        var rightStart = inner.maxX
        for index in rightRects.indices.reversed() {
            var rect = rightRects[index].rect
            rect.origin.x = rightStart - rect.width
            rect.origin.y = inner.minY
            rightRects[index] = ChipRect(chip: rightRects[index].chip, rect: rect, side: "right")
            rightStart = rect.origin.x
        }

        let dockRect = NSRect(x: leftEnd, y: inner.minY, width: max(0, rightStart - leftEnd), height: height)

        // 额度芯片宽度手柄：额度在左侧启用时，画在它的右边缘
        var handleRect: NSRect?
        var quotaEdgeX: CGFloat?
        if Settings.showQuotaWidgets, Settings.widgetSide(for: "quotas") != "right" {
            if let quota = leftRects.first(where: { $0.chip.key == "quotas" }) {
                quotaEdgeX = quota.rect.maxX
                handleRect = NSRect(x: quota.rect.maxX - handleWidth / 2, y: inner.minY, width: handleWidth, height: height)
            }
        }

        return (leftRects + rightRects, dockRect, handleRect, quotaEdgeX)
    }

    // MARK: - 绘制

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let inner = bounds.insetBy(dx: 1, dy: 4)
        let (chipRects, dockRect, handleRect, _) = geometry()

        // 三区背景
        let leftZoneWidth = chipRects.filter { $0.side == "left" }.reduce(CGFloat(0)) { $0 + $1.rect.width }
        let rightZoneWidth = chipRects.filter { $0.side == "right" }.reduce(CGFloat(0)) { $0 + $1.rect.width }
        NSColor.systemBlue.withAlphaComponent(0.14).setFill()
        NSRect(x: inner.minX, y: inner.minY, width: leftZoneWidth, height: inner.height).fill()
        NSColor.systemPurple.withAlphaComponent(0.14).setFill()
        NSRect(x: dockRect.maxX, y: inner.minY, width: rightZoneWidth, height: inner.height).fill()
        NSColor.systemGray.withAlphaComponent(0.20).setFill()
        dockRect.fill()

        let labelAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.labelColor.withAlphaComponent(0.85)
        ]
        let smallAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 9, weight: .regular),
            .foregroundColor: NSColor.secondaryLabelColor.withAlphaComponent(0.8)
        ]

        if dockRect.width > 60 {
            ("Dock（顶满）" as NSString).draw(
                at: NSPoint(x: dockRect.midX - 28, y: dockRect.midY - 7),
                withAttributes: labelAttrs
            )
        }
        // 控制条视觉提示（不在自定义区域内，仅示意）
        ("‹ 控制条" as NSString).draw(
            at: NSPoint(x: inner.maxX - 46, y: inner.maxY - 11),
            withAttributes: smallAttrs
        )

        // 芯片
        for chipRect in chipRects {
            drawChip(chipRect.chip, in: chipRect.rect, dimmed: false)
        }

        // 拖拽中的芯片幽灵 + 落点指示
        if case let .chip(key, cursorX) = dragMode,
           let dragged = chips.first(where: { $0.key == key }) {
            let ghostWidth = dragged.width * scale
            let ghostRect = NSRect(x: cursorX - ghostWidth / 2, y: inner.minY + 2, width: ghostWidth, height: inner.height - 4)
            drawChip(dragged, in: ghostRect, dimmed: false)

            if let preview = dropPreview {
                let x = insertionLineX(preview: preview, dragged: dragged, geometry: (chipRects, dockRect))
                NSColor.controlAccentColor.withAlphaComponent(0.9).setFill()
                NSRect(x: x - 1.5, y: inner.minY + 2, width: 3, height: inner.height - 4).fill()
            }
        }

        // 额度宽度手柄
        if let handleRect {
            NSColor.white.withAlphaComponent(0.55).setFill()
            handleRect.fill()
        }

        let path = NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8)
        NSColor.separatorColor.setStroke()
        path.lineWidth = 1
        path.stroke()
    }

    private func drawChip(_ chip: Chip, in rect: NSRect, dimmed: Bool) {
        let path = NSBezierPath(roundedRect: rect.insetBy(dx: 1.5, dy: 2), xRadius: 5, yRadius: 5)
        chip.color.withAlphaComponent(dimmed ? 0.35 : 0.55).setFill()
        path.fill()
        chip.color.withAlphaComponent(0.9).setStroke()
        path.lineWidth = 1
        path.stroke()

        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10, weight: .medium),
            .foregroundColor: NSColor.white.withAlphaComponent(dimmed ? 0.6 : 0.95)
        ]
        let size = (chip.name as NSString).size(withAttributes: attrs)
        if rect.width >= size.width + 6 {
            (chip.name as NSString).draw(
                at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2),
                withAttributes: attrs
            )
        }
    }

    /// 落点指示线的 x：按预览插入位置计算（芯片已被抽出的几何）
    private func insertionLineX(
        preview: (side: String, index: Int),
        dragged: Chip,
        geometry: ([ChipRect], NSRect)
    ) -> CGFloat {
        let (chipRects, dockRect) = geometry
        let innerMinX = bounds.insetBy(dx: 1, dy: 4).minX
        let zone = chipRects.filter { $0.side == preview.side }
        if preview.index == 0 {
            return zone.first?.rect.minX ?? (preview.side == "left" ? innerMinX : dockRect.maxX)
        }
        if preview.index >= zone.count {
            return preview.side == "left" ? dockRect.minX : (zone.last?.rect.maxX ?? dockRect.maxX)
        }
        return zone[preview.index].rect.minX
    }

    // MARK: - 交互

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let (chipRects, _, handleRect, _) = geometry()

        // 手柄优先：它叠在额度色块右缘，不先判会把调宽误判成拖拽
        if let handleRect, handleRect.insetBy(dx: -4, dy: 0).contains(point) {
            dragMode = .resize
            update(from: event, commit: false)
            return
        }
        if let hit = chipRects.first(where: { $0.rect.insetBy(dx: -2, dy: 0).contains(point) }) {
            dragMode = .chip(key: hit.chip.key, cursorX: point.x)
            dropPreview = computeDrop(at: point)
            needsDisplay = true
            return
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        switch dragMode {
        case .resize:
            update(from: event, commit: false)
        case let .chip(key, _):
            dragMode = .chip(key: key, cursorX: point.x)
            dropPreview = computeDrop(at: point)
            needsDisplay = true
        case .none:
            break
        }
    }

    override func mouseUp(with event: NSEvent) {
        switch dragMode {
        case .resize:
            dragMode = .none
            update(from: event, commit: true)
        case let .chip(key, _):
            let point = convert(event.locationInWindow, from: nil)
            commitChipDrag(key: key, at: point)
            dragMode = .none
            dropPreview = nil
            needsDisplay = true
        case .none:
            break
        }
    }

    /// 鼠标 x → 落点（侧 + 插入序号）；拖拽芯片过 Dock 区中线即换侧，仅拖拽中生效，不会误触发调宽。
    private func computeDrop(at point: CGPoint) -> (side: String, index: Int)? {
        guard case .chip = dragMode else { return nil }
        let (chipRects, dockRect, _, _) = geometry()
        let side: String = point.x < dockRect.midX ? "left" : "right"
        let zone = chipRects.filter { $0.side == side }
        var index = 0
        for chipRect in zone {
            if point.x > chipRect.rect.midX { index += 1 }
        }
        return (side, index)
    }

    private func commitChipDrag(key: String, at point: CGPoint) {
        guard let drop = computeDrop(at: point) else { return }
        var leftKeys = chips.filter { Settings.widgetSide(for: $0.key) != "right" && $0.key != key }.map(\.key)
        var rightKeys = chips.filter { Settings.widgetSide(for: $0.key) == "right" && $0.key != key }.map(\.key)
        if drop.side == "left" {
            leftKeys.insert(key, at: min(drop.index, leftKeys.count))
        } else {
            rightKeys.insert(key, at: min(drop.index, rightKeys.count))
        }

        Settings.saveWidgetOrder(leftKeys + rightKeys)
        Settings.setWidgetSide(drop.side == "left" ? "left" : "right", for: key)
        onLayoutCommitted?()
    }

    private func update(from event: NSEvent, commit: Bool) {
        let point = convert(event.locationInWindow, from: nil)
        let total = max(contentWidth, 1)
        let minWidget = CGFloat(Settings.quotaWidgetWidthRange.lowerBound)
        let maxWidget = CGFloat(min(
            Settings.quotaWidgetWidthRange.upperBound,
            Settings.touchBarContentWidth - Settings.dockMinWidth
        ))

        let (chipRects, _, _, _) = geometry()
        let quotaMinX = chipRects.first(where: { $0.chip.key == "quotas" })?.rect.minX
            ?? bounds.insetBy(dx: 1, dy: 4).minX
        var nextWidget = total * ((point.x - quotaMinX) / max(bounds.width, 1))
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
