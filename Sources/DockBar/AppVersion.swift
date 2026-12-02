import Foundation

/// 运行时版本信息，来自 Info.plist（`scripts/bump-version.sh` / build 时写入）。
enum AppVersion {
    static var short: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    }

    static var build: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
    }

    /// 如 `0.2.0 (3)`
    static var display: String {
        "\(short) (\(build))"
    }

    static var detailLine: String {
        "版本 \(display)"
    }
}
