import ApplicationServices
import CoreGraphics
import Darwin
import Foundation

/// SkyLight 私有接口（运行时解析）。
enum SkyLightBridge {
    private typealias MainConnectionFn = @convention(c) () -> Int32
    private typealias CopySpacesFn = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?
    private typealias SetFrontFn = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, CGWindowID, UInt32) -> Int32
    private typealias PostEventFn = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, UnsafeMutablePointer<UInt8>) -> Int32
    private typealias GetPSNFn = @convention(c) (pid_t, UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus
    private typealias ActiveSpaceFn = @convention(c) (Int32) -> UInt64
    private typealias CopyManagedDisplaySpacesFn = @convention(c) (Int32) -> Unmanaged<CFArray>?
    private typealias CopyManagedDisplayForSpaceFn = @convention(c) (Int32, UInt64) -> Unmanaged<CFString>?
    private typealias ManagedDisplaySetCurrentSpaceFn = @convention(c) (Int32, CFString, UInt64) -> Void
    private typealias GetWindowFn = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    private typealias CreateWithTokenFn = @convention(c) (CFData) -> Unmanaged<AXUIElement>?

    private static let handle = dlopen(
        "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight",
        RTLD_NOW
    )

    private static func symbol<T>(_ names: [String], as type: T.Type) -> T? {
        for name in names {
            if let p = dlsym(handle, name) ?? dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) {
                return unsafeBitCast(p, to: type)
            }
        }
        return nil
    }

    private static let mainConnection = symbol(["SLSMainConnectionID"], as: MainConnectionFn.self)
    private static let copySpaces = symbol(["SLSCopySpacesForWindows"], as: CopySpacesFn.self)
    private static let activeSpaceFn = symbol(["SLSGetActiveSpace"], as: ActiveSpaceFn.self)
    private static let setFront = symbol(["_SLPSSetFrontProcessWithOptions"], as: SetFrontFn.self)
    private static let postEvent = symbol(["SLPSPostEventRecordTo"], as: PostEventFn.self)
    private static let getPSN = symbol(["GetProcessForPID"], as: GetPSNFn.self)
    private static let copyManagedDisplaySpaces = symbol(
        ["SLSCopyManagedDisplaySpaces"],
        as: CopyManagedDisplaySpacesFn.self
    )
    private static let copyManagedDisplayForSpace = symbol(
        ["SLSCopyManagedDisplayForSpace", "CGSCopyManagedDisplayForSpace"],
        as: CopyManagedDisplayForSpaceFn.self
    )
    private static let managedDisplaySetCurrentSpace = symbol(
        ["SLSManagedDisplaySetCurrentSpace", "CGSManagedDisplaySetCurrentSpace"],
        as: ManagedDisplaySetCurrentSpaceFn.self
    )
    private static let getWindow = symbol(["_AXUIElementGetWindow"], as: GetWindowFn.self)
    private static let createWithToken = symbol(
        ["_AXUIElementCreateWithRemoteToken"],
        as: CreateWithTokenFn.self
    )

    static let isAvailable =
        mainConnection != nil
        && copySpaces != nil
        && setFront != nil
        && activeSpaceFn != nil
        && postEvent != nil
        && getPSN != nil
        && copyManagedDisplayForSpace != nil
        && managedDisplaySetCurrentSpace != nil

    private static var connection: Int32? {
        mainConnection?()
    }

    static func activeSpace() -> UInt64? {
        guard let connection, let activeSpaceFn else { return nil }
        return activeSpaceFn(connection)
    }

    static func spaces(of window: CGWindowID) -> [UInt64] {
        guard let connection, let copySpaces else { return [] }
        return copySpaces(connection, 0x7, [window] as CFArray)?.takeRetainedValue() as? [UInt64] ?? []
    }

    /// 某个 space 所属显示器上，当前正在显示的 space。
    static func currentSpace(onDisplayContaining spaceID: UInt64) -> UInt64? {
        guard let connection, let copyManagedDisplaySpaces else { return nil }
        let displays = copyManagedDisplaySpaces(connection)?.takeRetainedValue() as? [[String: Any]] ?? []
        for display in displays {
            let spaces = display["Spaces"] as? [[String: Any]] ?? []
            let ids = spaces.compactMap { $0["id64"] as? UInt64 }
            guard ids.contains(spaceID) else { continue }
            if let current = display["Current Space"] as? [String: Any] {
                return current["id64"] as? UInt64
            }
        }
        return nil
    }

    /// 把窗口所在显示器切到指定桌面（双屏各自桌面时，只改对应那块屏）。
    @discardableResult
    static func switchToSpace(_ spaceID: UInt64) -> Bool {
        guard let connection,
              let copyManagedDisplayForSpace,
              let managedDisplaySetCurrentSpace,
              let display = copyManagedDisplayForSpace(connection, spaceID)?.takeRetainedValue()
        else { return false }
        managedDisplaySetCurrentSpace(connection, display, spaceID)
        return true
    }

    /// 把指定窗口提到前台（需已在正确桌面时效果最好）。
    static func makeFront(pid: pid_t, window: CGWindowID) -> Bool {
        guard let setFront, let postEvent, let getPSN else { return false }
        var psn = ProcessSerialNumber()
        let userGenerated: UInt32 = 0x200
        guard getPSN(pid, &psn) == noErr, setFront(&psn, window, userGenerated) == 0 else { return false }
        for type: UInt8 in [0x01, 0x02] {
            var record = [UInt8](repeating: 0, count: 0xf8)
            record[0x04] = 0xf8
            record[0x08] = type
            record[0x3a] = 0x10
            record.withUnsafeMutableBytes { raw in
                raw.storeBytes(of: window, toByteOffset: 0x3c, as: UInt32.self)
                for offset in 0x20..<0x30 { raw[offset] = 0xff }
            }
            _ = record.withUnsafeMutableBufferPointer { postEvent(&psn, $0.baseAddress!) }
        }
        return true
    }

    static func windowID(of element: AXUIElement) -> CGWindowID? {
        var id: CGWindowID = 0
        guard let getWindow, getWindow(element, &id) == .success else { return nil }
        return id
    }

    static func element(pid: pid_t, elementID: UInt64) -> AXUIElement? {
        guard let createWithToken else { return nil }
        var token = Data(count: 20)
        token.replaceSubrange(0..<4, with: withUnsafeBytes(of: pid) { Data($0) })
        token.replaceSubrange(8..<12, with: withUnsafeBytes(of: Int32(0x636f636f)) { Data($0) })
        token.replaceSubrange(12..<20, with: withUnsafeBytes(of: elementID) { Data($0) })
        return createWithToken(token as CFData)?.takeRetainedValue()
    }
}
