import AppKit

/// Spotlight 처럼 앱을 활성화하지 않고도 키 입력을 받는 패널
/// (다른 앱을 쓰는 중에 제스처로 열어도 바로 검색·키 입력이 된다)
final class LaunchpadWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func cancelOperation(_ sender: Any?) {
        (contentView as? LaunchpadView)?.handleEscape()
    }
}

/// 런치패드 창을 띄우고 닫는다.
final class LaunchpadController: NSObject, LaunchpadViewDelegate, NSWindowDelegate {
    static let shared = LaunchpadController()

    let store = LayoutStore(perPage: Settings.shared.perPage)
    private var window: LaunchpadWindow?
    private var view: LaunchpadView?
    private(set) var isShown = false
    private var prepared = false
    private var lastShownAt = Date.distantPast
    /// 창을 만든 뒤 데스크톱(Space)이 바뀌었는지.
    /// 모든 데스크톱용 창이라도 창을 만든 뒤에 새로 만든 데스크톱에는 붙지 않고
    /// 이전 데스크톱에 뜨는 일이 있어, 다음에 열 때 창을 지금 데스크톱에서 새로 만든다.
    private var spaceChanged = false
    private var spaceObserver: NSObjectProtocol?

    /// 처음 한 번: 저장된 배치를 읽고 설치된 앱과 맞춘다.
    func prepare() {
        guard !prepared else { return }
        prepared = true
        spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.spaceChanged = true
        }
        let settings = Settings.shared
        let catalog = AppCatalog.shared.scan()
        let hidden = Set(settings.hiddenApps)
        if store.hasSavedLayout {
            store.load()
            if store.pages.contains(where: { $0.count > settings.perPage }) {
                store.reflow(perPage: settings.perPage)
            }
            store.sync(with: catalog, hidden: hidden)
        } else {
            store.buildDefault(from: catalog, hidden: hidden)
        }
        store.save()
    }

    func toggle() {
        if isShown { hide() } else { show() }
    }

    func show() {
        guard !isShown else { return }
        prepare()
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        guard let screen else { return }

        if window == nil { makeWindow() } else if spaceChanged { remakeWindow() }
        spaceChanged = false
        guard var window = self.window, let view = self.view else { return }
        window.setFrame(screen.frame, display: false)
        view.frame = NSRect(origin: .zero, size: screen.frame.size)
        view.prepareForShow()
        view.needsLayout = true
        view.layoutSubtreeIfNeeded()

        window.alphaValue = 0
        window.makeKeyAndOrderFront(nil)
        // 그래도 다른 데스크톱에 떴으면 (아직 투명할 때) 지금 데스크톱에서 창을 새로 만들어 다시 띄운다
        if !window.isOnActiveSpace {
            remakeWindow()
            if let fresh = self.window {
                fresh.setFrame(screen.frame, display: false)
                fresh.alphaValue = 0
                fresh.makeKeyAndOrderFront(nil)
                window = fresh
            }
        }
        view.focusSearch()
        view.resetZoom()
        view.animateIn()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.22
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            window.animator().alphaValue = 1
        }
        isShown = true
        lastShownAt = Date()

        // 새로 깔리거나 지워진 앱 반영 (뒤에서)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let catalog = AppCatalog.shared.scan()
            DispatchQueue.main.async {
                guard let self, let view = self.view, !view.isDragging else { return }
                if self.store.sync(with: catalog, hidden: Set(Settings.shared.hiddenApps)) {
                    self.store.save()
                    view.reloadIcons()
                }
            }
        }
    }

    func hide(launching: Bool = false) {
        guard isShown, let window else { return }
        isShown = false
        view?.prepareForHide()
        store.normalize()
        store.save()
        view?.animateOut()
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.2
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            window.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self, !self.isShown else { return }
            window.orderOut(nil)
            window.alphaValue = 1
            self.view?.resetZoom()
        })
    }

    /// 칸 수·아이콘 크기 등 설정이 바뀌었을 때
    func settingsChanged() {
        let per = Settings.shared.perPage
        if per != store.perPage {
            store.reflow(perPage: per)
            store.save()
        }
        guard let view else { return }
        view.rebuildGrid()
        view.reloadIcons()
        view.updateBackground()
    }

    /// 숨긴 앱을 되살리거나 배치를 처음 상태로 돌릴 때
    func resyncApps(resetLayout: Bool = false) {
        prepare()
        let catalog = AppCatalog.shared.scan()
        let hidden = Set(Settings.shared.hiddenApps)
        if resetLayout {
            store.buildDefault(from: catalog, hidden: hidden)
        } else {
            store.sync(with: catalog, hidden: hidden)
        }
        store.save()
        view?.reloadIcons()
    }

    private func makeWindow() {
        let w = newPanel()
        let v = LaunchpadView(store: store)
        v.delegate = self
        w.contentView = v
        window = w
        view = v
    }

    /// 지금 데스크톱에서 창만 새로 만들고, 아이콘 화면(view)은 그대로 옮겨 단다.
    private func remakeWindow() {
        guard let old = window, let v = view else { makeWindow(); return }
        old.delegate = nil
        old.orderOut(nil)
        old.contentView = nil
        let w = newPanel()
        w.contentView = v
        window = w
        old.close()
    }

    private func newPanel() -> LaunchpadWindow {
        let w = LaunchpadWindow(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
        w.becomesKeyOnlyIfNeeded = false
        w.hidesOnDeactivate = false
        w.isFloatingPanel = true
        w.level = .statusBar  // 메뉴 막대·Dock 위
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.isReleasedWhenClosed = false
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        w.delegate = self
        w.acceptsMouseMovedEvents = true
        return w
    }

    // MARK: LaunchpadViewDelegate

    func launchpadRequestsHide(launching: Bool) { hide(launching: launching) }

    func launchpadOpenSettings() {
        hide(launching: true)
        SettingsWindowController.shared.show()
    }

    // MARK: NSWindowDelegate

    func windowDidResignKey(_ notification: Notification) {
        // 다른 앱으로 넘어가면 닫는다 (막 연 직후의 깜빡임은 무시)
        guard isShown, let view, !view.isDragging, Date().timeIntervalSince(lastShownAt) > 0.3 else { return }
        hide(launching: true)
    }

    // MARK: 시험용 (`open padtab://snapshot` 같은 것 없이 코드로 상태 만들기)

    var debugView: LaunchpadView? { view }
}
