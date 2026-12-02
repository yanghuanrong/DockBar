import Foundation

enum SettingsKey {
    static let enabled = "enabled"
    static let showPinned = "showPinned"
    static let hideFinder = "hideFinder"
    static let showTrash = "showTrash"
    static let showControlStrip = "showControlStrip"
    static let maxVisibleApps = "maxVisibleApps"
}

enum Settings {
    private static let defaults = UserDefaults.standard
    static let maxVisibleAppsOptions = [6, 8, 10, 12, 14, 16]
    static let maxVisibleAppsRange = 4 ... 20

    static func registerDefaults() {
        defaults.register(defaults: [
            SettingsKey.enabled: true,
            SettingsKey.showPinned: true,
            SettingsKey.hideFinder: true,
            SettingsKey.showTrash: true,
            SettingsKey.showControlStrip: true,
            SettingsKey.maxVisibleApps: 10
        ])
        // 撤销此前为排黑屏而强制关掉控制条的一次性标记，恢复默认显示
        if defaults.bool(forKey: "didResetControlStripForVisibility") {
            defaults.set(true, forKey: SettingsKey.showControlStrip)
            defaults.removeObject(forKey: "didResetControlStripForVisibility")
        }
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

    /// Touch Bar 可视区域内同时显示的 App 个数；超出后横向滚动。
    static var maxVisibleApps: Int {
        get {
            let value = defaults.object(forKey: SettingsKey.maxVisibleApps) as? Int
                ?? defaults.integer(forKey: SettingsKey.maxVisibleApps)
            return maxVisibleAppsRange.clamp(value == 0 ? 10 : value)
        }
        set {
            defaults.set(maxVisibleAppsRange.clamp(newValue), forKey: SettingsKey.maxVisibleApps)
        }
    }
}

private extension ClosedRange where Bound == Int {
    func clamp(_ value: Int) -> Int {
        Swift.min(Swift.max(value, lowerBound), upperBound)
    }
}
