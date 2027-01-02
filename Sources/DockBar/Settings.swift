import Foundation

enum SettingsKey {
    static let enabled = "enabled"
    static let showPinned = "showPinned"
    static let hideFinder = "hideFinder"
    static let showTrash = "showTrash"
    static let showControlStrip = "showControlStrip"
    static let maxVisibleApps = "maxVisibleApps" // 旧键，仅迁移用
    static let showQuotaWidgets = "showQuotaWidgets"
    static let showNowPlaying = "showNowPlaying"
    static let dockIconSpacing = "dockIconSpacing"
    static let quotaWidgetWidth = "quotaWidgetWidth"
    static let nowPlayingWidgetWidth = "nowPlayingWidgetWidth"
    static let quotaOrderKeys = "quotaOrderKeys"
    static let widgetOrderKeys = "widgetOrderKeys"
    static let widgetSides = "widgetSides"
    static let mouseSupportEnabled = "mouseSupportEnabled"
    static let showMouseTrackingArea = "showMouseTrackingArea"
}

enum Settings {
    private static let defaults = UserDefaults.standard

    /// 图标槽固定 40pt，只调间距
    static let dockTileWidth = 40
    static let dockIconPointSize: CGFloat = 24
    static let dockIconSpacingRange = 0 ... 12
    static let quotaWidgetWidthRange = 100 ... 420
    static let nowPlayingWidgetWidthRange = 110 ... 300
    static let nowPlayingWidgetDefaultWidth = 130
    /// Dock 吃满剩余宽度时的下限，避免被额度区挤没
    static let dockMinWidth = 160

    /// present 后实测的 App 区总宽；有值时优先于经验常量。
    private static var measuredContentWidth: Int?

    static func registerDefaults() {
        defaults.register(defaults: [
            SettingsKey.enabled: true,
            SettingsKey.showPinned: true,
            SettingsKey.hideFinder: true,
            SettingsKey.showTrash: true,
            SettingsKey.showControlStrip: true,
            SettingsKey.maxVisibleApps: 10,
            SettingsKey.showQuotaWidgets: true,
            SettingsKey.showNowPlaying: false,
            SettingsKey.nowPlayingWidgetWidth: Settings.nowPlayingWidgetDefaultWidth,
            SettingsKey.mouseSupportEnabled: true,
            SettingsKey.showMouseTrackingArea: false
        ])
        migrateFromLegacyTouchBarDefaultsIfNeeded()
        // 撤销此前为排黑屏而强制关掉控制条的一次性标记，恢复默认显示
        if defaults.bool(forKey: "didResetControlStripForVisibility") {
            defaults.set(true, forKey: SettingsKey.showControlStrip)
            defaults.removeObject(forKey: "didResetControlStripForVisibility")
        }
    }

    /// 从旧应用 com.yanghuanrong.touchbar 拷贝偏好，避免改名后设置全丢。
    private static func migrateFromLegacyTouchBarDefaultsIfNeeded() {
        let flag = "didMigrateFromTouchBarApp"
        guard !defaults.bool(forKey: flag) else { return }
        defer { defaults.set(true, forKey: flag) }
        guard let legacy = defaults.persistentDomain(forName: "com.yanghuanrong.touchbar"), !legacy.isEmpty else {
            return
        }
        for (key, value) in legacy {
            if defaults.object(forKey: key) == nil {
                defaults.set(value, forKey: key)
            }
        }
        DebugLog.write("Settings.migratedFromTouchBar keys=\(legacy.count)")
    }

    static var enabled: Bool {
        get { defaults.bool(forKey: SettingsKey.enabled) }
        set { defaults.set(newValue, forKey: SettingsKey.enabled) }
    }

    /// true = 显示 Dock 固定 App；false = 只显示正在运行的 App
    static var showPinned: Bool {
        get { defaults.bool(forKey: SettingsKey.showPinned) }
        set { defaults.set(newValue, forKey: SettingsKey.showPinned) }
    }

    static var hideFinder: Bool {
        get { defaults.bool(forKey: SettingsKey.hideFinder) }
        set { defaults.set(newValue, forKey: SettingsKey.hideFinder) }
    }

    static var showTrash: Bool {
        get { defaults.bool(forKey: SettingsKey.showTrash) }
        set { defaults.set(newValue, forKey: SettingsKey.showTrash) }
    }

    /// true = 右侧保留系统 Control Strip（音量等）；false = Dock 占满整条
    static var showControlStrip: Bool {
        get { defaults.bool(forKey: SettingsKey.showControlStrip) }
        set { defaults.set(newValue, forKey: SettingsKey.showControlStrip) }
    }

