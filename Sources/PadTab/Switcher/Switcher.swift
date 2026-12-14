import AppKit
import Carbon

/// ⌥⇥(또는 ⌘⇥)로 창을 고르는 전환기. 키 가로채기(CGEventTap)에 손쉬운 사용 권한이 필요하다.
final class Switcher {
    static let shared = Switcher()

    private(set) var isOpen = false
    private(set) var tapActive = false
    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var panel: SwitcherPanel?
    private var view: SwitcherView?
    private var entries: [WindowEntry] = []
    private var selected = 0
    private var showWork: DispatchWorkItem?
    private var permissionTimer: Timer?
    /// 창을 만든 뒤 데스크톱이 바뀌면 다음에 열 때 지금 데스크톱에서 새로 만든다 (새로 만든 데스크톱에 안 뜨는 문제)
    private var spaceChanged = false
    private var spaceObserver: NSObjectProtocol?

    private var settings: Settings { Settings.shared }

    private var triggerFlag: CGEventFlags {
        settings.switcherTrigger == .command ? .maskCommand : .maskAlternate
    }

    // MARK: 켜고 끄기

    /// 권한이 아직 없으면 생길 때까지 2초마다 다시 시도한다.
    func start() {
        FocusHistory.shared.start()
        if spaceObserver == nil {
            spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                self?.spaceChanged = true
            }
        }
        applySystemCommandTab()
        guard tap == nil else { return }
        if !installTap() {
            permissionTimer?.invalidate()
            permissionTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] timer in
                guard let self else { timer.invalidate(); return }
                if !self.settings.switcherEnabled { timer.invalidate(); return }
                if Permissions.accessibility, self.installTap() { timer.invalidate() }
            }
        }
    }

    func stop() {
        FocusHistory.shared.stop()
        permissionTimer?.invalidate()
        permissionTimer = nil
        cancel()
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let runLoopSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes) }
        tap = nil
        runLoopSource = nil
        tapActive = false
        PrivateAPI.setSystemCommandTab(enabled: true)
    }

    /// ⌘⇥ 모드일 때만 시스템 앱 전환기를 끈다.
    func applySystemCommandTab() {
        let takeOver = settings.switcherEnabled && settings.switcherTrigger == .command && tapActive
        PrivateAPI.setSystemCommandTab(enabled: !takeOver)
    }

    private func installTap() -> Bool {
        guard Permissions.accessibility else { return false }
        let mask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue) |
            (1 << CGEventType.flagsChanged.rawValue) | (1 << CGEventType.leftMouseDown.rawValue) |
            (1 << CGEventType.rightMouseDown.rawValue)
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                          options: .defaultTap, eventsOfInterest: CGEventMask(mask),
                                          callback: { _, type, event, _ in
                                              Switcher.shared.handle(type: type, event: event)
                                          }, userInfo: nil) else { return false }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        runLoopSource = source
        tapActive = true
        applySystemCommandTab()
        return true
    }

    // MARK: 키 처리 (이벤트 탭 콜백 — 빨리 끝내야 한다)

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        guard settings.switcherEnabled else { return Unmanaged.passUnretained(event) }

        let flags = event.flags
        let keyCode = Int(event.getIntegerValueField(.keyboardEventKeycode))
        if isOpen { logEvent(type, keyCode, flags) }
        let trigger = triggerFlag
        let otherMods: CGEventFlags = trigger == .maskCommand ? [.maskAlternate, .maskControl] : [.maskCommand, .maskControl]

        switch type {
        case .keyDown:
            if keyCode == kVK_Tab, flags.contains(trigger), flags.intersection(otherMods).isEmpty {
                let back = flags.contains(.maskShift)
                DispatchQueue.main.async {
                    if self.isOpen { self.step(back ? -1 : 1) } else { self.open(reverse: back) }
                }
                return nil
            }
            guard isOpen else { return Unmanaged.passUnretained(event) }
            let shift = flags.contains(.maskShift)
            DispatchQueue.main.async {
                // 수정키가 잠깐 풀렸다 들어온 것(카라비너 등)이면 확정하지 않고 계속 고른다
                self.pendingCommit?.cancel(); self.pendingCommit = nil
                self.handleKeyWhileOpen(keyCode, shift: shift)
            }
            return nil
        case .keyUp:
            if isOpen || (keyCode == kVK_Tab && flags.contains(trigger)) { return nil }
            return Unmanaged.passUnretained(event)
        case .flagsChanged:
            // 기본: 수정키를 떼면 그 창으로. 고정 모드면 목록을 그대로 둔다
            // 단, 다른 키를 누를 때 수정키가 잠깐 풀렸다 다시 눌리는 경우(카라비너 등)가 있어
            // 바로 확정하지 않고 잠깐 기다린 뒤 실제 키보드 상태로 다시 확인한다
            if isOpen, !flags.contains(trigger), !settings.switcherStayOpen {
                DispatchQueue.main.async {
                    self.pendingCommit?.cancel()
                    let work = DispatchWorkItem { [weak self] in
                        guard let self, self.isOpen else { return }
                        self.pendingCommit = nil
                        if CGEventSource.flagsState(.combinedSessionState).contains(self.triggerFlag) { return }
                        self.commit()
                    }
                    self.pendingCommit = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: work)
                }
            } else if isOpen, flags.contains(trigger) {
                DispatchQueue.main.async { self.pendingCommit?.cancel(); self.pendingCommit = nil }
            }
            return Unmanaged.passUnretained(event)
        case .leftMouseDown, .rightMouseDown:
            // 고정 모드에서 목록 바깥을 누르면 닫기
            if isOpen {
                let p = event.location  // 화면 왼쪽 위 기준
                DispatchQueue.main.async {
                    guard let panel = self.panel, panel.isVisible else { return }
                    let f = PermissionGuide.cocoaRect(CGRect(origin: p, size: CGSize(width: 1, height: 1)))
                    if !panel.frame.contains(f.origin) { self.cancel() }
                }
            }
            return Unmanaged.passUnretained(event)
        default:
            return Unmanaged.passUnretained(event)
        }
    }

    private func handleKeyWhileOpen(_ keyCode: Int, shift: Bool = false) {
        switch keyCode {
        case kVK_Tab: step(shift ? -1 : 1)
        case kVK_Escape: cancel()
        case kVK_Return, kVK_ANSI_KeypadEnter, kVK_Space: commit()
        case kVK_LeftArrow: showNow(); step(-1)
        case kVK_RightArrow: showNow(); step(1)
        case kVK_UpArrow: showNow(); moveRow(-1)
        case kVK_DownArrow: showNow(); moveRow(1)
        case kVK_ANSI_W: act { WindowInventory.close($0) }
        case kVK_ANSI_M: act { WindowInventory.minimize($0) }
        case kVK_ANSI_Q: act { WindowInventory.quit($0) }
        case kVK_ANSI_H: act { WindowInventory.hideApp($0) }
        default: break
        }
    }

    // MARK: 열기·이동·확정

    func open(reverse: Bool) {
        guard !isOpen else { return }
        if LaunchpadController.shared.isShown { LaunchpadController.shared.hide(launching: true) }
        entries = WindowInventory.build(appMode: settings.switcherAppMode,
                                        includeMinimized: settings.switcherIncludeMinimized)
        guard !entries.isEmpty else { return }
        isOpen = true
        selected = entries.count > 1 ? (reverse ? entries.count - 1 : 1) : 0

        // 빨리 손을 떼면 화면 없이 바로 전환 (깜빡임 방지)
        let work = DispatchWorkItem { [weak self] in self?.showPanel() }
        showWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (settings.switcherStayOpen ? 0 : 0.12), execute: work)

        if settings.switcherThumbnails {
            let ids = entries.compactMap(\.windowID)
            Thumbnails.capture(ids: ids, maxSize: CGSize(width: 216, height: 148)) { [weak self] id, image in
                self?.view?.updateThumbnail(windowID: id, image: image)
            }
        }
    }

    /// 위·아래 줄로 (끝 줄에서는 멈춤)
    private func moveRow(_ dir: Int) {
        guard isOpen, !entries.isEmpty else { return }
        let perRow = max(1, view?.perRow ?? 1)
        let target = selected + dir * perRow
        if target >= 0 && target < entries.count {
            selected = target
        } else if dir > 0 {
            // 아래 줄이 짧으면 그 줄 마지막으로
            let lastRowStart = (entries.count - 1) / perRow * perRow
            if selected < lastRowStart { selected = entries.count - 1 }
        }
        view?.selected = selected
    }

    /// 수정키를 뗀 뒤 확정 대기
    private var pendingCommit: DispatchWorkItem?

    /// 진단: `defaults write com.tndnjstl.padtab switcherLog -bool true` 이면
    /// 목록이 떠 있는 동안 들어온 키 신호를 ~/Library/Logs/PadTab/switcher.log 에 남긴다
    private func logEvent(_ type: CGEventType, _ keyCode: Int, _ flags: CGEventFlags) {
        guard UserDefaults.standard.bool(forKey: "switcherLog") else { return }
        let name: String
        switch type {
        case .keyDown: name = "키누름"
        case .keyUp: name = "키뗌"
        case .flagsChanged: name = "수정키변화"
        default: name = "기타(\(type.rawValue))"
        }
        var mods: [String] = []
        if flags.contains(.maskAlternate) { mods.append("⌥") }
        if flags.contains(.maskCommand) { mods.append("⌘") }
        if flags.contains(.maskControl) { mods.append("⌃") }
        if flags.contains(.maskShift) { mods.append("⇧") }
        if flags.contains(.maskSecondaryFn) { mods.append("fn") }
        let hw = CGEventSource.flagsState(.hidSystemState).contains(triggerFlag) ? "실제⌥눌림" : "실제⌥안눌림"
        let line = String(format: "%.3f %@ 키=%d 수정키=%@ %@\n", Date().timeIntervalSince1970, name, keyCode,
                          mods.joined(), hw)
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/PadTab")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("switcher.log")
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close() }
        else { try? Data(line.utf8).write(to: url) }
    }

    /// 지연 표시 대기 중이면 바로 띄운다
    private func showNow() {
        guard isOpen, let work = showWork, !work.isCancelled else { return }
        work.cancel()
        showWork = nil
        showPanel()
    }

    func step(_ delta: Int) {
        guard isOpen, !entries.isEmpty else { return }
        let n = entries.count
        selected = ((selected + delta) % n + n) % n
        view?.selected = selected
    }

    func commit() {
        guard isOpen else { return }
        let entry = selected < entries.count ? entries[selected] : nil
        close()
        if let entry { WindowInventory.focus(entry) }
    }

    func cancel() {
        guard isOpen else { return }
        close()
    }

    private func close() {
        pendingCommit?.cancel()
        pendingCommit = nil
        isOpen = false
        showWork?.cancel()
        showWork = nil
        panel?.orderOut(nil)
    }

    private func act(_ action: @escaping (WindowEntry) -> Void) {
        guard selected < entries.count else { return }
        action(entries[selected])
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, self.isOpen else { return }
            self.entries = WindowInventory.build(appMode: self.settings.switcherAppMode,
                                                 includeMinimized: self.settings.switcherIncludeMinimized)
            if self.entries.isEmpty { self.cancel(); return }
            self.selected = min(self.selected, self.entries.count - 1)
            self.showPanel()
        }
    }

    private func showPanel(retry: Bool = true) {
        guard isOpen else { return }
        if spaceChanged, let old = panel, !old.isVisible {
            old.close()
            panel = nil
            view = nil
        }
        spaceChanged = false
        if panel == nil {
            let p = SwitcherPanel()
            let v = SwitcherView(frame: .zero)
            v.onHover = { [weak self] i in self?.selected = i; self?.view?.selected = i }
            v.onClick = { [weak self] i in self?.selected = i; self?.commit() }
            p.contentView = v
            panel = p
            view = v
        }
        guard let panel, let view else { return }
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        guard let screen else { return }
        view.showThumbnails = settings.switcherThumbnails
        view.entries = entries
        let size = view.preferredSize(maxWidth: screen.visibleFrame.width * 0.9)
        view.selected = selected
        let origin = NSPoint(x: screen.frame.midX - size.width / 2, y: screen.frame.midY - size.height / 2)
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        view.needsLayout = true
        panel.orderFrontRegardless()
        // 그래도 다른 데스크톱에 떴으면 지금 데스크톱에서 새로 만들어 한 번 더
        if retry, !panel.isOnActiveSpace {
            panel.orderOut(nil)
            panel.close()
            self.panel = nil
            self.view = nil
            showPanel(retry: false)
        }
    }

    // 시험용: PadTab --debug "sw-key 125" → 열린 목록에 키를 넣은 것처럼
    func debugKey(_ keyCode: Int) { handleKeyWhileOpen(keyCode) }
    var debugSelected: Int { selected }

    /// 시험용: 지금 목록과 실제 포커스 상태를 파일로
    func debugDump(_ tag: String) {
        var lines = ["[\(tag)] 열림=\(isOpen) 선택=\(selected)"]
        for (i, e) in entries.enumerated() {
            lines.append("  \(i) \(e.appName) | \(e.displayTitle.prefix(40)) | wid=\(e.windowID.map(String.init) ?? "-")")
        }
        let sys = AXUIElementCreateSystemWide()
        var app: CFTypeRef?
        if AXUIElementCopyAttributeValue(sys, kAXFocusedApplicationAttribute as CFString, &app) == .success, let app {
            let a = app as! AXUIElement
            var pid: pid_t = 0; AXUIElementGetPid(a, &pid)
            var win: CFTypeRef?
            var title = "-", wid = "-"
            if AXUIElementCopyAttributeValue(a, kAXFocusedWindowAttribute as CFString, &win) == .success, let win {
                let w = win as! AXUIElement
                title = WindowInventory.stringAttr(w, kAXTitleAttribute) ?? "-"
                wid = PrivateAPI.windowID(of: w).map(String.init) ?? "-"
            }
            lines.append("  실제포커스: \(NSRunningApplication(processIdentifier: pid)?.localizedName ?? "?") | \(title.prefix(40)) | wid=\(wid)")
        }
        lines.append("  맨앞앱(NSWorkspace): \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "?")")
        let url = URL(fileURLWithPath: "/tmp/padtab-sw.txt")
        let text = lines.joined(separator: "\n") + "\n"
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(Data(text.utf8)); try? h.close() }
        else { try? Data(text.utf8).write(to: url) }
    }
}
