import Foundation

enum DebugLog {
    private static let path = (NSHomeDirectory() as NSString)
        .appendingPathComponent("Documents/project/lear/TouchBar/build/touchbar-debug.log")
    private static let queue = DispatchQueue(label: "com.yanghuanrong.touchbar.log")

    static func write(_ message: String) {
        let line = "\(ISO8601DateFormatter().string(from: Date()))  \(message)\n"
        queue.async {
            let url = URL(fileURLWithPath: path)
            let data = Data(line.utf8)
            if FileManager.default.fileExists(atPath: path) {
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
