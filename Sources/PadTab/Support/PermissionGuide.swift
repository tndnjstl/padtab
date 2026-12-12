import AppKit
import ApplicationServices
import QuartzCore

enum PermissionKind {
    case accessibility
    case screenRecording

    var title: String { self == .accessibility ? "손쉬운 사용" : "화면 기록" }

    var granted: Bool {
        self == .accessibility ? Permissions.accessibility : Permissions.screenRecording
    }
}

/// 시스템 설정 창 위에 "여기를 켜세요" 를 깜빡여 보여주는 안내.
/// - 시스템 설정 창 위치는 CGWindowList 로 알 수 있다 (권한 불필요)
/// - PadTab 스위치의 정확한 위치는 손쉬운 사용 권한이 있어야 읽을 수 있다
///   → 첫 단계(손쉬운 사용)는 목록 영역 전체를, 그다음(화면 기록)은 스위치 하나를 깜빡인다
final class PermissionGuide {
    static let shared = PermissionGuide()

    var onFinished: ((PermissionKind) -> Void)?
    private(set) var kind: PermissionKind?
    private var overlay: GuideOverlayWindow?
    private var timer: Timer?
    private var startedAt = Date()
    private var lastSearch = Date.distantPast
    private var cachedSwitch: (rect: CGRect, on: Bool)?
    private var doneAt: Date?

    private static let settingsBundleID = "com.apple.systempreferences"

    func start(_ kind: PermissionKind) {
        stop()
        self.kind = kind
        startedAt = Date()
        doneAt = nil
        cachedSwitch = nil

        // 목록에 PadTab 이 올라가도록 시스템에 한 번 요청 (처음이면 시스템 알림이 함께 뜬다)
        switch kind {
        case .accessibility:
            let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
            Permissions.openAccessibilitySettings()
        case .screenRecording:
            _ = CGRequestScreenCaptureAccess()
            Permissions.openScreenRecordingSettings()
        }

        let o = GuideOverlayWindow()
        overlay = o
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer!, forMode: .common)
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        overlay?.orderOut(nil)
        overlay = nil
        kind = nil
    }

    private func tick() {
        guard let kind, let overlay else { return }

        // 끝났으면 잠깐 "완료" 를 보여주고 닫는다
        if let doneAt {
            if Date().timeIntervalSince(doneAt) > 1.6 {
                stop()
                onFinished?(kind)
            }
            return
        }

        guard let settingsFrame = settingsWindowFrame() else {
            // 설정 창이 아직 안 떴거나 사용자가 닫았다
            overlay.orderOut(nil)
            if Date().timeIntervalSince(startedAt) > 30 { stop() }
            return
        }

        // PadTab 스위치 위치 (손쉬운 사용 권한이 있을 때만)
        if Permissions.accessibility, Date().timeIntervalSince(lastSearch) > 0.5 {
            lastSearch = Date()
            cachedSwitch = findPadTabSwitch()
        }

        let switchedOn = cachedSwitch?.on ?? false
        if kind.granted || (kind == .screenRecording && switchedOn) {
            doneAt = Date()
            let message = kind == .screenRecording && !kind.granted
                ? "켜졌습니다 ✓\n'종료 후 다시 열기'를 물으면 눌러주세요"
                : "\(kind.title) 켜짐 ✓"
            overlay.show(target: cachedSwitch?.rect ?? listArea(of: settingsFrame), message: message,
                         success: true, around: settingsFrame)
            return
        }

        if let sw = cachedSwitch {
            overlay.show(target: sw.rect.insetBy(dx: -8, dy: -6),
                         message: "이 스위치를 켜세요\n(이미 켜져 있으면 껐다가 다시 켜기)",
                         success: false, around: settingsFrame)
        } else {
            overlay.show(target: listArea(of: settingsFrame),
                         message: "이 목록에서 'PadTab' 스위치를 켜세요\n켜져 있는데도 안 되면 PadTab 안내 창의\n'PadTab 다시 등록하기' 를 누르세요",
                         success: false, around: settingsFrame)
        }
    }

    // MARK: 시스템 설정 창 찾기

    /// 시스템 설정 창 사각형 (Cocoa 화면 좌표)
    private func settingsWindowFrame() -> CGRect? {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: PermissionGuide.settingsBundleID).first
        else { return nil }
        let pid = app.processIdentifier
        let infos = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]]) ?? []
        var best: CGRect?
        for info in infos {
            guard (info[kCGWindowOwnerPID as String] as? pid_t) == pid,
                  (info[kCGWindowLayer as String] as? Int) == 0,
                  let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let r = CGRect(dictionaryRepresentation: dict), r.width > 300, r.height > 200 else { continue }
            if best == nil || r.width * r.height > best!.width * best!.height { best = r }
        }
        return best.map(Self.cocoaRect)
    }

    /// 오른쪽 내용 영역 중 앱 목록이 있는 부분 (대략)
    private func listArea(of window: CGRect) -> CGRect {
        let sidebar = min(260, window.width * 0.34)
        return CGRect(x: window.minX + sidebar + 16, y: window.minY + 60,
                      width: window.width - sidebar - 32, height: window.height - 60 - 110)
    }

    /// 화면 왼쪽 위 기준(CG/AX) → Cocoa(왼쪽 아래 기준)
    static func cocoaRect(_ r: CGRect) -> CGRect {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? r.maxY
        return CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height)
    }

    // MARK: AX 로 PadTab 스위치 찾기

    private func findPadTabSwitch() -> (rect: CGRect, on: Bool)? {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: PermissionGuide.settingsBundleID).first
        else { return nil }
        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(appElement, 0.3)
        guard let windows = attr(appElement, kAXWindowsAttribute) as? [AXUIElement] else { return nil }
        var budget = 4000
        for w in windows {
            if let label = findLabel(w, depth: 0, budget: &budget) {
                // 이름표에서 위로 올라가며 같은 줄의 스위치를 찾는다
                var node: AXUIElement? = label
                for _ in 0 ..< 5 {
                    guard let current = node else { break }
                    var b = 300
                    if let sw = findSwitch(current, depth: 0, budget: &b), let rect = frame(of: sw) {
                        let on = (attr(sw, kAXValueAttribute) as? NSNumber)?.boolValue ?? false
                        return (PermissionGuide.cocoaRect(rect), on)
                    }
                    node = attr(current, kAXParentAttribute).map { $0 as! AXUIElement }
                }
            }
        }
        return nil
    }

    private func findLabel(_ e: AXUIElement, depth: Int, budget: inout Int) -> AXUIElement? {
        budget -= 1
        guard budget > 0, depth < 30 else { return nil }
        let role = attr(e, kAXRoleAttribute) as? String
        if role == (kAXStaticTextRole as String) || role == (kAXCellRole as String) {
            let texts = [attr(e, kAXValueAttribute), attr(e, kAXTitleAttribute), attr(e, kAXDescriptionAttribute)]
            if texts.contains(where: { ($0 as? String) == "PadTab" }) { return e }
        }
        guard let children = attr(e, kAXChildrenAttribute) as? [AXUIElement] else { return nil }
        for c in children {
            if let found = findLabel(c, depth: depth + 1, budget: &budget) { return found }
        }
        return nil
    }

    private func findSwitch(_ e: AXUIElement, depth: Int, budget: inout Int) -> AXUIElement? {
        budget -= 1
        guard budget > 0, depth < 6 else { return nil }
        let role = attr(e, kAXRoleAttribute) as? String
        let subrole = attr(e, kAXSubroleAttribute) as? String
        if role == (kAXCheckBoxRole as String) || subrole == "AXSwitch" { return e }
        guard let children = attr(e, kAXChildrenAttribute) as? [AXUIElement] else { return nil }
        for c in children {
            if let found = findSwitch(c, depth: depth + 1, budget: &budget) { return found }
        }
        return nil
    }

    private func attr(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
    }

    private func frame(of e: AXUIElement) -> CGRect? {
        guard let p = attr(e, kAXPositionAttribute), let s = attr(e, kAXSizeAttribute) else { return nil }
        var point = CGPoint.zero
        var size = CGSize.zero
        AXValueGetValue(p as! AXValue, .cgPoint, &point)
        AXValueGetValue(s as! AXValue, .cgSize, &size)
        return size.width > 0 ? CGRect(origin: point, size: size) : nil
    }
}

