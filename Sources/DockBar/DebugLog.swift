import Foundation

enum DebugLog {
    // 旧路径 ~/Documents/project/lear/TouchBar/build/ 已随项目改名而不存在，
    // 日志一直被静默丢弃。改写到固定的 Application Support 目录，写入前确保目录存在。
    private static let directory = (NSHomeDirectory() as NSString)
        .appendingPathComponent("Library/Application Support/DockBar")
    private static let path = (directory as NSString).appendingPathComponent("dockbar-debug.log")
    private static let queue = DispatchQueue(label: "com.yanghuanrong.dockbar.log")

    static func write(_ message: String) {
        let line = "\(ISO8601DateFormatter().string(from: Date()))  \(message)\n"
        queue.async {
            let fileManager = FileManager.default
            try? fileManager.createDirectory(atPath: directory, withIntermediateDirectories: true)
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
}
