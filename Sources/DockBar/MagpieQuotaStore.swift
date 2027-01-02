import Foundation

struct MagpieQuotaWindow: Equatable {
    var name: String
    var shortLabel: String
    var used: Double
    var remaining: Double
    var aside: Bool
    var isText: Bool
    var display: String?
}

/// Magpie 里一条额度（一个平台账号），可含多个窗口（5h / 7d / Weekly…）。
struct MagpieQuotaEntry: Equatable {
    var key: String
    var provider: String
    var displayName: String
    var user: String
    var plan: String
    var windows: [MagpieQuotaWindow]
    var balanceText: String?
    var active: Bool

    var primaryRemaining: Double? {
        windows.first(where: { !$0.isText })?.remaining ?? windows.first?.remaining
    }
}

final class MagpieQuotaStore {
    static let shared = MagpieQuotaStore()

    private let queue = DispatchQueue(label: "com.yanghuanrong.dockbar.magpie-quota")
    private var cached: [MagpieQuotaEntry] = []
    private var lastFetchAt = Date.distantPast

    private var quotasURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/magpie/quotas.json")
    }

    func refresh(force: Bool = false, completion: (([MagpieQuotaEntry]) -> Void)? = nil) {
        queue.async {
            let now = Date()
            if !force, now.timeIntervalSince(self.lastFetchAt) < 5 {
                // 缓存命中也要按当前 Settings.quotaOrderKeys 重排：
                // 设置面板改顺序后走 force:false 刷新，返回旧序会让 Touch Bar 排序“失效”。
                let snap = Settings.orderedQuotaEntries(self.cached)
                DispatchQueue.main.async { completion?(snap) }
                return
            }

            // 网关带 remaining，优先；失败再读本地全量文件。
            // 网关成功时不再合并本地——两边 key 形态不同，合并会重复同一平台。
            var entries = self.loadFromGateway()
            if entries.isEmpty {
                entries = self.loadFromQuotasFile()
            }

            let activeUsers = Set(
                self.loadFromCLI()
                    .filter(\.active)
                    .map { "\($0.provider.lowercased())|\($0.user.lowercased())" }
            )
            if !activeUsers.isEmpty {
                entries = entries.map { entry in
                    var copy = entry
                    let key = "\(entry.provider.lowercased())|\(entry.user.lowercased())"
                    copy.active = activeUsers.contains(key) || (entry.user.isEmpty && entry.active)
                    return copy
                }
            }

            entries = self.sortEntries(entries)
            self.cached = entries
            self.lastFetchAt = now
            let summary = entries.map { e in
                let wins = e.windows.map { "\($0.shortLabel):used\($0.used.rounded())" }.joined(separator: ",")
                return "\(e.provider)[\(wins)]"
            }.joined(separator: " ")
            DebugLog.write("MagpieQuotaStore.refresh count=\(entries.count) \(summary)")
            DispatchQueue.main.async { completion?(entries) }
        }
    }

    // MARK: - Loaders

    private func loadFromQuotasFile() -> [MagpieQuotaEntry] {
        guard let data = try? Data(contentsOf: quotasURL),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [] }

        var result: [MagpieQuotaEntry] = []
        for (key, value) in root {
            guard let dict = value as? [String: Any] else { continue }
            let quota = (dict["quota"] as? [String: Any]) ?? dict
            result.append(parseQuota(key: key, quota: quota))
        }
        return result
    }

    private func loadFromGateway() -> [MagpieQuotaEntry] {
        guard let url = URL(string: "http://127.0.0.1:3425/v1/magpie/quotas") else { return [] }
        var request = URLRequest(url: url, timeoutInterval: 1.5)
        request.httpMethod = "GET"
        let sema = DispatchSemaphore(value: 0)
        var payload: Data?
        URLSession.shared.dataTask(with: request) { data, _, _ in
            payload = data
            sema.signal()
        }.resume()
        _ = sema.wait(timeout: .now() + 2)
        guard let data = payload,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = root["data"] as? [[String: Any]]
        else { return [] }

        return list.enumerated().map { index, row in
            let provider = (row["provider"] as? String) ?? (row["agent"] as? String) ?? "unknown"
            let user = row["user"] as? String ?? ""
            let plan = row["plan"] as? String ?? ""
            let balance = row["balance"] as? String ?? ""
            // 同 provider 可有多条（如 zai plan + balance），必须生成稳定唯一 key
            let key: String
            if !user.isEmpty {
                key = "\(provider)/\(user)"
            } else if !plan.isEmpty {
                key = "\(provider)/plan:\(plan)"
            } else if !balance.isEmpty {
                key = "\(provider)/balance:\(balance)"
            } else {
                key = "\(provider)/#\(index)"
            }
            var quota = row
            quota["provider"] = provider
            if quota["name"] == nil {
                quota["name"] = provider
            }
            return parseQuota(key: key, quota: quota, active: (row["active"] as? Bool) ?? false)
        }
    }

    private func loadFromCLI() -> [MagpieQuotaEntry] {
        let process = Process()
        let localBin = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/bin/magpie")
        if FileManager.default.isExecutableFile(atPath: localBin.path) {
            process.executableURL = localBin
            process.arguments = ["accounts", "--json"]
        } else {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = ["magpie", "accounts", "--json"]
        }
        process.environment = ProcessInfo.processInfo.environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice

        // 并发读取 stdout 并配合超时终止，避免输出超 64KB 管道缓冲死锁或子进程挂起阻塞刷新队列
        let readGroup = DispatchGroup()
        var data = Data()
        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            data = pipe.fileHandleForReading.readDataToEndOfFile()
            readGroup.leave()
        }

        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        do {
            try process.run()
        } catch {
            try? pipe.fileHandleForWriting.close()
            _ = readGroup.wait(timeout: .now() + 0.5)
            return []
        }

        if done.wait(timeout: .now() + 3) == .timedOut {
            if process.isRunning { process.terminate() }
            _ = done.wait(timeout: .now() + 0.5)
            _ = readGroup.wait(timeout: .now() + 0.5)
            DebugLog.write("MagpieQuotaStore.cli timeout")
            return []
        }
        _ = readGroup.wait(timeout: .now() + 1)
        guard process.terminationStatus == 0,
              let root = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else { return [] }

        return root.map { row in
            let agent = row["agent"] as? String ?? ""
            let user = row["user"] as? String ?? ""
            var quota = row
            quota["provider"] = agent
            quota["name"] = agent
            return parseQuota(
                key: "\(agent)/\(user)",
                quota: quota,
                active: (row["active"] as? Bool) ?? false
            )
        }
    }

    private func parseQuota(key: String, quota: [String: Any], active: Bool = false) -> MagpieQuotaEntry {
        let provider = (quota["provider"] as? String)
            ?? key.split(separator: "/").first.map(String.init)
            ?? key
        let user = (quota["user"] as? String)
            ?? key.split(separator: "/").dropFirst().joined(separator: "/")
        let displayName = quota["name"] as? String ?? provider
        let plan = quota["plan"] as? String ?? ""
        let rawWindows = quota["windows"] as? [[String: Any]] ?? []
        let windows = rawWindows.compactMap(Self.parseWindow)
            .filter { !$0.isText } // 跳过纯文案额度（如 On-demand $0.00）
        let balance = quota["balance"] as? String
        return MagpieQuotaEntry(
            key: key,
            provider: provider,
            displayName: displayName,
            user: user,
            plan: plan,
            windows: windows,
            balanceText: balance,
            active: active
        )
    }

    private static func parseWindow(_ window: [String: Any]) -> MagpieQuotaWindow? {
        let name = window["name"] as? String ?? ""
        guard !name.isEmpty else { return nil }
        let used: Double
        if let u = window["used"] as? Double {
            used = u
        } else if let u = window["used"] as? Int {
            used = Double(u)
        } else {
            used = 0
        }
        let remaining: Double
        if let r = window["remaining"] as? Double {
            remaining = r
        } else if let r = window["remaining"] as? Int {
            remaining = Double(r)
        } else {
            remaining = max(0, 100 - used)
        }
        return MagpieQuotaWindow(
            name: name,
            shortLabel: shortWindowLabel(name),
            used: used,
            remaining: remaining,
            aside: (window["aside"] as? Bool) ?? false,
            isText: (window["text"] as? Bool) ?? false,
            display: window["display"] as? String
        )
    }

    static func shortWindowLabel(_ name: String) -> String {
        let n = name.lowercased()
        if n.contains("5 hour") { return "5h" }
        if n.contains("7 day") { return "7d" }
        if n == "weekly" || n.contains("week") { return "Wk" }
        if n.contains("month") { return "Mo" }
        if n.contains("cursor model") { return "CM" }
        if n.contains("other model") { return "OM" }
        if n.contains("grok") { return "Gk" }
        if n.contains("total") { return "Tot" }
        if n.contains("day") { return "D" }
        if n.contains("hour") { return "H" }
        return String(name.prefix(3))
    }

    private func sortEntries(_ entries: [MagpieQuotaEntry]) -> [MagpieQuotaEntry] {
        let baseline = entries.sorted { a, b in
            if a.active != b.active { return a.active && !b.active }
            if a.provider != b.provider { return a.provider < b.provider }
            return a.user < b.user
        }
        return Settings.orderedQuotaEntries(baseline)
    }
}