    /// Dock 左侧显示 Magpie 全部平台额度板
    static var showQuotaWidgets: Bool {
        get { defaults.bool(forKey: SettingsKey.showQuotaWidgets) }
        set { defaults.set(newValue, forKey: SettingsKey.showQuotaWidgets) }
    }

    /// Dock 左侧显示正在播放（音乐）组件；默认关，需要系统 Now Playing 通道可用
    static var showNowPlaying: Bool {
        get { defaults.bool(forKey: SettingsKey.showNowPlaying) }
        set { defaults.set(newValue, forKey: SettingsKey.showNowPlaying) }
    }

    /// 音乐组件轨道宽度（pt）
    static var nowPlayingWidgetWidth: Int {
        get {
            let value = defaults.object(forKey: SettingsKey.nowPlayingWidgetWidth) as? Int
                ?? defaults.integer(forKey: SettingsKey.nowPlayingWidgetWidth)
            return clampNowPlayingWidth(value == 0 ? nowPlayingWidgetDefaultWidth : value)
        }
        set {
            defaults.set(clampNowPlayingWidth(newValue), forKey: SettingsKey.nowPlayingWidgetWidth)
        }
    }

    /// true = 允许鼠标滑到屏幕底边进入 Touch Bar（类似 Pock）
    static var mouseSupportEnabled: Bool {
        get { defaults.bool(forKey: SettingsKey.mouseSupportEnabled) }
        set { defaults.set(newValue, forKey: SettingsKey.mouseSupportEnabled) }
    }

    /// true = 高亮显示屏幕底边的鼠标触发区域（方便定位与调试）
    static var showMouseTrackingArea: Bool {
        get { defaults.bool(forKey: SettingsKey.showMouseTrackingArea) }
        set { defaults.set(newValue, forKey: SettingsKey.showMouseTrackingArea) }
    }

    /// 自定义区域总宽（额度+Dock）。优先用实测；否则用偏大的经验值顶满到 Control Strip 前的 `<`。
    static var touchBarContentWidth: Int {
        if let measuredContentWidth {
            return measuredContentWidth
        }
        // 启动早期用上次持久化的实测值，避免回退值偏大导致 item 总宽超标、最右侧 item 被系统隐藏（黑屏）
        if let saved = defaults.object(forKey: "measuredContentWidth") as? Int, saved >= 500 {
            measuredContentWidth = saved
            return saved
        }
        // 无任何实测记录时的回退：略小于 FunctionRow 根宽
        return showControlStrip ? 820 : 1085
    }

    static func updateMeasuredContentWidth(_ width: Int) {
        let clamped = max(500, min(1100, width))
        guard measuredContentWidth != clamped else { return }
        measuredContentWidth = clamped
        // 持久化：下次启动直接用实测值，不经历「回退 820 → 溢出 → reconcile」的黑屏窗口
        defaults.set(clamped, forKey: "measuredContentWidth")
        DebugLog.write("Settings.measuredContentWidth=\(clamped) persisted")
    }

    /// Dock 图标间距（pt）；图标大小固定，不开放调整
    static var dockIconSpacing: Int {
        get {
            let value = defaults.object(forKey: SettingsKey.dockIconSpacing) as? Int
                ?? defaults.integer(forKey: SettingsKey.dockIconSpacing)
            // 未写过时默认 2（与旧版 stack spacing 一致）；object==nil 时 integer 为 0，需区分「显式 0」
            if defaults.object(forKey: SettingsKey.dockIconSpacing) == nil {
                return 2
            }
            return dockIconSpacingRange.clamp(value)
        }
        set {
            defaults.set(dockIconSpacingRange.clamp(newValue), forKey: SettingsKey.dockIconSpacing)
        }
    }

    /// 额度 widget 轨道宽度（pt）；上限保证 Dock 至少 dockMinWidth
    static var quotaWidgetWidth: Int {
        get {
            let value = defaults.object(forKey: SettingsKey.quotaWidgetWidth) as? Int
                ?? defaults.integer(forKey: SettingsKey.quotaWidgetWidth)
            return clampWidgetWidth(value == 0 ? 220 : value)
        }
        set {
            defaults.set(clampWidgetWidth(newValue), forKey: SettingsKey.quotaWidgetWidth)
        }
    }

