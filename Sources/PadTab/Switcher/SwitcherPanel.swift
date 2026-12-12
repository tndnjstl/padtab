import AppKit

final class SwitcherPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        level = .popUpMenu
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        acceptsMouseMovedEvents = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
    }

    override var canBecomeKey: Bool { false }
}

/// 창 목록 타일 화면
final class SwitcherView: FlippedView {
    var entries: [WindowEntry] = [] { didSet { rebuild() } }
    var selected = 0 { didSet { updateSelection() } }
    var showThumbnails = true
    var onHover: ((Int) -> Void)?
    var onClick: ((Int) -> Void)?

    private let effect = NSVisualEffectView()
    private var tiles: [SwitcherTile] = []
    private(set) var perRow = 1
    private var trackingArea: NSTrackingArea?

    static let padding: CGFloat = 18

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 22
        layer?.masksToBounds = true
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        addSubview(effect)
    }

    required init?(coder: NSCoder) { fatalError() }

    var tileSize: NSSize { showThumbnails ? NSSize(width: 236, height: 196) : NSSize(width: 124, height: 128) }

    /// 화면 폭에 맞춘 전체 크기
    func preferredSize(maxWidth: CGFloat) -> NSSize {
        let t = tileSize
        let count = max(1, entries.count)
        perRow = max(1, min(count, Int((maxWidth - SwitcherView.padding * 2) / t.width)))
        let rows = Int(ceil(Double(count) / Double(perRow)))
        return NSSize(width: CGFloat(perRow) * t.width + SwitcherView.padding * 2,
                      height: CGFloat(rows) * t.height + SwitcherView.padding * 2)
    }

    private func rebuild() {
        for t in tiles { t.removeFromSuperview() }
        tiles = entries.map { e in
            let t = SwitcherTile(entry: e, showThumbnail: showThumbnails)
            addSubview(t)
            return t
        }
        needsLayout = true
        updateSelection()
    }

    override func layout() {
        super.layout()
        effect.frame = bounds
        let t = tileSize
        for (i, tile) in tiles.enumerated() {
            let r = i / perRow, c = i % perRow
            tile.frame = NSRect(x: SwitcherView.padding + CGFloat(c) * t.width,
                                y: SwitcherView.padding + CGFloat(r) * t.height, width: t.width, height: t.height)
        }
    }

    func updateThumbnail(windowID: CGWindowID, image: NSImage) {
        for t in tiles where t.entry.windowID == windowID { t.setThumbnail(image) }
    }

    private func updateSelection() {
        for (i, t) in tiles.enumerated() { t.isSelected = i == selected }
    }

    private func index(at p: NSPoint) -> Int? {
        tiles.firstIndex { $0.frame.contains(p) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        if let i = index(at: convert(event.locationInWindow, from: nil)), i != selected { onHover?(i) }
    }

    override func mouseDown(with event: NSEvent) {
        if let i = index(at: convert(event.locationInWindow, from: nil)) { onClick?(i) }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

final class SwitcherTile: FlippedView {
    let entry: WindowEntry
    private let showThumbnail: Bool
    private let thumbView = NSImageView()
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let badge = NSTextField(labelWithString: "")

    var isSelected = false {
        didSet {
            layer?.backgroundColor = isSelected ? NSColor.white.withAlphaComponent(0.18).cgColor : NSColor.clear.cgColor
            layer?.borderColor = isSelected ? NSColor.white.withAlphaComponent(0.45).cgColor : NSColor.clear.cgColor
        }
    }

    init(entry: WindowEntry, showThumbnail: Bool) {
        self.entry = entry
        self.showThumbnail = showThumbnail
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.borderWidth = 1.5
        layer?.borderColor = NSColor.clear.cgColor

        thumbView.imageScaling = .scaleProportionallyUpOrDown
        thumbView.wantsLayer = true
        thumbView.layer?.cornerRadius = 6
        thumbView.layer?.masksToBounds = true
        if showThumbnail {
            addSubview(thumbView)
            if let id = entry.windowID, let img = Thumbnails.cached(id) { thumbView.image = img }
        }

        iconView.image = entry.icon
        iconView.imageScaling = .scaleProportionallyUpOrDown
        addSubview(iconView)

        titleLabel.stringValue = entry.displayTitle
        titleLabel.textColor = .white
        titleLabel.font = .systemFont(ofSize: 12, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.alignment = showThumbnail ? .left : .center
        titleLabel.maximumNumberOfLines = 1
        addSubview(titleLabel)

        if entry.isMinimized || entry.isHiddenApp || entry.windowID == nil {
            badge.stringValue = entry.isMinimized ? "최소화" : (entry.isHiddenApp ? "가림" : "창 없음")
            badge.font = .systemFont(ofSize: 10, weight: .semibold)
            badge.textColor = NSColor.white.withAlphaComponent(0.75)
            addSubview(badge)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    func setThumbnail(_ image: NSImage) { thumbView.image = image }

    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        if showThumbnail {
            thumbView.frame = NSRect(x: 10, y: 10, width: w - 20, height: h - 48)
            iconView.frame = NSRect(x: 10, y: h - 34, width: 24, height: 24)
            titleLabel.frame = NSRect(x: 40, y: h - 31, width: w - 50, height: 18)
            badge.frame = NSRect(x: 14, y: 14, width: 80, height: 14)
            if thumbView.image == nil {
                // 미리보기가 없으면 큰 아이콘으로
                thumbView.image = entry.icon
                thumbView.imageScaling = .scaleProportionallyDown
            }
        } else {
            iconView.frame = NSRect(x: (w - 72) / 2, y: 12, width: 72, height: 72)
            titleLabel.frame = NSRect(x: 6, y: 92, width: w - 12, height: 18)
            badge.frame = NSRect(x: 6, y: 110, width: w - 12, height: 14)
            badge.alignment = .center
        }
    }
}
