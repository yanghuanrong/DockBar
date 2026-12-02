import AppKit

struct DockTile: Equatable {
    enum Kind: Equatable {
        case app
        case divider
        case trash
        case folder
    }

    let kind: Kind
    let url: URL?
    let bundleID: String?
    var isRunning = false
    var isFrontmost = false
    var isTemporary = false
    var badgeLabel: String? = nil
    var isLaunching = false

    static let divider = DockTile(kind: .divider, url: nil, bundleID: nil)

    static let trash = DockTile(
        kind: .trash,
        url: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".Trash", isDirectory: true),
        bundleID: nil
    )

    var displayName: String {
        switch kind {
        case .trash: return "废纸篓"
        case .folder: return url?.lastPathComponent ?? "文件夹"
        case .divider: return "分隔线"
        case .app:
            if let url {
                return FileManager.default.displayName(atPath: url.path)
            }
            return bundleID ?? "App"
        }
    }

    func isSameSlot(as other: DockTile) -> Bool {
        kind == other.kind && url == other.url && bundleID == other.bundleID
    }
}

enum DockModel {
    private static let finderURL = URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")
    private static let finderID = "com.apple.finder"

    static func tiles(
        showPinned: Bool,
        hideFinder: Bool,
        showTrash: Bool
    ) -> [DockTile] {
        let workspace = NSWorkspace.shared
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let running = workspace.runningApplications.filter {
            $0.activationPolicy == .regular
                && $0.processIdentifier != ownPID
                && $0.bundleURL != nil
        }
        let frontPID = workspace.frontmostApplication?.processIdentifier
        let pinned = pinnedApps()

        var tiles: [DockTile] = []
        var claimed = Set<pid_t>()

        let finderApp = running.first { matches($0, bundleID: finderID, url: finderURL) }
        if let finderApp { claimed.insert(finderApp.processIdentifier) }
        let finderRunning = finderApp != nil
        let finderFront = finderApp?.processIdentifier == frontPID

        if !hideFinder, showPinned || finderRunning {
            tiles.append(
                DockTile(
                    kind: .app,
                    url: finderURL,
                    bundleID: finderID,
                    isRunning: finderRunning,
                    isFrontmost: finderFront
                )
            )
        } else if hideFinder, let finderApp {
            claimed.insert(finderApp.processIdentifier)
        }

        for entry in pinned where entry.bundleID != finderID {
            let instances = running.filter { matches($0, bundleID: entry.bundleID, url: entry.url) }
            instances.forEach { claimed.insert($0.processIdentifier) }
            guard showPinned || !instances.isEmpty else { continue }
            tiles.append(
                DockTile(
                    kind: .app,
                    url: entry.url,
                    bundleID: entry.bundleID,
                    isRunning: !instances.isEmpty,
                    isFrontmost: instances.contains { $0.processIdentifier == frontPID }
                )
            )
        }

        var groups: [String: [NSRunningApplication]] = [:]
        for app in running where !claimed.contains(app.processIdentifier) {
            let key = app.bundleIdentifier ?? app.bundleURL?.path ?? "pid-\(app.processIdentifier)"
            groups[key, default: []].append(app)
        }

        let others = groups.values.compactMap { group -> (app: NSRunningApplication, front: Bool)? in
            guard let first = group.min(by: {
                ($0.launchDate ?? .distantPast) < ($1.launchDate ?? .distantPast)
            }) else { return nil }
            return (first, group.contains { $0.processIdentifier == frontPID })
        }
        .sorted {
            let left = $0.app.launchDate ?? .distantPast
            let right = $1.app.launchDate ?? .distantPast
            if left != right { return left > right }
            return ($0.app.bundleURL?.path ?? "") < ($1.app.bundleURL?.path ?? "")
        }

        let temporaryTiles = others.map { item in
            DockTile(
                kind: .app,
                url: item.app.bundleURL,
                bundleID: item.app.bundleIdentifier,
                isRunning: true,
                isFrontmost: item.front,
                isTemporary: !pinned.contains { matches(item.app, bundleID: $0.bundleID, url: $0.url) }
            )
        }

        if showPinned {
            if !temporaryTiles.isEmpty {
                tiles.insert(contentsOf: temporaryTiles + [.divider], at: 0)
            }
        } else {
            tiles.append(contentsOf: temporaryTiles)
        }

        let folders = pinnedFolders()
        if showPinned, !folders.isEmpty {
            tiles.append(.divider)
            tiles.append(contentsOf: folders)
        }

        if showTrash {
            tiles.append(contentsOf: [.divider, .trash])
        }

        let badges = DockBadgeStore.badgesByBundleID()
        if !badges.isEmpty {
            for index in tiles.indices {
                guard tiles[index].kind == .app,
                      let bundleID = tiles[index].bundleID,
                      let label = badges[bundleID]
                else { continue }
                tiles[index].badgeLabel = label
            }
        }

        return tiles
    }

    static func runningApp(bundleID: String?, url: URL) -> NSRunningApplication? {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && matches($0, bundleID: bundleID, url: url) }
            .min { ($0.launchDate ?? .distantFuture) < ($1.launchDate ?? .distantFuture) }
    }

    private static func matches(_ app: NSRunningApplication, bundleID: String?, url: URL) -> Bool {
        if let bundleID, app.bundleIdentifier == bundleID { return true }
        return app.bundleURL?.standardizedFileURL == url.standardizedFileURL
    }

    private static func pinnedApps() -> [(url: URL, bundleID: String?)] {
        dockEntries(key: "persistent-apps").compactMap { entry in
            guard let tile = entry["tile-data"] as? [String: Any],
                  let url = fileURL(from: tile),
                  FileManager.default.fileExists(atPath: url.path) else { return nil }
            return (url, tile["bundle-identifier"] as? String)
        }
    }

    private static func pinnedFolders() -> [DockTile] {
        dockEntries(key: "persistent-others").compactMap { entry in
            let type = entry["tile-type"] as? String
            guard type == "directory-tile" || type == nil,
                  let tile = entry["tile-data"] as? [String: Any],
                  let url = fileURL(from: tile)
            else { return nil }
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
                return nil
            }
            return DockTile(kind: .folder, url: url, bundleID: nil)
        }
    }

    private static func dockEntries(key: String) -> [[String: Any]] {
        let domain = "com.apple.dock" as CFString
        CFPreferencesAppSynchronize(domain)
        return CFPreferencesCopyAppValue(key as CFString, domain) as? [[String: Any]] ?? []
    }

    private static func fileURL(from tileData: [String: Any]) -> URL? {
        guard let file = tileData["file-data"] as? [String: Any],
              let raw = file["_CFURLString"] as? String
        else { return nil }
        return raw.hasPrefix("file://") ? URL(string: raw) : URL(fileURLWithPath: raw)
    }
}
