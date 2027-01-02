import Foundation

enum DebugLog {
    // 旧路径 ~/Documents/project/lear/TouchBar/build/ 已随项目改名而不存在，
    // 日志一直被静默丢弃。改写到固定的 Application Support 目录，写入前确保目录存在。
    private static let directory = (NSHomeDirectory() as NSString)
        .appendingPathComponent("Library/Application Support/DockBar")
    private static let path = (directory as NSString).appendingPathComponent("dockbar-debug.log")
    private static let backupPath = (directory as NSString).appendingPathComponent("dockbar-debug.log.old")
    private static let maxBytes: UInt64 = 2 * 1024 * 1024
    private static let queue = DispatchQueue(label: "com.yanghuanrong.dockbar.log")
    private static var writeCount = 0

    static func write(_ message: String) {
        let line = "\(ISO8601DateFormatter().string(from: Date()))  \(message)\n"
        queue.async {
            let fileManager = FileManager.default
            try? fileManager.createDirectory(atPath: directory, withIntermediateDirectories: true)

            writeCount += 1
            if writeCount == 1 || writeCount % 64 == 0 {
                rotateIfNeeded(fileManager: fileManager)
            }

            let url = URL(fileURLWithPath: path)
            let data = Data(line.utf8)
            if fileManager.fileExists(atPath: path) {
                if let handle = try? FileHandle(forWritingTo: url) {
                    defer { try? handle.close() }
                    _ = try? handle.seekToEnd()
                    try? handle.write(contentsOf: data)
                }
            } else {
                try? data.write(to: url)
            }
            fputs(line, stderr)
        }
    }

    private static func rotateIfNeeded(fileManager: FileManager) {
        guard let attrs = try? fileManager.attributesOfItem(atPath: path),
              let size = attrs[.size] as? UInt64,
              size >= maxBytes
        else { return }
        try? fileManager.removeItem(atPath: backupPath)
        try? fileManager.moveItem(atPath: path, toPath: backupPath)
    }
}
