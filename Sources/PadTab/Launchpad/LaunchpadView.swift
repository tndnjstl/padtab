import AppKit
import CoreImage
import QuartzCore

protocol LaunchpadViewDelegate: AnyObject {
    func launchpadRequestsHide(launching: Bool)
    func launchpadOpenSettings()
}

/// 칸 배치 계산
struct LaunchpadGrid {
    var width: CGFloat
    var height: CGFloat
    var columns: Int
    var rows: Int
    var rect: CGRect
    var cellW: CGFloat
    var cellH: CGFloat
    var icon: CGFloat
    var showLabels: Bool

    init(size: CGSize, columns: Int, rows: Int, iconSize: CGFloat, showLabels: Bool, spacing: CGFloat = 0.3) {
        width = size.width
        height = size.height
        self.columns = max(1, columns)
        self.rows = max(1, rows)
        self.showLabels = showLabels
        let top: CGFloat = 110
        let bottom: CGFloat = 80
        let side = max(40, size.width * 0.05)
        let availW = max(100, size.width - side * 2)
        let availH = max(100, size.height - top - bottom)
        let labelRoom: CGFloat = showLabels ? IconView.labelHeight + 10 : 4
        // 아이콘 크기: 설정값, 단 화면에 다 들어가도록
        icon = max(24, min(iconSize, availW / CGFloat(self.columns) * 0.72,
                           (availH / CGFloat(self.rows) - labelRoom) * 0.9))
        // 칸 크기: 아이콘에 맞춘 간격 (화면을 꽉 채우지 않고 가운데로 모은다)
        let s = max(0, min(1, spacing))
        let wantW = icon * (1.35 + 1.0 * s)
        let wantH = icon + labelRoom + icon * (0.30 + 0.7 * s)
        cellW = min(availW / CGFloat(self.columns), wantW)
        cellH = min(availH / CGFloat(self.rows), wantH)
        let gridW = cellW * CGFloat(self.columns)
        let gridH = cellH * CGFloat(self.rows)
        rect = CGRect(x: (size.width - gridW) / 2, y: top + (availH - gridH) / 2, width: gridW, height: gridH)
    }

    func cellFrame(page: Int, index: Int) -> CGRect {
        let col = index % columns
        let row = index / columns
        return CGRect(x: CGFloat(page) * width + rect.minX + CGFloat(col) * cellW,
                      y: rect.minY + CGFloat(row) * cellH, width: cellW, height: cellH)
    }

    /// 쪽 안 좌표(쪽 기준) → 가장 가까운 칸
    func slot(at p: CGPoint) -> Int {
        let c = max(0, min(columns - 1, Int((p.x - rect.minX) / cellW)))
        let r = max(0, min(rows - 1, Int((p.y - rect.minY) / cellH)))
        return r * columns + c
    }

    /// 아이콘을 눌렀다고 볼 범위 (칸 안 좌표 기준)
    func iconHitRect(cell: CGRect) -> CGRect {
        let top = IconView.iconTop(cellHeight: cellH, iconSize: icon, showLabel: showLabels)
        return CGRect(x: cell.midX - icon / 2 - 8, y: cell.minY + top - 8,
                      width: icon + 16, height: icon + (showLabels ? IconView.labelHeight + 16 : 16))
    }

    /// 이 칸 아이콘 위로 끌어온 아이콘(의 가운데)이 들어오면 "폴더 만들기"로 보는 범위.
    /// 아이콘 그림과 이름을 덮고, 위에서 포물선으로 내려오며 들어와도 잡히도록 위쪽을 넉넉히 둔다.
    /// extra: 이미 폴더 상태일 때 빠져나가는 여유 (경계에서 깜빡이지 않게)
    func folderZone(cell: CGRect, extra: CGFloat = 0) -> CGRect {
        let c = iconCenter(cell: cell)
        let halfW = min(icon * 0.62, cellW * 0.42) + extra
        let up = min(icon * 0.8, cellH * 0.55) + extra
        let down = icon * 0.5 + (showLabels ? IconView.labelHeight + 6 : 0) + extra
        return CGRect(x: c.x - halfW, y: c.y - up, width: halfW * 2, height: up + down)
    }

    func iconCenter(cell: CGRect) -> CGPoint {
        let top = IconView.iconTop(cellHeight: cellH, iconSize: icon, showLabel: showLabels)
        return CGPoint(x: cell.midX, y: cell.minY + top + icon / 2)
    }
}

private final class DragState {
    let id: String              // 앱 경로 또는 폴더 항목 id
    let view: IconView
    var grabOffset: CGSize
    var inFolder: String?       // 폴더 판 안에서 끌고 있으면 그 폴더 id
    var hoverTarget: String?
    var hoverTimer: Timer?
    var folderArmed = false
    var edgeTimer: Timer?
    var edgeDir = 0
    /// 자리 바꾸기는 한 칸 위에 잠깐 머물러야 일어난다 (지나가기만 하면 안 밀림)
    var reorderTimer: Timer?
    var pendingSlot: Int?
    var lastPoint: CGPoint = .zero

    init(id: String, view: IconView, grabOffset: CGSize) {
        self.id = id
        self.view = view
        self.grabOffset = grabOffset
    }
}

private enum PressTarget {
    case item(String)
    case folderApp(String)
    case result(Int)
    case dots
    case empty
}

final class LaunchpadView: FlippedView, NSSearchFieldDelegate {
    weak var delegate: LaunchpadViewDelegate?
    let store: LayoutStore
    private let settings = Settings.shared
    private let catalog = AppCatalog.shared

