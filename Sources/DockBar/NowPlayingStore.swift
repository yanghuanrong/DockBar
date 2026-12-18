import AppKit

/// 系统级「正在播放」数据源。
/// macOS 15.4+ 的 mediaremoted 校验调用方权限，第三方 App 进程内直接读 MediaRemote 拿不到数据；
/// 这里复用 vendored 的 ungive/mediaremote-adapter（BSD-3，见 Resources/NowPlaying/UPSTREAM.txt）：
/// 由 Apple 平台二进制 /usr/bin/perl 加载 MediaRemoteAdapter.framework，以 JSON 行流式输出播放信息。
/// 通道失效（系统更新封堵等）时静默降级为「无播放」，不影响其它功能。
final class NowPlayingStore {
    static let shared = NowPlayingStore()

    struct Track {
        var title = ""
        var artist = ""
        var album = ""
        var playing = false
        var bundleIdentifier = ""
        var supportedCommands: [Int: String] = [:] // id -> name
        var artwork: NSImage?
        /// 进度：elapsedTime 对应 timestamp 时刻的已播放秒数，配合 rate 推算当前进度
        var elapsedTime = 0.0
        var duration = 0.0
        var playbackRate = 1.0
        var timestamp: Date?
    }

    var onTrackChanged: ((Track?) -> Void)?

    private(set) var track: Track?

    private var process: Process?
    private var shouldRun = false
    private var state: [String: Any] = [:]
    private var lastArtworkData: Data?
    /// 进度单调平滑：同一首歌内只进不退，吸收播放器在 play/pause 切换瞬间的异常回退上报
    private var currentSongID: String?
    private var smoothedElapsed = 0.0
    private var lastTrackFingerprint = ""
    /// 管道读取按块到达，块边界与换行不对齐；先缓冲，按完整行解析
    private var lineBuffer = Data()
    private var restartWorkItem: DispatchWorkItem?

    // MARK: - 资源路径

    /// App 内路径：Contents/Resources/NowPlaying/{pl, framework}
    /// 开发态回退到仓库 Resources/NowPlaying（swift run 时 Bundle.main 无资源目录）。
    private static func adapterPaths() -> (script: String, framework: String)? {
        let script = "mediaremote-adapter.pl"
        let candidates: [URL?] = [
            Bundle.main.resourceURL?.appendingPathComponent("NowPlaying"),
            FileManager.default.currentDirectoryPath.isEmpty
                ? nil
                : URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Resources/NowPlaying")
        ]
        for base in candidates.compactMap({ $0 }) {
            let pl = URL(fileURLWithPath: base.path).appendingPathComponent(script).path
            let fw = URL(fileURLWithPath: base.path).appendingPathComponent("MediaRemoteAdapter.framework").path
            if FileManager.default.fileExists(atPath: pl),
               FileManager.default.fileExists(atPath: fw + "/MediaRemoteAdapter") {
                return (pl, fw)
            }
        }
        return nil
    }

    static var isAvailable: Bool { adapterPaths() != nil }

    private static let iso8601: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    // MARK: - 生命周期

    func start() {
        guard Self.isAvailable else {
            DebugLog.write("nowPlaying.start skipped: adapter resources missing")
            return
        }
        guard !shouldRun else { return }
        shouldRun = true
        spawnStream()
    }

    func stop() {
        shouldRun = false
        restartWorkItem?.cancel()
        process?.terminate()
        process = nil
        state = [:]
        lastArtworkData = nil
        currentSongID = nil
        smoothedElapsed = 0
        lineBuffer = Data()
        lastTrackFingerprint = ""
        if track != nil {
            track = nil
            onTrackChanged?(nil)
        }
    }

    // MARK: - 播放控制

    /// supportedCommands 里按名字找命令 id 发送（TogglePlayPause / NextTrack / PreviousTrack…）。
    func sendCommand(named name: String) {
        guard let id = track?.supportedCommands.first(where: { $0.value == name })?.key else {
            DebugLog.write("nowPlaying.send missing command: \(name)")
            return
        }
        guard let paths = Self.adapterPaths() else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        p.arguments = [paths.script, paths.framework, "send", String(id)]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
        DispatchQueue.global().async {
            p.waitUntilExit()
            if p.terminationStatus != 0 {
                DebugLog.write("nowPlaying.send \(name) failed: exit=\(p.terminationStatus)")
            }
        }
    }

    // MARK: - stream 进程

    private func spawnStream() {
        guard shouldRun, let paths = Self.adapterPaths() else { return }

        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        p.arguments = [paths.script, paths.framework, "stream", "--debounce=200"]

        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice

        p.terminationHandler = { [weak self] _ in
            guard let self, self.shouldRun else { return }
            DebugLog.write("nowPlaying.stream exited; restart in 3s")
            let item = DispatchWorkItem { [weak self] in
                self?.spawnStream()
            }
            self.restartWorkItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: item)
        }

