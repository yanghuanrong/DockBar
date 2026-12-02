import Foundation

/// 读写系统 Dock 的 persistent-apps 顺序。
enum DockOrderStore {
    private static let domain = "com.apple.dock" as CFString
    private static let key = "persistent-apps" as CFString

    static func movePinnedApp(from sourceURL: URL, to targetURL: URL) -> Bool {
        CFPreferencesAppSynchronize(domain)
        guard var entries = CFPreferencesCopyAppValue(key, domain) as? [[String: Any]],
              let fromIndex = index(of: sourceURL, in: entries),
              let toIndex = index(of: targetURL, in: entries),
              fromIndex != toIndex
        else { return false }

        let item = entries.remove(at: fromIndex)
        let adjusted = fromIndex < toIndex ? toIndex - 1 : toIndex
        entries.insert(item, at: max(0, min(adjusted, entries.count)))
        CFPreferencesSetAppValue(key, entries as CFArray, domain)
        let ok = CFPreferencesAppSynchronize(domain)
        reloadDock()
        DebugLog.write("DockOrderStore.move \(sourceURL.lastPathComponent)->\(targetURL.lastPathComponent) ok=\(ok)")
        return ok
    }

    private static func index(of url: URL, in entries: [[String: Any]]) -> Int? {
        let path = url.standardizedFileURL.path
        return entries.firstIndex { entry in
            guard let tile = entry["tile-data"] as? [String: Any],
                  let file = tile["file-data"] as? [String: Any],
                  let raw = file["_CFURLString"] as? String
            else { return false }
            let entryURL = raw.hasPrefix("file://") ? URL(string: raw) : URL(fileURLWithPath: raw)
            return entryURL?.standardizedFileURL.path == path
        }
    }

    private static func reloadDock() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        process.arguments = ["Dock"]
        try? process.run()
    }
}