    private let backgroundLayerView = FlippedView()
    private let effectView = NSVisualEffectView()
    private let dimView = FlippedView()
    let searchField = NSSearchField()
    private let contentView = FlippedView()
    private let resultsView = FlippedView()
    private let dotsView = PageDotsView()
    private let folderDim = FlippedView()
    private var folderPanel: FolderPanelView?

    private var iconViews: [String: IconView] = [:]
    private var resultViews: [IconView] = []
    private var results: [String] = []
    private var selectedResult = 0

    private(set) var currentPage = 0
    private(set) var editing = false
    private var drag: DragState?
    private var press: (target: PressTarget, point: CGPoint)?
    private var longPressTimer: Timer?
    private var grid: LaunchpadGrid
    private var lastSize: CGSize = .zero

    private var scrollAccum: CGFloat = 0
    private var scrollingLive = false
    private var wheelAccum: CGFloat = 0
    private var wheelCooldown = Date.distantPast

    private var backgroundKey = ""
    private static let ciContext = CIContext(options: nil)

    var isDragging: Bool { drag != nil }
    var searching: Bool { !searchField.stringValue.isEmpty }

    init(store: LayoutStore) {
        self.store = store
        grid = LaunchpadGrid(size: CGSize(width: 1440, height: 900), columns: Settings.shared.columns,
                             rows: Settings.shared.rows, iconSize: Settings.shared.iconSize,
                             showLabels: Settings.shared.showLabels)
        super.init(frame: .zero)
        wantsLayer = true

        backgroundLayerView.wantsLayer = true
        backgroundLayerView.layer?.contentsGravity = .resizeAspectFill
        backgroundLayerView.layer?.backgroundColor = NSColor(white: 0.08, alpha: 1).cgColor
        addSubview(backgroundLayerView)

        effectView.material = .fullScreenUI
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        addSubview(effectView)

        dimView.wantsLayer = true
        dimView.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.22).cgColor
        addSubview(dimView)

        addSubview(contentView)
        resultsView.isHidden = true
        addSubview(resultsView)
        addSubview(dotsView)

        searchField.placeholderString = "검색"
        searchField.delegate = self
        searchField.focusRingType = .none
        searchField.font = .systemFont(ofSize: 15)
        searchField.appearance = NSAppearance(named: .darkAqua)
        searchField.sendsSearchStringImmediately = true
        (searchField.cell as? NSSearchFieldCell)?.placeholderAttributedString = NSAttributedString(
            string: "검색", attributes: [.foregroundColor: NSColor.white.withAlphaComponent(0.6),
                                        .font: NSFont.systemFont(ofSize: 15)])
        addSubview(searchField)