    /// Dock 可视区宽度：吃满「总宽 − 组件」，按实际 item 数量扣除 NSTouchBar item 间距（约 8pt/间隙）与安全余量，
    /// 余量不足时最右侧 item 会被系统 hidden + 0×0，表现为黑屏不显示。
    static var dockViewportWidth: Int {
        let widget = (showQuotaWidgets ? quotaWidgetWidth : 0) + (showNowPlaying ? nowPlayingWidgetWidth : 0)
        let itemCount = 1 + (showQuotaWidgets ? 1 : 0) + (showNowPlaying ? 1 : 0)
        let reservedMargin = max(12, (itemCount - 1) * 8 + 6)
        return max(dockMinWidth, touchBarContentWidth - widget - reservedMargin)
    }

    /// 长按二级操作条可视区宽度：操作条独占整条自定义区（不显示左右小部件），
    /// 直接吃满总宽（仅保留 esc 占位安全余量），不扣除小部件宽度。
    static var actionsViewportWidth: Int {
        max(dockMinWidth, touchBarContentWidth - 24)
    }

    /// 额度平台显示顺序（MagpieQuotaEntry.key）；未出现的新平台追加在末尾。
    static var quotaOrderKeys: [String] {
        get { defaults.stringArray(forKey: SettingsKey.quotaOrderKeys) ?? [] }
        set { defaults.set(newValue, forKey: SettingsKey.quotaOrderKeys) }
    }

    /// 按用户保存的顺序排列；未知 key 保持传入相对顺序接在后面。
    static func orderedQuotaEntries(_ entries: [MagpieQuotaEntry]) -> [MagpieQuotaEntry] {        guard !entries.isEmpty else { return [] }
        let order = quotaOrderKeys
        guard !order.isEmpty else { return entries }

        var byKey: [String: MagpieQuotaEntry] = [:]
        for entry in entries {
            byKey[entry.key.lowercased()] = entry
        }
        var result: [MagpieQuotaEntry] = []
        var seen = Set<String>()
        for raw in order {
            let key = raw.lowercased()
            guard let entry = byKey[key], !seen.contains(key) else { continue }
            result.append(entry)
            seen.insert(key)
        }
        for entry in entries {
            let key = entry.key.lowercased()
            if seen.insert(key).inserted {
                result.append(entry)
            }
        }
        return result
    }

    private static func clampWidgetWidth(_ value: Int) -> Int {
        let maxWidget = max(
            quotaWidgetWidthRange.lowerBound,
            touchBarContentWidth - dockMinWidth
        )
        let upper = min(quotaWidgetWidthRange.upperBound, maxWidget)
        return Swift.min(Swift.max(value, quotaWidgetWidthRange.lowerBound), upper)
    }

    private static func clampNowPlayingWidth(_ value: Int) -> Int {
        Swift.min(Swift.max(value, nowPlayingWidgetWidthRange.lowerBound), nowPlayingWidgetWidthRange.upperBound)
    }

    // MARK: - Widget 排序与左右位置

    /// 组件展示顺序（widget key 列表）；未出现的新组件追加在末尾。
    static var widgetOrderKeys: [String] {
        get { defaults.stringArray(forKey: SettingsKey.widgetOrderKeys) ?? [] }
        set { defaults.set(newValue, forKey: SettingsKey.widgetOrderKeys) }
    }

    /// 组件位置："left"（Dock 左侧）/ "right"（Dock 右侧、系统控制条前）。默认全左。
    static func widgetSide(for key: String) -> String {
        let sides = defaults.dictionary(forKey: SettingsKey.widgetSides) as? [String: String]
        return sides?[key] ?? "left"
    }

    static func setWidgetSide(_ side: String, for key: String) {
        var sides = (defaults.dictionary(forKey: SettingsKey.widgetSides) as? [String: String]) ?? [:]
        sides[key] = side
        defaults.set(sides, forKey: SettingsKey.widgetSides)
    }

    /// 排除用户列表里的未知 key 后，按保存顺序返回；未记录过的 key 按传入相对顺序接尾。
    static func orderedWidgetKeys(_ registered: [String]) -> [String] {
        let saved = widgetOrderKeys
        guard !saved.isEmpty else { return registered }
        var result: [String] = []
        var seen = Set<String>()
        for key in saved where registered.contains(key) && !seen.contains(key) {
            result.append(key)
            seen.insert(key)
        }
        for key in registered where !seen.contains(key) {
            result.append(key)
        }
        return result
    }

    static func saveWidgetOrder(_ keys: [String]) {
        widgetOrderKeys = keys
    }
}

private extension ClosedRange where Bound == Int {
    func clamp(_ value: Int) -> Int {
        Swift.min(Swift.max(value, lowerBound), upperBound)
    }
}
