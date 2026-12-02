import Foundation

enum SettingsKey {
    static let enabled = "enabled"
    static let showPinned = "showPinned"
    static let hideFinder = "hideFinder"
    static let showTrash = "showTrash"
}

enum Settings {
    private static let defaults = UserDefaults.standard

    static func registerDefaults() {
        defaults.register(defaults: [
            SettingsKey.enabled: true,
            SettingsKey.showPinned: true,
            SettingsKey.hideFinder: true,
            SettingsKey.showTrash: true
        ])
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
}