        do {
            try p.run()
        } catch {
            DebugLog.write("nowPlaying.stream spawn error: \(error)")
            return
        }
        process = p

        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            DispatchQueue.main.async {
                self?.consume(data: data)
            }
        }
        DebugLog.write("nowPlaying.stream spawned pid=\(p.processIdentifier)")
    }

    // MARK: - JSON 解析（diff 模式：payload 增量合并进 state）

    private func consume(data: Data) {
        lineBuffer.append(data)
        // 提取所有完整行；剩余半行留在缓冲区等下一块
        while let range = lineBuffer.range(of: Data([0x0A])) {
            let lineData = lineBuffer.subdata(in: lineBuffer.startIndex..<range.lowerBound)
            lineBuffer.removeSubrange(lineBuffer.startIndex..<range.upperBound)
            guard !lineData.isEmpty else { continue }
            consume(line: String(decoding: lineData, as: UTF8.self))
        }
    }

    private func consume(line: String) {
        guard let data = line.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let payload = object["payload"] as? [String: Any]
        else { return }

        let isDiff = (object["diff"] as? Bool) ?? false
        if isDiff {
            for (key, value) in payload {
                if value is NSNull {
                    state.removeValue(forKey: key)
                } else {
                    state[key] = value
                }
            }
        } else {
            state = payload
        }
        rebuildTrack()
    }

    private func rebuildTrack() {
        // 无键 = 当前没有播放器上报（state 已被空 payload 清空）
        guard let rawTitle = state["title"] as? String, !rawTitle.isEmpty else {
            if track != nil {
                track = nil
                onTrackChanged?(nil)
            }
            return
        }

        let commands: [Int: String]
        if let list = state["supportedCommands"] as? [[String: Any]] {
            commands = Dictionary(uniqueKeysWithValues: list.compactMap { entry in
                guard let id = entry["id"] as? Int, let name = entry["name"] as? String,
                      (entry["enabled"] as? Bool) ?? false
                else { return nil }
                return (id, name)
            })
        } else {
            commands = track?.supportedCommands ?? [:]
        }

        var artwork: NSImage?
        if let data = artworkData() {
            artwork = NSImage(data: data)
        }

        let playingNow = (state["playing"] as? Bool) ?? track?.playing ?? false
        let timestampDate = (state["timestamp"] as? String).flatMap { Self.iso8601.date(from: $0) }
        let rate = (state["playbackRate"] as? NSNumber)?.doubleValue ?? track?.playbackRate ?? 1.0
        let songID = (state["uniqueIdentifier"] as? String) ?? rawTitle

        var estimate = (state["elapsedTime"] as? NSNumber)?.doubleValue ?? track?.elapsedTime ?? 0
        if playingNow, let timestampDate {
            estimate += Date().timeIntervalSince(timestampDate) * rate
        }
        // 单调钳制：同一首歌进度只进不退。播放器在 play/pause 切换瞬间常上报
        // elapsedTime≈0 的异常值（网页播放器尤甚），直接采纳会让光墙跳跃闪动；
        // 切歌（songID 变化）时正常归零。代价：手动倒退 seek 会被忽略到追上为止。
        if songID == currentSongID {
            estimate = max(estimate, smoothedElapsed)
        } else {
            currentSongID = songID
        }
        smoothedElapsed = max(0, estimate)

        let next = Track(
            title: rawTitle,
            artist: state["artist"] as? String ?? "",
            album: state["album"] as? String ?? "",
            playing: playingNow,
            bundleIdentifier: state["bundleIdentifier"] as? String ?? "",
            supportedCommands: commands,
            artwork: artwork,
            elapsedTime: smoothedElapsed,
            duration: (state["duration"] as? NSNumber)?.doubleValue ?? 0,
            playbackRate: rate,
            timestamp: timestampDate
        )
        track = next
        let fingerprint = "\(next.title)|\(next.artist)|\(next.playing)|\(next.artwork != nil)"
        if fingerprint != lastTrackFingerprint {
            lastTrackFingerprint = fingerprint
            DebugLog.write(
                "nowPlaying.track title=\(next.title) artist=\(next.artist) playing=\(next.playing) artwork=\(next.artwork != nil) app=\(next.bundleIdentifier)"
            )
        }
        onTrackChanged?(next)
    }

    /// artworkData 为 base64 文本；只在变化时解码。
    private func artworkData() -> Data? {
        guard let encoded = state["artworkData"] as? String, !encoded.isEmpty else {
            return lastArtworkData
        }
        let data = Data(base64Encoded: encoded)
        if let data, data != lastArtworkData {
            lastArtworkData = data
        }
        return lastArtworkData
    }
}
