import CoreFoundation
import Foundation

/// 通过 LaunchServices 私有接口读取其它 App 的 Dock 角标（StatusLabel）。
enum DockBadgeStore {
    private typealias ASN = CFTypeRef
    private typealias CopyRunningArrayFn = @convention(c) (UInt32) -> Unmanaged<CFArray>?
    private typealias CopyAppInfoFn = @convention(c) (UInt32, CFTypeRef, CFString?) -> Unmanaged<CFDictionary>?

    private static let sessionID = UInt32(bitPattern: Int32(-2)) // kLSDefaultSessionID

    private static let coreServices = CFBundleGetBundleWithIdentifier("com.apple.CoreServices" as CFString)

    private static let copyRunning: CopyRunningArrayFn? = {
        guard let bundle = coreServices,
              let ptr = CFBundleGetFunctionPointerForName(bundle, "_LSCopyRunningApplicationArray" as CFString)
        else { return nil }
        return unsafeBitCast(ptr, to: CopyRunningArrayFn.self)
    }()

    private static let copyInfo: CopyAppInfoFn? = {
        guard let bundle = coreServices,
              let ptr = CFBundleGetFunctionPointerForName(bundle, "_LSCopyApplicationInformation" as CFString)
        else { return nil }
        return unsafeBitCast(ptr, to: CopyAppInfoFn.self)
    }()

    static var isAvailable: Bool { copyRunning != nil && copyInfo != nil }

    /// bundleID → 角标文案（如 "3"、"!"）。
    static func badgesByBundleID() -> [String: String] {
        guard let copyRunning, let copyInfo,
              let asns = copyRunning(sessionID)?.takeRetainedValue() as? [ASN]
        else { return [:] }

        var result: [String: String] = [:]
        for asn in asns {
            guard let info = copyInfo(sessionID, asn, nil)?.takeRetainedValue() as? [String: Any],
                  let status = info["StatusLabel"] as? [String: Any],
                  let label = status["label"] as? String,
                  !label.isEmpty
            else { continue }

            let bundleID =
                (info["CFBundleIdentifier"] as? String)
                ?? (info["BundleIdentifier"] as? String)
                ?? (info["ApplicationBundleIdentifier"] as? String)
            guard let bundleID, !bundleID.isEmpty else { continue }
            result[bundleID] = label
        }
        return result
    }
}
