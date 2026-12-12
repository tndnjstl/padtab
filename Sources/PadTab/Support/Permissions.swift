import AppKit
import ApplicationServices

enum Permissions {
    /// 손쉬운 사용: 앱 전환기(키 가로채기, 창 올리기)에 필요.
    static var accessibility: Bool { AXIsProcessTrusted() }

    static func requestAccessibility() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    /// 화면 기록: 앱 전환기 창 미리보기(썸네일)에만 필요.
    static var screenRecording: Bool { CGPreflightScreenCaptureAccess() }

    static func requestScreenRecording() {
        _ = CGRequestScreenCaptureAccess()
    }

    /// 목록에 예전 서명으로 남은 PadTab 항목을 지운다 (켜져 보여도 실제로는 안 되는 경우).
    /// PadTab 자신의 항목만 지우며, 지운 뒤 다시 요청하면 목록에 새로 올라간다.
    static func resetOwnEntry(_ service: String) {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        task.arguments = ["reset", service, Bundle.main.bundleIdentifier ?? "com.tndnjstl.padtab"]
        try? task.run()
        task.waitUntilExit()
    }

    static func openAccessibilitySettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    }

    static func openScreenRecordingSettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
    }

    private static func open(_ s: String) {
        if let url = URL(string: s) { NSWorkspace.shared.open(url) }
    }
}
