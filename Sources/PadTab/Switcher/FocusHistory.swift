import AppKit
import ApplicationServices

/// AltTab 처럼 "최근에 포커스를 받은 순서"를 기억한다.
/// 앱이 바뀔 때와 0.5초마다 맨 앞 앱의 포커스 창을 확인해 맨 앞으로 올린다 (가볍다: AX 호출 한두 번).
final class FocusHistory {
    static let shared = FocusHistory()

    /// 최근 것이 앞
    private(set) var order: [CGWindowID] = []
    private var timer: Timer?
    private var observer: NSObjectProtocol?

    func start() {
        guard timer == nil else { return }
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { self?.record() }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.record() }
        record()
    }

    func stop() {
        timer?.invalidate(); timer = nil
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        observer = nil
    }

    func touch(_ wid: CGWindowID) {
        if order.first == wid { return }
        order.removeAll { $0 == wid }
        order.insert(wid, at: 0)
        if order.count > 300 { order.removeLast(order.count - 300) }
    }

    func rank(_ wid: CGWindowID?) -> Int? {
        guard let wid else { return nil }
        return order.firstIndex(of: wid)
    }

    private func record() {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              app.activationPolicy == .regular else { return }
        let el = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(el, 0.1)
        var win: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXFocusedWindowAttribute as CFString, &win) == .success,
              let win, let wid = PrivateAPI.windowID(of: win as! AXUIElement) else { return }
        touch(wid)
    }
}
