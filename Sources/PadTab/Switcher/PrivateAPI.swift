import AppKit
import ApplicationServices

/// 창 하나를 정확히 앞으로 가져오는 데 필요한 비공개 함수들 (AltTab 과 같은 방식).
/// 없으면 공개 API(앱 활성화 + AX 올리기)로 대신한다.
enum PrivateAPI {
    private static let skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW)

    private typealias AXGetWindowFn = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    private typealias GetPSNFn = @convention(c) (pid_t, UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus
    private typealias SetFrontFn = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, CGWindowID, UInt32) -> CGError
    private typealias PostEventFn = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, UnsafeMutablePointer<UInt8>) -> CGError
    private typealias SymbolicHotKeyFn = @convention(c) (Int32, Bool) -> CGError

    private static func symbol<T>(_ name: String, _ type: T.Type) -> T? {
        let handle = UnsafeMutableRawPointer(bitPattern: -2)  // RTLD_DEFAULT
        if let s = dlsym(handle, name) { return unsafeBitCast(s, to: type) }
        if let sl = skyLight, let s = dlsym(sl, name) { return unsafeBitCast(s, to: type) }
        return nil
    }

    private static let axGetWindow = symbol("_AXUIElementGetWindow", AXGetWindowFn.self)
    private static let getPSN = symbol("GetProcessForPID", GetPSNFn.self)
    private static let setFront = symbol("_SLPSSetFrontProcessWithOptions", SetFrontFn.self)
    private static let postEvent = symbol("SLPSPostEventRecordTo", PostEventFn.self)
    private static let setSymbolicHotKey = symbol("CGSSetSymbolicHotKeyEnabled", SymbolicHotKeyFn.self)

    static func windowID(of element: AXUIElement) -> CGWindowID? {
        guard let axGetWindow else { return nil }
        var id: CGWindowID = 0
        return axGetWindow(element, &id) == .success && id != 0 ? id : nil
    }

    /// 특정 창을 맨 앞·키 창으로
    static func focus(pid: pid_t, windowID: CGWindowID) -> Bool {
        guard let getPSN, let setFront, let postEvent else { return false }
        var psn = ProcessSerialNumber()
        guard getPSN(pid, &psn) == noErr else { return false }
        guard setFront(&psn, windowID, 0x200) == .success else { return false }  // userGenerated
        var bytes = [UInt8](repeating: 0, count: 0xF8)
        bytes[0x04] = 0xF8
        bytes[0x3A] = 0x10
        var wid = windowID
        withUnsafeBytes(of: &wid) { raw in
            for k in 0 ..< 4 { bytes[0x3C + k] = raw[k] }
        }
        for k in 0 ..< 0x10 { bytes[0x20 + k] = 0xFF }
        bytes[0x08] = 0x01
        _ = postEvent(&psn, &bytes)
        bytes[0x08] = 0x02
        _ = postEvent(&psn, &bytes)
        return true
    }

    /// 시스템 ⌘⇥ / ⌘⇧⇥ 켜고 끄기 (⌘⇥ 를 PadTab 이 대신 쓸 때)
    static func setSystemCommandTab(enabled: Bool) {
        guard let setSymbolicHotKey else { return }
        _ = setSymbolicHotKey(1, enabled)  // ⌘⇥
        _ = setSymbolicHotKey(2, enabled)  // ⌘⇧⇥
    }
}