        folderDim.wantsLayer = true
        folderDim.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.5).cgColor
        folderDim.isHidden = true
        addSubview(folderDim)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }

    // MARK: 배치

    override func layout() {
        super.layout()
        let size = bounds.size
        backgroundLayerView.frame = bounds
        effectView.frame = bounds
        dimView.frame = bounds
        folderDim.frame = bounds
        searchField.frame = NSRect(x: (size.width - 240) / 2, y: 46, width: 240, height: 28)
        dotsView.frame = NSRect(x: 0, y: size.height - 64, width: size.width, height: 24)
        resultsView.frame = bounds
        if size != lastSize {
            lastSize = size
            rebuildGrid()
            updateBackground()
        }
        if let panel = folderPanel { layoutFolderPanel(panel) }
    }

    func rebuildGrid() {
        grid = LaunchpadGrid(size: bounds.size, columns: settings.columns, rows: settings.rows,
                             iconSize: settings.iconSize, showLabels: settings.showLabels,
                             spacing: settings.iconSpacing)
        for v in iconViews.values { v.iconSize = grid.icon; v.showLabel = settings.showLabels }
        layoutIcons(animated: false)
        setPage(currentPage, animated: false)
        if searching { showResults(searchField.stringValue) }
    }

    private var displayPageCount: Int {
        let n = max(1, store.pages.count)
        return drag != nil ? max(n, currentPage + 1) : n
    }

    func layoutIcons(animated: Bool, except: String? = nil) {
        contentView.frame.size = CGSize(width: CGFloat(displayPageCount + 1) * grid.width, height: grid.height)
        let apply = {
            for (p, page) in self.store.pages.enumerated() {
                for (i, item) in page.enumerated() where item.id != except {
                    guard let v = self.iconViews[item.id] else { continue }
                    let f = self.grid.cellFrame(page: p, index: i)
                    if animated { v.animator().frame = f } else { v.frame = f }
                }
            }
        }
        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = Motion.reorderDuration
                ctx.allowsImplicitAnimation = true
                ctx.timingFunction = Motion.ease
                apply()
            }
        } else {
            apply()
        }
        dotsView.count = displayPageCount
        dotsView.current = currentPage
    }

    /// 배치(store)에 맞춰 아이콘 뷰를 만들고 지운다
    func reloadIcons() {
        var alive = Set<String>()
        for page in store.pages {
            for item in page {
                alive.insert(item.id)
                if let v = iconViews[item.id] {
                    v.item = item
                } else {
                    let v = IconView(item: item)
                    v.iconSize = grid.icon
                    v.showLabel = settings.showLabels
                    contentView.addSubview(v)
                    iconViews[item.id] = v
                    if let loc = store.locate(item.id) { v.frame = grid.cellFrame(page: loc.page, index: loc.index) }
                }
                iconViews[item.id]?.setJiggle(editing)
            }
        }
        for (id, v) in iconViews where !alive.contains(id) && id != drag?.id {
            v.removeFromSuperview()
            iconViews[id] = nil
        }
        currentPage = min(currentPage, displayPageCount - 1)
        layoutIcons(animated: false)
        setPage(currentPage, animated: false)
    }

    func setPage(_ page: Int, animated: Bool) {
        let maxPage = displayPageCount - 1 + (drag != nil ? 1 : 0)
        currentPage = max(0, min(page, maxPage))
        let origin = NSPoint(x: -CGFloat(currentPage) * grid.width, y: 0)
        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = Motion.pageDuration
                ctx.timingFunction = Motion.ease
                contentView.animator().setFrameOrigin(origin)
            }
        } else {
            contentView.setFrameOrigin(origin)
        }
        dotsView.count = max(displayPageCount, currentPage + 1)
        dotsView.current = currentPage
    }

    // MARK: 보이기/숨기기

    func prepareForShow() {
        endDragImmediately()
        closeFolder(animated: false)
        if editing { exitEdit() }
        searchField.stringValue = ""
        exitSearch()
        reloadIcons()
        updateBackground()
    }

    /// 열릴 때: 아이콘들이 살짝 크게 있다가 제자리로 내려앉는다
    func animateIn() {
        guard let cl = contentView.layer else { return }
        let c = CGPoint(x: bounds.midX, y: bounds.midY)
        let s = CASpringAnimation(keyPath: "transform")
        s.stiffness = 260; s.damping = 28; s.mass = 1
        s.duration = s.settlingDuration
        s.fromValue = Motion.scale(cl, by: 1.08, around: c)
        s.toValue = CATransform3DIdentity
        cl.add(s, forKey: "zoom")
    }

    /// 닫힐 때: 아이콘들이 살짝 커지며 사라진다
    func animateOut() {
        guard let cl = contentView.layer else { return }
        let a = CABasicAnimation(keyPath: "transform")
        a.fromValue = CATransform3DIdentity
        a.toValue = Motion.scale(cl, by: 1.06, around: CGPoint(x: bounds.midX, y: bounds.midY))
        a.duration = 0.2
        a.timingFunction = CAMediaTimingFunction(name: .easeIn)
        a.fillMode = .forwards
        a.isRemovedOnCompletion = false
        cl.add(a, forKey: "zoom")
    }

    func resetZoom() { contentView.layer?.removeAnimation(forKey: "zoom") }

    func prepareForHide() {
        endDragImmediately()
        if let panel = folderPanel { store.renameFolder(panel.folderItemID, to: panel.titleField.stringValue) }
        if editing { exitEdit() }
    }

    func focusSearch() {
        window?.makeFirstResponder(searchField)
        searchField.currentEditor()?.selectedRange = NSRange(location: searchField.stringValue.count, length: 0)
    }

    // MARK: 배경

    func updateBackground() {
        let mode = settings.background
        effectView.isHidden = mode != .blur
        dimView.isHidden = mode == .blur
        dimView.layer?.backgroundColor = NSColor.black.withAlphaComponent(mode == .dark ? 0.55 : 0.22).cgColor
        guard mode == .wallpaper, let screen = window?.screen ?? NSScreen.main,
              let url = NSWorkspace.shared.desktopImageURL(for: screen) else {
            backgroundLayerView.layer?.contents = nil
            backgroundKey = ""
            if mode == .wallpaper { effectView.isHidden = false; dimView.isHidden = true }
            return
        }
        let size = bounds.size
        let key = "\(url.path)|\(Int(size.width))x\(Int(size.height))"
        guard key != backgroundKey else { return }
        backgroundKey = key
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let image = LaunchpadView.blurredWallpaper(url: url, size: size)
            DispatchQueue.main.async {
                guard let self, self.backgroundKey == key else { return }
                if let image {
                    self.backgroundLayerView.layer?.contents = image
                } else {
                    self.effectView.isHidden = false
                    self.dimView.isHidden = true
                }
            }
        }
    }

    private static func blurredWallpaper(url: URL, size: CGSize) -> CGImage? {
        guard let input = CIImage(contentsOf: url) else { return nil }
        // 화면 크기의 절반 정도로 줄여서 흐리게 (빠르고 충분히 부드럽다)
        let targetW = max(400, size.width * 0.5)
        let scale = targetW / input.extent.width
        let small = input.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let blurred = small.clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 28])
            .cropped(to: small.extent)
        return ciContext.createCGImage(blurred, from: small.extent)
    }

    // MARK: 마우스

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        if hit === searchField || hit.isDescendant(of: searchField) { return hit }
        if let panel = folderPanel, hit === panel.titleField || hit.isDescendant(of: panel.titleField) { return hit }
        return frame.contains(point) ? self : nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func contentPoint(_ p: CGPoint) -> CGPoint { contentView.convert(p, from: self) }

    /// 현재 쪽에서 p(이 뷰 좌표) 아래 아이콘
    private func itemID(at p: CGPoint) -> String? {
        guard currentPage < store.pages.count else { return nil }
        let cp = contentPoint(p)
        for (i, item) in store.pages[currentPage].enumerated() {
            let cell = grid.cellFrame(page: currentPage, index: i)
            if grid.iconHitRect(cell: cell).contains(cp) { return item.id }
        }
        return nil
    }

    private func resultIndex(at p: CGPoint) -> Int? {
        for (i, _) in results.enumerated() {
            let cell = grid.cellFrame(page: 0, index: i)
            if grid.iconHitRect(cell: cell).contains(p) { return i }
        }
        return nil
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        longPressTimer?.invalidate()

        if let panel = folderPanel {
            if panel.frame.contains(p) {
                if let app = panel.app(at: convert(p, to: panel)) {
                    press = (.folderApp(app), p)
                    startLongPressTimer()
                } else {
                    press = nil
                    window?.makeFirstResponder(nil)
                    panel.window?.makeFirstResponder(self)
                }
            } else {
                press = nil
                closeFolder(animated: true)
            }
            return
        }

        if searching {
            if let i = resultIndex(at: p) { press = (.result(i), p) } else { press = (.empty, p) }
            return
        }

        if dotsView.frame.contains(p) {
            press = (.dots, p)
        } else if let id = itemID(at: p) {
            press = (.item(id), p)
            startLongPressTimer()
        } else {
            press = (.empty, p)
        }
    }

    private func startLongPressTimer() {
        longPressTimer = Timer.scheduledTimer(withTimeInterval: 0.55, repeats: false) { [weak self] _ in
            guard let self, self.drag == nil, self.press != nil else { return }
            if !self.editing { self.enterEdit() }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let drag {
            updateDrag(drag, at: p)
            return
        }
        guard let press, hypot(p.x - press.point.x, p.y - press.point.y) > 5 else { return }
        switch press.target {
        case .item(let id): beginDrag(id: id, inFolder: nil, at: press.point)
        case .folderApp(let app): if let panel = folderPanel { beginDrag(id: app, inFolder: panel.folderItemID, at: press.point) }
        default: return
        }
        longPressTimer?.invalidate()
        if let drag { updateDrag(drag, at: p) }
    }

    override func mouseUp(with event: NSEvent) {
        longPressTimer?.invalidate()
        let p = convert(event.locationInWindow, from: nil)
        if drag != nil {
            endDrag()
            press = nil
            return
        }
        guard let press else { return }
        self.press = nil
        let moved = hypot(p.x - press.point.x, p.y - press.point.y) > 5
        switch press.target {
        case .item(let id):
            guard !moved else { return }
            if case .folder = store.item(id) {
                openFolder(id)
            } else if !editing, case .app(let path) = store.item(id) {
                launch(path)
            }
        case .folderApp(let app):
            if !moved && !editing { launch(app) }
        case .result(let i):
            if !moved, i < results.count { launch(results[i]) }
        case .dots:
            if let page = dotsView.page(at: convert(p, to: dotsView)) { setPage(page, animated: true) }
        case .empty:
            guard !moved else { return }
            if editing { exitEdit() } else if searching { clearSearch() } else { delegate?.launchpadRequestsHide(launching: false) }
        }
    }

    // MARK: 끌어서 옮기기

    private func beginDrag(id: String, inFolder: String?, at p: CGPoint) {
        let view: IconView?
        if let inFolder, let panel = folderPanel, panel.folderItemID == inFolder {
            view = panel.iconViews[id]
        } else {
            view = iconViews[id]
        }
        guard let view, let parent = view.superview else { return }
        if !editing { enterEdit() }
        let frameInSelf = convert(view.frame, from: parent)
        view.removeFromSuperview()
        addSubview(view)  // 맨 위로
        view.frame = frameInSelf
        view.setLifted(true)
        let state = DragState(id: id, view: view,
                              grabOffset: CGSize(width: p.x - frameInSelf.minX, height: p.y - frameInSelf.minY))
        state.inFolder = inFolder
        state.lastPoint = p
        drag = state
    }

    private func updateDrag(_ d: DragState, at p: CGPoint) {
        d.lastPoint = p
        d.view.setFrameOrigin(NSPoint(x: p.x - d.grabOffset.width, y: p.y - d.grabOffset.height))

        // 폴더 판 안에서 끄는 중
        if let folderID = d.inFolder, let panel = folderPanel {
            if panel.frame.insetBy(dx: -10, dy: -10).contains(p) {
                let slot = panel.slot(at: convert(p, to: panel))
                if let cur = panel.apps.firstIndex(of: d.id), cur != slot {
                    store.moveInFolder(folderID, app: d.id, to: slot)
                    if let f = store.folder(folderID) { panel.setApps(f.apps) }
                    panel.adopt(d.view, for: d.id)
                    d.view.removeFromSuperview(); addSubview(d.view)  // 계속 맨 위에서 끌기
                    d.view.setFrameOrigin(NSPoint(x: p.x - d.grabOffset.width, y: p.y - d.grabOffset.height))
                    panel.layoutIcons(animated: true, except: d.id)
                }
                return
            }
            // 판 밖으로 끌어냄 → 폴더에서 꺼내 바탕 칸으로
            _ = panel.detach(d.id)
            let slot = grid.slot(at: CGPoint(x: contentPoint(p).x - CGFloat(currentPage) * grid.width, y: contentPoint(p).y))
            store.takeOut(d.id, from: folderID, toPage: currentPage, index: slot)
            d.inFolder = nil
            iconViews[d.id] = d.view
            closeFolder(animated: true, keepingDrag: true)
            reloadIcons()
            layoutIcons(animated: true, except: d.id)
            return
        }

        // 화면 가장자리 → 쪽 넘기기
        let edge: CGFloat = 46
        let dir = p.x < edge ? -1 : (p.x > bounds.width - edge ? 1 : 0)
        if dir != d.edgeDir {
            d.edgeDir = dir
            d.edgeTimer?.invalidate()
            d.edgeTimer = nil
            if dir != 0 {
                d.edgeTimer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: true) { [weak self] _ in
                    guard let self, let d = self.drag else { return }
                    let next = self.currentPage + d.edgeDir
                    let limit = self.store.pages.count  // 마지막 다음 빈 쪽까지
                    guard next >= 0, next <= limit else { return }
                    self.clearHover(d)
                    self.setPage(next, animated: true)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.34) {
                        if let d = self.drag { self.reorder(d, at: d.lastPoint) }
                    }
                }
            }
        }
        if dir != 0 { return }

        // 끌고 있는 아이콘을 다른 아이콘(또는 폴더) 위에 겹치면 → 폴더 만들기 / 폴더에 넣기
        if case .app = store.item(d.id), let target = folderTarget(at: dragIconCenter(d), excluding: d.id) {
            cancelPendingReorder(d)
            if d.hoverTarget != target {
                clearHover(d)
                d.hoverTarget = target
                iconViews[target]?.setFolderTarget(true)
                d.view.setMerging(true)
                d.hoverTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: false) { [weak self] _ in
                    guard let self, let d = self.drag, d.hoverTarget == target else { return }
                    d.folderArmed = true
                }
            }
            return
        }
        clearHover(d)
        scheduleReorder(d)
    }

    /// 끌고 있는 아이콘 그림의 가운데 (콘텐츠 좌표)
    private func dragIconCenter(_ d: DragState) -> CGPoint {
        grid.iconCenter(cell: contentView.convert(d.view.frame, from: self))
    }

    /// 끌고 있는 아이콘이 놓일 칸 (지금 쪽 안 번호)
    private func dragSlot(_ d: DragState) -> Int {
        let c = dragIconCenter(d)
        return grid.slot(at: CGPoint(x: c.x - CGFloat(currentPage) * grid.width, y: c.y))
    }

    private func scheduleReorder(_ d: DragState) {
        let slot = dragSlot(d)
        if d.pendingSlot == slot, d.reorderTimer != nil { return }
        cancelPendingReorder(d)
        d.pendingSlot = slot
        d.reorderTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: false) { [weak self] _ in
            guard let self, let d = self.drag else { return }
            d.reorderTimer = nil
            d.pendingSlot = nil
            self.reorder(d, at: d.lastPoint)
        }
    }

    private func cancelPendingReorder(_ d: DragState) {
        d.reorderTimer?.invalidate()
        d.reorderTimer = nil
        d.pendingSlot = nil
    }

    private func folderTarget(at cp: CGPoint, excluding id: String) -> String? {
        guard currentPage < store.pages.count else { return nil }
        let page = store.pages[currentPage]
        // 이미 폴더 상태인 대상은 조금 더 멀리 빼야 풀린다
        if let cur = drag?.hoverTarget, let i = page.firstIndex(where: { $0.id == cur }),
           grid.folderZone(cell: grid.cellFrame(page: currentPage, index: i), extra: 16).contains(cp) {
            return cur
        }
        var best: (id: String, dist: CGFloat)?
        for (i, item) in page.enumerated() where item.id != id {
            let cell = grid.cellFrame(page: currentPage, index: i)
            guard grid.folderZone(cell: cell).contains(cp) else { continue }
            let c = grid.iconCenter(cell: cell)
            let dist = hypot(cp.x - c.x, cp.y - c.y)
            if best == nil || dist < best!.dist { best = (item.id, dist) }
        }
        return best?.id
    }

    private func clearHover(_ d: DragState) {
        d.hoverTimer?.invalidate()
        d.hoverTimer = nil
        if let t = d.hoverTarget {
            iconViews[t]?.setFolderTarget(false)
            d.view.setMerging(false)
        }
        d.hoverTarget = nil
        d.folderArmed = false
    }

    private func reorder(_ d: DragState, at p: CGPoint) {
        let slot = dragSlot(d)
        let loc = store.locate(d.id)
        let pageCount = currentPage < store.pages.count ? store.pages[currentPage].count : 0
        let countAfter = pageCount - (loc?.page == currentPage ? 1 : 0)
        let target = min(slot, countAfter)
        if loc?.page != currentPage || loc?.index != target {
            store.move(d.id, toPage: currentPage, index: target)
            layoutIcons(animated: true, except: d.id)
        }
    }

    private func endDrag() {
        guard let d = drag else { return }
        d.edgeTimer?.invalidate()
        d.hoverTimer?.invalidate()
        let hadPendingReorder = d.reorderTimer != nil
        cancelPendingReorder(d)

        if let folderID = d.inFolder, let panel = folderPanel, panel.folderItemID == folderID {
            panel.adopt(d.view, for: d.id)
            d.view.setLifted(false)
            drag = nil
            panel.layoutIcons(animated: true)
            store.save()
            return
        }

        // 아이콘 위에 겹쳐서 놓았으면 (잠깐이라도) 폴더로
        if d.hoverTarget == nil, case .app = store.item(d.id),
           let t = folderTarget(at: dragIconCenter(d), excluding: d.id) {
            d.hoverTarget = t
        }
        if let target = d.hoverTarget,
           let folderID = store.merge(d.id, into: target, catalog: catalog.apps) {
            iconViews[target]?.setFolderTarget(false)
            // 끌던 아이콘은 폴더 쪽으로 빨려 들어가며 사라진다
            let targetView = iconViews[target]
            let destination = targetView.map { convert($0.frame, from: contentView) } ?? d.view.frame
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.2
                d.view.animator().frame = destination.insetBy(dx: destination.width * 0.3, dy: destination.height * 0.3)
                d.view.animator().alphaValue = 0
            }, completionHandler: { d.view.removeFromSuperview() })
            iconViews[d.id] = nil
            // 대상 앱 뷰를 폴더 뷰로 바꾼다
            if let tv = iconViews.removeValue(forKey: target), let item = store.item(folderID) {
                tv.item = item
                iconViews[folderID] = tv
            }
            drag = nil
            reloadIcons()
            store.save()
            return
        }

        // 제자리(새 칸)로 내려놓기 — 아직 안 옮겨진 칸이 있으면 먼저 옮긴다
        if hadPendingReorder { reorder(d, at: d.lastPoint) }
        let frameInContent = contentView.convert(d.view.frame, from: self)
        d.view.removeFromSuperview()
        contentView.addSubview(d.view)
        d.view.frame = frameInContent
        d.view.setLifted(false)
        drag = nil
        reloadIcons()
        layoutIcons(animated: true)
        store.save()
    }

    private func endDragImmediately() {
        guard drag != nil else { return }
        endDrag()
    }

    // MARK: 편집 모드 (흔들림)

    func enterEdit() {
        editing = true
        for v in iconViews.values { v.setJiggle(true) }
        folderPanel?.setJiggle(true)
    }

    func exitEdit() {
        editing = false
        for v in iconViews.values { v.setJiggle(false) }
        folderPanel?.setJiggle(false)
        store.normalize()
        store.save()
        reloadIcons()
    }

    // MARK: 폴더

    func openFolder(_ id: String) {
        guard let folder = store.folder(id) else { return }
        closeFolder(animated: false)
        let panel = FolderPanelView(folder: folder, folderItemID: id)
        panel.onRename = { [weak self, weak panel] name in
            guard let self, let panel else { return }
            self.store.renameFolder(panel.folderItemID, to: name)
            self.iconViews[panel.folderItemID]?.item = self.store.item(panel.folderItemID) ?? .folder(folder)
            self.store.save()
            self.focusSearch()
        }
        folderPanel = panel
        folderDim.isHidden = false
        folderDim.alphaValue = 0
        addSubview(panel)
        layoutFolderPanel(panel)
        panel.setJiggle(editing)
        layoutSubtreeIfNeeded()
        folderDim.alphaValue = 1
        if let dl = folderDim.layer { dl.opacity = 0; Motion.fade(dl, to: 1, duration: 0.25) }
        if let pl = panel.layer, let from = folderIconRect(id) {
            Motion.zoom(pl, from: from)
            pl.opacity = 0
            Motion.fade(pl, to: 1, duration: 0.16)
        }
    }

    /// 폴더 아이콘 그림의 자리 (이 뷰 레이어 좌표)
    private func folderIconRect(_ id: String) -> CGRect? {
        guard let v = iconViews[id], let vl = v.layer, let me = layer, v.window != nil else { return nil }
        return vl.convert(v.iconRect, to: me)
    }

    private func layoutFolderPanel(_ panel: FolderPanelView) {
        let cols = min(grid.columns, max(3, min(panel.apps.count, grid.columns)))
        panel.configure(columns: cols, cellW: grid.cellW, cellH: grid.cellH, iconSize: grid.icon,
                        showLabels: settings.showLabels)
        let size = panel.preferredSize(maxHeight: bounds.height - 180)
        panel.frame = NSRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2,
                             width: size.width, height: size.height)
        panel.needsLayout = true
    }

    func closeFolder(animated: Bool, keepingDrag: Bool = false) {
        guard let panel = folderPanel else { return }
        if window?.firstResponder === panel.titleField.currentEditor() {
            window?.makeFirstResponder(nil)
        }
        store.renameFolder(panel.folderItemID, to: panel.titleField.stringValue)
        folderPanel = nil
        let done = { [weak self] in
            panel.removeFromSuperview()
            if self?.folderPanel == nil { self?.folderDim.isHidden = true }
        }
        if animated, let pl = panel.layer {
            // 폴더 아이콘으로 빨려 들어가며 닫힌다
            let to = folderIconRect(panel.folderItemID)
            if let dl = folderDim.layer { Motion.fade(dl, to: 0, duration: 0.24) }
            if let to {
                Motion.zoom(pl, from: to, reverse: true, completion: done)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { Motion.fade(pl, to: 0, duration: 0.16) }
            } else {
                Motion.fade(pl, to: 0, duration: 0.18)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: done)
            }
        } else {
            done()
        }
        if !keepingDrag {
            reloadIcons()
            store.save()
        }
        focusSearch()
    }

    // MARK: 검색

    func controlTextDidChange(_ obj: Notification) {
        let q = searchField.stringValue
        if q.isEmpty { exitSearch() } else { showResults(q) }
    }

    private func showResults(_ q: String) {
        if editing { exitEdit() }
        closeFolder(animated: false)
        let scored = store.allAppPaths.compactMap { path -> (String, Int, String)? in
            guard let info = catalog.info(path) else { return nil }
            let s = HangulSearch.score(q, name: info.name, fileName: info.fileName)
            return s > 0 ? (path, s, info.name) : nil
        }
        results = scored.sorted {
            $0.1 != $1.1 ? $0.1 > $1.1 : $0.2.localizedStandardCompare($1.2) == .orderedAscending
        }.prefix(grid.columns * grid.rows).map(\.0)
        for v in resultViews { v.removeFromSuperview() }
        resultViews = results.enumerated().map { i, path in
            let v = IconView(item: .app(path))
            v.iconSize = grid.icon
            v.showLabel = settings.showLabels
            v.frame = grid.cellFrame(page: 0, index: i)
            resultsView.addSubview(v)
            return v
        }
        selectedResult = 0
        updateResultSelection()
        contentView.isHidden = true
        dotsView.isHidden = true
        resultsView.isHidden = false
    }

    private func exitSearch() {
        results = []
        for v in resultViews { v.removeFromSuperview() }
        resultViews = []
        resultsView.isHidden = true
        contentView.isHidden = false
        dotsView.isHidden = false
    }

    private func clearSearch() {
        searchField.stringValue = ""
        exitSearch()
        focusSearch()
    }

    private func updateResultSelection() {
        for (i, v) in resultViews.enumerated() { v.setSelected(i == selectedResult) }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        switch sel {
        case #selector(NSResponder.cancelOperation(_:)):
            handleEscape()
            return true
        case #selector(NSResponder.insertNewline(_:)):
            if searching, selectedResult < results.count { launch(results[selectedResult]) }
            return true
        case #selector(NSResponder.moveLeft(_:)):
            if searching { moveSelection(-1) } else { setPage(currentPage - 1, animated: true) }
            return true
        case #selector(NSResponder.moveRight(_:)):
            if searching { moveSelection(1) } else { setPage(currentPage + 1, animated: true) }
            return true
        case #selector(NSResponder.moveUp(_:)):
            if searching { moveSelection(-grid.columns) }
            return true
        case #selector(NSResponder.moveDown(_:)):
            if searching { moveSelection(grid.columns) }
            return true
        case #selector(NSResponder.insertTab(_:)):
            if searching { moveSelection(1) }
            return true
        default:
            return false
        }
    }

    private func moveSelection(_ delta: Int) {
        guard !results.isEmpty else { return }
        selectedResult = max(0, min(results.count - 1, selectedResult + delta))
        updateResultSelection()
    }

    func handleEscape() {
        if drag != nil { return }
        if folderPanel != nil { closeFolder(animated: true) }
        else if searching { clearSearch() }
        else if editing { exitEdit() }
        else { delegate?.launchpadRequestsHide(launching: false) }
    }

    override func cancelOperation(_ sender: Any?) { handleEscape() }

    override func keyDown(with event: NSEvent) {
        switch Int(event.keyCode) {
        case 53: handleEscape()
        case 123: setPage(currentPage - 1, animated: true)
        case 124: setPage(currentPage + 1, animated: true)
        default:
            // 글자를 치면 검색칸으로
            if let chars = event.characters, !chars.isEmpty, event.modifierFlags.intersection([.command, .control]).isEmpty {
                focusSearch()
                searchField.currentEditor()?.insertText(chars)
            } else {
                super.keyDown(with: event)
            }
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command) {
            switch event.charactersIgnoringModifiers {
            case ",": delegate?.launchpadOpenSettings(); return true
            case "w", "q": delegate?.launchpadRequestsHide(launching: false); return true
            default: break
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    // MARK: 쪽 넘기기 (두 손가락 쓸기, 마우스 휠)

    override func scrollWheel(with event: NSEvent) {
        if let panel = folderPanel {
            if panel.frame.contains(convert(event.locationInWindow, from: nil)) { panel.scroll(by: event.scrollingDeltaY) }
            return
        }
        guard !searching, drag == nil else { return }
        if event.hasPreciseScrollingDeltas {
            if !event.momentumPhase.isEmpty { return }
            var dx = event.scrollingDeltaX
            if abs(event.scrollingDeltaY) > abs(dx) { dx = event.scrollingDeltaY }
            if !event.isDirectionInvertedFromDevice { dx = -dx }  // 이제 dx 는 손가락이 움직인 방향(오른쪽 +)
            if settings.reverseSwipe { dx = -dx }  // 왼쪽으로 쓸면 이전 쪽
            switch event.phase {
            case .began:
                scrollAccum = 0
                scrollingLive = true
            case .changed:
                scrollAccum += dx
                var offset = scrollAccum
                let atStart = currentPage == 0 && offset > 0
                let atEnd = currentPage >= displayPageCount - 1 && offset < 0
                if atStart || atEnd { offset /= 3 }  // 끝에서는 고무줄처럼
                contentView.setFrameOrigin(NSPoint(x: -CGFloat(currentPage) * grid.width + offset, y: 0))
            case .ended, .cancelled:
                scrollingLive = false
                let threshold = grid.width * 0.1
                if scrollAccum < -threshold, currentPage < displayPageCount - 1 {
                    setPage(currentPage + 1, animated: true)
                } else if scrollAccum > threshold, currentPage > 0 {
                    setPage(currentPage - 1, animated: true)
                } else {
                    setPage(currentPage, animated: true)
                }
                scrollAccum = 0
            default:
                break
            }
        } else {
            // 일반 마우스 휠
            wheelAccum += event.scrollingDeltaY + event.scrollingDeltaX
            guard Date() > wheelCooldown, abs(wheelAccum) >= 3 else { return }
            let next = currentPage + (wheelAccum < 0 ? 1 : -1)
            wheelAccum = 0
            if next >= 0, next < displayPageCount {
                setPage(next, animated: true)
                wheelCooldown = Date().addingTimeInterval(0.35)
            }
        }
    }

    // MARK: 오른쪽 클릭 메뉴

    override func menu(for event: NSEvent) -> NSMenu? {
        let p = convert(event.locationInWindow, from: nil)
        let menu = NSMenu()
        var path: String?
        var folderID: String?
        if let panel = folderPanel, panel.frame.contains(p) {
            path = panel.app(at: convert(p, to: panel))
        } else if searching {
            if let i = resultIndex(at: p) { path = results[i] }
        } else if let id = itemID(at: p) {
            switch store.item(id) {
            case .app(let ap): path = ap
            case .folder: folderID = id
            case nil: break
            }
        }
        if let path {
            menu.addItem(item("열기") { [weak self] in self?.launch(path) })
            menu.addItem(item("Finder에서 보기") { [weak self] in
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                self?.delegate?.launchpadRequestsHide(launching: true)
            })
            menu.addItem(.separator())
            menu.addItem(item("런치패드에서 숨기기") { [weak self] in self?.hideApp(path) })
        } else if let folderID {
            menu.addItem(item("열기") { [weak self] in self?.openFolder(folderID) })
            menu.addItem(item("폴더 해제") { [weak self] in
                self?.store.ungroup(folderID)
                self?.store.save()
                self?.reloadIcons()
            })
        } else {
            menu.addItem(item(editing ? "편집 끝내기" : "아이콘 편집") { [weak self] in
                guard let self else { return }
                self.editing ? self.exitEdit() : self.enterEdit()
            })
            menu.addItem(item("설정…") { [weak self] in self?.delegate?.launchpadOpenSettings() })
        }
        return menu
    }

    private func item(_ title: String, _ action: @escaping () -> Void) -> NSMenuItem {
        let mi = NSMenuItem(title: title, action: #selector(ClosureTarget.invoke), keyEquivalent: "")
        let target = ClosureTarget(action)
        mi.target = target
        mi.representedObject = target  // 살아 있게 붙잡아 둔다
        return mi
    }

    private func hideApp(_ path: String) {
        if !settings.hiddenApps.contains(path) { settings.hiddenApps.append(path) }
        store.removeApp(path)
        store.save()
        reloadIcons()
        if searching { showResults(searchField.stringValue) }
        if let panel = folderPanel, let f = store.folder(panel.folderItemID) {
            panel.setApps(f.apps); panel.layoutIcons(animated: true)
        } else if folderPanel != nil {
            closeFolder(animated: true)
        }
    }

    // MARK: 실행

    private func launch(_ path: String) {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: config) { _, error in
            if let error { NSLog("PadTab: 실행 실패 \(path): \(error.localizedDescription)") }
        }
        delegate?.launchpadRequestsHide(launching: true)
    }
}

final class ClosureTarget: NSObject {
    let action: () -> Void
    init(_ action: @escaping () -> Void) { self.action = action }
    @objc func invoke() { action() }
}

// MARK: - 시험용 명령 (PadTab --debug "...")

extension LaunchpadView {
    /// search <글자> · clear · edit · done · page <n> · folder <쪽> <칸> · move <쪽> <칸> <쪽> <칸>
    /// merge <쪽> <칸> <쪽> <칸> · close · dragdemo <쪽> <칸>
    func debugCommand(_ payload: String) {
        let parts = payload.split(separator: " ").map(String.init)
        guard let cmd = parts.first else { return }
        let n = parts.dropFirst().compactMap { Int($0) }
        func id(_ p: Int, _ i: Int) -> String? {
            p < store.pages.count && i < store.pages[p].count ? store.pages[p][i].id : nil
        }
        switch cmd {
        case "search":
            searchField.stringValue = parts.dropFirst().joined(separator: " ")
            showResults(searchField.stringValue)
        case "clear": clearSearch()
        case "edit": enterEdit()
        case "done": exitEdit()
        case "page": if let p = n.first { setPage(p, animated: true) }
        case "folder": if n.count == 2, let f = id(n[0], n[1]) { openFolder(f) }
        case "close": closeFolder(animated: true)
        case "move":
            if n.count == 4, let a = id(n[0], n[1]) {
                store.move(a, toPage: n[2], index: n[3]); store.save(); reloadIcons(); layoutIcons(animated: true)
            }
        case "merge":
            if n.count == 4, let a = id(n[0], n[1]), let b = id(n[2], n[3]) {
                store.merge(a, into: b, catalog: catalog.apps); store.save(); reloadIcons()
            }
        case "dragdemo":
            // 실제 끌기 경로(beginDrag/updateDrag/endDrag)를 가짜 좌표로 태워 본다
            if n.count == 2, let a = id(n[0], n[1]), let v = iconViews[a] {
                setPage(n[0], animated: false)
                let start = convert(v.frame, from: contentView)
                let p0 = CGPoint(x: start.midX, y: start.midY)
                beginDrag(id: a, inFolder: nil, at: p0)
                if let d = drag {
                    let target = CGPoint(x: grid.rect.minX + grid.cellW * 2.5, y: grid.rect.minY + grid.cellH * 1.9)
                    updateDrag(d, at: target)
                }
            }
        case "dragover":
            // 끌고 있는 아이콘을 <쪽> <칸> 아이콘 위에 겹친다
            if n.count == 2, let d = drag {
                let cell = convert(grid.cellFrame(page: n[0], index: n[1]), from: contentView)
                updateDrag(d, at: CGPoint(x: cell.minX + d.grabOffset.width, y: cell.minY + d.grabOffset.height))
            }
        case "dragnear":
            // 끌던 아이콘 가운데를 <쪽> <칸> 아이콘 가운데에서 (dx, dy) 만큼 떨어진 곳에 둔다 (아이콘 크기 % 단위)
            if n.count == 4, let d = drag {
                let cell = grid.cellFrame(page: n[0], index: n[1])
                let c = grid.iconCenter(cell: cell)
                let want = CGPoint(x: c.x + grid.icon * CGFloat(n[2]) / 100, y: c.y + grid.icon * CGFloat(n[3]) / 100)
                // 끌던 뷰도 칸 크기이므로, 그 뷰의 아이콘 가운데가 want 에 오게 원점을 맞춘다
                let off = CGPoint(x: c.x - cell.minX, y: c.y - cell.minY)
                let origin = convert(CGPoint(x: want.x - off.x, y: want.y - off.y), from: contentView)
                updateDrag(d, at: CGPoint(x: origin.x + d.grabOffset.width, y: origin.y + d.grabOffset.height))
            }
        case "freeze":
            // 폴더 판 애니메이션을 지금 시점에 멈춘다 (unfreeze 로 풀기)
            if let pl = folderPanel?.layer {
                let now = pl.convertTime(CACurrentMediaTime(), from: nil)
                if let ms = n.first, let a = pl.animation(forKey: "zoom") {
                    pl.speed = 0
                    pl.timeOffset = a.beginTime + Double(ms) / 1000
                } else {
                    pl.timeOffset = now; pl.speed = 0
                }
            }
        case "unfreeze":
            if let pl = folderPanel?.layer { pl.speed = 1; pl.timeOffset = 0 }
        case "drop": endDrag()
        default: break
        }
    }
}
