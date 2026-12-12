import AppKit
import Combine
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem?
    private var cancellables = Set<AnyCancellable>()
    private let settings = Settings.shared
    private let launchpadHotKeyID: UInt32 = 1

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 다른 프로세스에서 오는 명령 (PadTab --toggle 등)
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(remoteCommand(_:)), name: RemoteCommand.notificationName, object: nil)

        // 잠자기에서 깨면 트랙패드 감지를 다시 건다
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil)

        LaunchpadController.shared.prepare()
        applySettings()

        // 설정이 바뀌면 조금 모아서 반영
        settings.objectWillChange
            .debounce(for: .milliseconds(150), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                self?.applySettings()
                LaunchpadController.shared.settingsChanged()
            }
            .store(in: &cancellables)

        // 처음 실행: 로그인 시 자동 실행을 기본으로 켠다 (설정에서 끌 수 있음)
        let d = UserDefaults.standard
        if !d.bool(forKey: "didFirstRun") {
            d.set(true, forKey: "didFirstRun")
            try? SMAppService.mainApp.register()
        }

        // 권한이 꺼져 있으면 안내 창 (시스템 설정 위치로 이동 + 켤 곳 깜빡임)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            OnboardingWindowController.shared.showIfNeeded()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        Switcher.shared.stop()  // 시스템 ⌘⇥ 원래대로
        PinchDetector.shared.stop()
        LaunchpadController.shared.store.save()
    }

    /// Dock 의 PadTab 아이콘을 누르거나 Finder 에서 다시 열면 런치패드를 연다
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        LaunchpadController.shared.toggle()
        return false
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            if let command = RemoteCommand.fromURL(url) { run(command) }
        }
    }

    // MARK: 설정 반영

    private func applySettings() {
        // 메뉴 막대
        if settings.showMenuBarIcon {
            if statusItem == nil { makeStatusItem() }
        } else if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }

        // 단축키
        HotKeyCenter.shared.register(id: launchpadHotKeyID, spec: settings.launchpadHotKey) {
            LaunchpadController.shared.toggle()
        }

        // 오므리기
        let pinch = PinchDetector.shared
        pinch.fingers = settings.pinchFingers
        pinch.sensitivity = settings.pinchSensitivity
        pinch.onPinchIn = { [weak self] in
            guard self?.settings.pinchEnabled == true else { return }
            LaunchpadController.shared.show()
        }
        pinch.onSpreadOut = { [weak self] in
            guard let self, self.settings.pinchEnabled, self.settings.spreadToClose else { return }
            LaunchpadController.shared.hide()
        }
        if settings.pinchEnabled { pinch.start() } else { pinch.stop() }

        // 앱 전환기
        if settings.switcherEnabled {
            Switcher.shared.start()
            Switcher.shared.applySystemCommandTab()
        } else {
            Switcher.shared.stop()
        }
    }

    // MARK: 메뉴 막대

    private func makeStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "square.grid.3x3.fill", accessibilityDescription: "PadTab")
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let open = NSMenuItem(title: "런치패드 열기", action: #selector(toggleLaunchpad), keyEquivalent: "")
        if let spec = settings.launchpadHotKey { open.title += "    \(spec.display)" }
        open.target = self
        menu.addItem(open)
        let prefs = NSMenuItem(title: "설정…", action: #selector(openSettings), keyEquivalent: ",")
        prefs.target = self
        menu.addItem(prefs)
        menu.addItem(.separator())

        let ax = NSMenuItem(title: (Permissions.accessibility ? "✓ " : "⚠︎ ") + "손쉬운 사용 권한 (앱 전환)",
                            action: #selector(openAccessibility), keyEquivalent: "")
        ax.target = self
        menu.addItem(ax)
        let sr = NSMenuItem(title: (Permissions.screenRecording ? "✓ " : "– ") + "화면 기록 권한 (창 미리보기)",
                            action: #selector(openScreenRecording), keyEquivalent: "")
        sr.target = self
        menu.addItem(sr)
        let gesture = NSMenuItem(title: (PinchDetector.shared.running ? "✓ " : "– ") +
                                 "오므리기 제스처 (\(settings.pinchFingers)손가락)",
                                 action: #selector(openSettings), keyEquivalent: "")
        gesture.target = self
        menu.addItem(gesture)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "PadTab 종료", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
    }

    @objc private func toggleLaunchpad() { LaunchpadController.shared.toggle() }
    @objc private func openSettings() { SettingsWindowController.shared.show() }
    @objc private func openAccessibility() { OnboardingWindowController.shared.show() }
    @objc private func openScreenRecording() { OnboardingWindowController.shared.show() }

    @objc private func didWake() {
        if settings.pinchEnabled { PinchDetector.shared.restart() }
    }

    @objc private func remoteCommand(_ note: Notification) {
        guard let raw = note.object as? String else { return }
        if raw.hasPrefix("debug:") {
            let payload = String(raw.dropFirst(6))
            DispatchQueue.main.async {
                switch payload {
                case "guide-ax": OnboardingWindowController.shared.show(); PermissionGuide.shared.start(.accessibility)
                case "guide-sr": OnboardingWindowController.shared.show(); PermissionGuide.shared.start(.screenRecording)
                case "guide-stop": PermissionGuide.shared.stop()
                case "sw-open": Switcher.shared.open(reverse: false)
                case "sw-cancel": Switcher.shared.cancel()
                case _ where payload.hasPrefix("sw-dump"): Switcher.shared.debugDump(String(payload.dropFirst(7)))
                case _ where payload.hasPrefix("sw-key "):
                    if let code = Int(payload.dropFirst(7)) { Switcher.shared.debugKey(code) }
                    NSLog("PadTab: switcher selected=\(Switcher.shared.debugSelected)")
                default: LaunchpadController.shared.debugView?.debugCommand(payload)
                }
            }
            return
        }
        guard let command = RemoteCommand(rawValue: raw) else { return }
        DispatchQueue.main.async { self.run(command) }
    }

    private func run(_ command: RemoteCommand) {
        switch command {
        case .toggle: LaunchpadController.shared.toggle()
        case .show: LaunchpadController.shared.show()
        case .hide: LaunchpadController.shared.hide()
        case .settings: SettingsWindowController.shared.show()
        }
    }
}
