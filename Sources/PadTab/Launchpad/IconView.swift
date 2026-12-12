import AppKit
import QuartzCore

class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// 앱/폴더 아이콘 한 칸. 마우스는 받지 않는다 (상위 뷰가 모두 처리).
final class IconView: NSView {
    var item: LPItem { didSet { if item != oldValue { refreshImage(); refreshLabel() } } }
    var iconSize: CGFloat = 80 { didSet { if iconSize != oldValue { needsLayout = true; refreshImage() } } }
    var showLabel = true { didSet { label.isHidden = !showLabel; needsLayout = true } }

    private let iconLayer = CALayer()
    private let highlightLayer = CALayer()
    private let label = NSTextField(labelWithString: "")
    private(set) var jiggling = false
    private(set) var lifted = false

    static let labelHeight: CGFloat = 20

    init(item: LPItem) {
        self.item = item
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false

        highlightLayer.cornerRadius = 20
        highlightLayer.backgroundColor = NSColor.clear.cgColor
        layer?.addSublayer(highlightLayer)

        iconLayer.contentsGravity = .resizeAspect
        iconLayer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
        iconLayer.shadowColor = NSColor.black.cgColor
        iconLayer.shadowOpacity = 0.25
        iconLayer.shadowRadius = 4
        iconLayer.shadowOffset = CGSize(width: 0, height: -2)
        layer?.addSublayer(iconLayer)

        label.alignment = .center
        label.textColor = .white
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.7)
        shadow.shadowBlurRadius = 3
        shadow.shadowOffset = NSSize(width: 0, height: -1)
        label.shadow = shadow
        addSubview(label)

        refreshImage()
        refreshLabel()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// 칸 안에서 아이콘 위쪽 여백
    static func iconTop(cellHeight: CGFloat, iconSize: CGFloat, showLabel: Bool) -> CGFloat {
        max(2, (cellHeight - iconSize - (showLabel ? labelHeight + 6 : 0)) / 2)
    }

    /// 이 뷰 좌표에서 아이콘 사각형
    var iconRect: CGRect {
        let top = IconView.iconTop(cellHeight: bounds.height, iconSize: iconSize, showLabel: showLabel)
        return CGRect(x: bounds.midX - iconSize / 2, y: top, width: iconSize, height: iconSize)
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let r = iconRect
        iconLayer.bounds = CGRect(origin: .zero, size: r.size)
        // 그림자 모양을 미리 정해 두면 매 프레임 그림 모양으로 그림자를 다시 계산하지 않는다 (끊김 방지)
        let inset = r.width * 0.085
        let shape = CGRect(origin: .zero, size: r.size).insetBy(dx: inset, dy: inset)
        iconLayer.shadowPath = CGPath(roundedRect: shape, cornerWidth: shape.width * 0.225,
                                      cornerHeight: shape.width * 0.225, transform: nil)
        iconLayer.position = CGPoint(x: r.midX, y: r.midY)  // 뒤집힌 뷰의 레이어도 뒤집힌 좌표
        highlightLayer.bounds = CGRect(origin: .zero, size: CGSize(width: r.width + 22, height: r.height + 22))
        highlightLayer.position = iconLayer.position
        highlightLayer.cornerRadius = (r.width + 22) * 0.24
        CATransaction.commit()
        label.frame = NSRect(x: 0, y: r.maxY + 6, width: bounds.width, height: IconView.labelHeight)
    }

    func refreshImage() {
        let px = iconSize * (NSScreen.main?.backingScaleFactor ?? 2)
        let image: NSImage
        switch item {
        case .app(let path):
            image = AppCatalog.shared.icon(path)
        case .folder(let folder):
            image = IconView.folderImage(apps: folder.apps, size: max(iconSize, 40))
        }
        var rect = CGRect(x: 0, y: 0, width: px, height: px)
        iconLayer.contents = image.cgImage(forProposedRect: &rect, context: nil, hints: nil)
    }

    func refreshLabel() {
        switch item {
        case .app(let path): label.stringValue = AppCatalog.shared.name(path)
        case .folder(let f): label.stringValue = f.name
        }
    }

    // MARK: 상태 표시