// MARK: - 깜빡이는 안내 창

final class GuideOverlayWindow: NSPanel {
    private let highlight = CALayer()
    private let bubble = NSView()
    private let label = NSTextField(wrappingLabelWithString: "")
    private var lastTarget: CGRect = .zero
    private var lastSuccess: Bool?

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .statusBar
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true  // 아래 시스템 설정을 그대로 누를 수 있게
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]

        let root = NSView()
        root.wantsLayer = true
        contentView = root

        highlight.borderWidth = 4
        highlight.cornerRadius = 12
        root.layer?.addSublayer(highlight)

        bubble.wantsLayer = true
        bubble.layer?.cornerRadius = 12
        bubble.shadow = NSShadow()
        bubble.layer?.shadowOpacity = 0.35
        bubble.layer?.shadowRadius = 8
        label.font = .systemFont(ofSize: 14, weight: .semibold)
        label.textColor = .white
        label.alignment = .left
        bubble.addSubview(label)
        root.addSubview(bubble)
    }

    /// target·around 는 Cocoa 화면 좌표
    func show(target: CGRect, message: String, success: Bool, around: CGRect) {
        guard let screen = NSScreen.screens.first(where: { $0.frame.intersects(around) }) ?? NSScreen.main else { return }
        if frame != screen.frame { setFrame(screen.frame, display: false) }
        orderFrontRegardless()

        let color = success ? NSColor.systemGreen : NSColor.systemOrange
        let local = CGRect(x: target.minX - screen.frame.minX, y: target.minY - screen.frame.minY,
                           width: target.width, height: target.height)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        highlight.frame = local
        highlight.borderColor = color.cgColor
        highlight.backgroundColor = color.withAlphaComponent(0.12).cgColor
        CATransaction.commit()

        if lastSuccess != success {
            lastSuccess = success
            highlight.removeAllAnimations()
            if !success {
                let blink = CABasicAnimation(keyPath: "opacity")
                blink.fromValue = 1
                blink.toValue = 0.15
                blink.duration = 0.5
                blink.autoreverses = true
                blink.repeatCount = .infinity
                highlight.add(blink, forKey: "blink")
            }
        }

        // 말풍선: 설정 창 바깥 오른쪽(자리 없으면 왼쪽), 대상 높이에 맞춤
        label.stringValue = message
        bubble.layer?.backgroundColor = color.cgColor
        let maxW: CGFloat = 300
        let size = label.sizeThatFits(NSSize(width: maxW, height: 400))
        let bw = min(maxW, size.width) + 28, bh = size.height + 22
        let aroundLocal = around.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY)
        var x = aroundLocal.maxX + 14
        if x + bw > screen.frame.width - 8 { x = aroundLocal.minX - bw - 14 }
        if x < 8 { x = max(8, local.midX - bw / 2) }  // 양옆 다 막히면 대상 위
        var y = local.midY - bh / 2
        y = max(8, min(y, screen.frame.height - bh - 8))
        bubble.frame = NSRect(x: x, y: y, width: bw, height: bh)
        label.frame = NSRect(x: 14, y: 11, width: bw - 28, height: size.height)
        lastTarget = target
    }
}