    func setJiggle(_ on: Bool) {
        guard on != jiggling else { return }
        jiggling = on
        if on {
            let a = CAKeyframeAnimation(keyPath: "transform.rotation.z")
            let angle = 0.032
            a.values = [-angle, angle, -angle]
            a.duration = 0.26 + Double.random(in: 0 ... 0.06)
            a.repeatCount = .infinity
            a.beginTime = CACurrentMediaTime() + Double.random(in: 0 ... 0.25)
            iconLayer.add(a, forKey: "jiggle")
        } else {
            iconLayer.removeAnimation(forKey: "jiggle")
        }
    }

    func setLifted(_ on: Bool) {
        lifted = on
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.15)
        iconLayer.transform = on ? CATransform3DMakeScale(1.18, 1.18, 1) : CATransform3DIdentity
        iconLayer.opacity = 1
        iconLayer.shadowOpacity = on ? 0.5 : 0.25
        iconLayer.shadowRadius = on ? 10 : 4
        CATransaction.commit()
        label.alphaValue = on ? 0 : 1
    }

    /// 끌던 아이콘이 다른 아이콘 위에 올라가 폴더로 들어갈 참일 때
    func setMerging(_ on: Bool) {
        guard lifted else { return }
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.15)
        iconLayer.transform = on ? CATransform3DMakeScale(0.95, 0.95, 1) : CATransform3DMakeScale(1.18, 1.18, 1)
        iconLayer.opacity = on ? 0.8 : 1
        CATransaction.commit()
    }

    /// 폴더로 합쳐질 대상 표시
    func setFolderTarget(_ on: Bool) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.18)
        highlightLayer.backgroundColor = on ? NSColor.white.withAlphaComponent(0.38).cgColor : NSColor.clear.cgColor
        highlightLayer.transform = on ? CATransform3DMakeScale(1.25, 1.25, 1) : CATransform3DIdentity
        iconLayer.transform = on ? CATransform3DMakeScale(0.9, 0.9, 1) : CATransform3DIdentity
        CATransaction.commit()
    }

    /// 키보드·검색 선택 표시
    func setSelected(_ on: Bool) {
        highlightLayer.backgroundColor = on ? NSColor.white.withAlphaComponent(0.22).cgColor : NSColor.clear.cgColor
    }

    // MARK: 폴더 아이콘 그림

    static func folderImage(apps: [String], size: CGFloat) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: true) { rect in
            let inset = size * 0.04
            let bg = NSBezierPath(roundedRect: rect.insetBy(dx: inset, dy: inset),
                                  xRadius: size * 0.23, yRadius: size * 0.23)
            NSColor.white.withAlphaComponent(0.30).setFill()
            bg.fill()
            NSColor.white.withAlphaComponent(0.18).setStroke()
            bg.lineWidth = max(1, size * 0.012)
            bg.stroke()
            let pad = size * 0.15
            let gap = size * 0.05
            let cell = (size - pad * 2 - gap * 2) / 3
            for (k, app) in apps.prefix(9).enumerated() {
                let r = CGFloat(k / 3), c = CGFloat(k % 3)
                let frame = CGRect(x: pad + c * (cell + gap), y: pad + r * (cell + gap), width: cell, height: cell)
                AppCatalog.shared.icon(app).draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1,
                                                 respectFlipped: true, hints: nil)
            }
            return true
        }
    }
}

/// 아래쪽 쪽 표시 점
final class PageDotsView: NSView {
    var count = 1 { didSet { needsDisplay = true } }
    var current = 0 { didSet { needsDisplay = true } }
    static let spacing: CGFloat = 18

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard count > 1 else { return }
        let total = CGFloat(count - 1) * PageDotsView.spacing
        let startX = bounds.midX - total / 2
        for i in 0 ..< count {
            let r: CGFloat = 4
            let c = CGPoint(x: startX + CGFloat(i) * PageDotsView.spacing, y: bounds.midY)
            let path = NSBezierPath(ovalIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
            NSColor.white.withAlphaComponent(i == current ? 0.95 : 0.35).setFill()
            path.fill()
        }
    }

    /// 누른 위치 → 쪽 번호
    func page(at point: CGPoint) -> Int? {
        guard count > 1 else { return nil }
        let total = CGFloat(count - 1) * PageDotsView.spacing
        let startX = bounds.midX - total / 2
        for i in 0 ..< count {
            let x = startX + CGFloat(i) * PageDotsView.spacing
            if abs(point.x - x) < PageDotsView.spacing / 2 { return i }
        }
        return nil
    }
}
