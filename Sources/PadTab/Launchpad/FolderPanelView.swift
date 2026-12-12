import AppKit

/// 폴더를 열었을 때 가운데 뜨는 판. 마우스는 LaunchpadView 가 대신 처리한다.
final class FolderPanelView: FlippedView, NSTextFieldDelegate {
    let folderItemID: String
    let titleField = NSTextField()
    let iconsContainer = FlippedView()
    private(set) var iconViews: [String: IconView] = [:]
    private(set) var apps: [String] = []
    var onRename: ((String) -> Void)?

    private var cols = 4
    private var cellW: CGFloat = 120
    private var cellH: CGFloat = 130
    private var iconSize: CGFloat = 80
    private var showLabels = true
    private var scrollOffset: CGFloat = 0
    private var contentHeight: CGFloat = 0

    static let titleHeight: CGFloat = 86

    init(folder: LPFolder, folderItemID: String) {
        self.folderItemID = folderItemID
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 28
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor(white: 0.15, alpha: 0.95).cgColor


        titleField.stringValue = folder.name
        titleField.isBordered = false
        titleField.drawsBackground = false
        titleField.focusRingType = .none
        titleField.alignment = .center
        titleField.font = .systemFont(ofSize: 26, weight: .semibold)
        titleField.textColor = .white
        titleField.isEditable = true
        titleField.isSelectable = true
        titleField.delegate = self
        titleField.cell?.usesSingleLineMode = true
        titleField.cell?.isScrollable = true
        addSubview(titleField)

        addSubview(iconsContainer)
        setApps(folder.apps)
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(columns: Int, cellW: CGFloat, cellH: CGFloat, iconSize: CGFloat, showLabels: Bool) {
        self.cols = columns
        self.cellW = cellW
        self.cellH = cellH
        self.iconSize = iconSize
        self.showLabels = showLabels
        for v in iconViews.values { v.iconSize = iconSize; v.showLabel = showLabels }
    }

    func setApps(_ newApps: [String]) {
        apps = newApps
        for (path, v) in iconViews where !newApps.contains(path) {
            v.removeFromSuperview()
            iconViews[path] = nil
        }
        for path in newApps where iconViews[path] == nil {
            let v = IconView(item: .app(path))
            v.iconSize = iconSize
            v.showLabel = showLabels
            iconsContainer.addSubview(v)
            iconViews[path] = v
        }
    }

    /// 꺼내 가는 아이콘 뷰를 판에서 떼어낸다
    func detach(_ path: String) -> IconView? {
        let v = iconViews.removeValue(forKey: path)
        apps.removeAll { $0 == path }
        return v
    }

    func adopt(_ view: IconView, for path: String) {
        iconViews[path] = view
        if view.superview !== iconsContainer {
            let f = view.superview.map { iconsContainer.convert(view.frame, from: $0) } ?? view.frame
            view.removeFromSuperview()
            iconsContainer.addSubview(view)
            view.frame = f
        }
    }

    // MARK: 배치

    var rowsNeeded: Int { max(1, Int(ceil(Double(max(apps.count, 1)) / Double(cols)))) }

    /// 판의 알맞은 크기
    func preferredSize(maxHeight: CGFloat) -> NSSize {
        let w = CGFloat(cols) * cellW + 40
        contentHeight = CGFloat(rowsNeeded) * cellH
        let h = min(FolderPanelView.titleHeight + contentHeight + 24, maxHeight)
        return NSSize(width: w, height: h)
    }

    override func layout() {
        super.layout()
        titleField.frame = NSRect(x: 30, y: 26, width: bounds.width - 60, height: 36)
        let visibleH = bounds.height - FolderPanelView.titleHeight - 24
        scrollOffset = max(0, min(scrollOffset, max(0, contentHeight - visibleH)))
        iconsContainer.frame = NSRect(x: 20, y: FolderPanelView.titleHeight - scrollOffset,
                                      width: CGFloat(cols) * cellW, height: max(contentHeight, visibleH))
        layoutIcons(animated: false)
    }

    func cellFrame(_ index: Int) -> CGRect {
        CGRect(x: CGFloat(index % cols) * cellW, y: CGFloat(index / cols) * cellH, width: cellW, height: cellH)
    }

    func layoutIcons(animated: Bool, except: String? = nil) {
        let apply = {
            for (i, path) in self.apps.enumerated() where path != except {
                guard let v = self.iconViews[path] else { continue }
                if animated { v.animator().frame = self.cellFrame(i) } else { v.frame = self.cellFrame(i) }
            }
        }
        if animated {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = Motion.reorderDuration
                ctx.timingFunction = Motion.ease
                ctx.allowsImplicitAnimation = true
                apply()
            }
        } else {
            apply()
        }
    }

    /// 판 좌표의 점 → 앱 경로 (아이콘 위일 때만)
    func app(at point: CGPoint) -> String? {
        let p = iconsContainer.convert(point, from: self)
        for (i, path) in apps.enumerated() {
            let cell = cellFrame(i)
            let top = IconView.iconTop(cellHeight: cellH, iconSize: iconSize, showLabel: showLabels)
            let hit = CGRect(x: cell.midX - iconSize / 2 - 6, y: cell.minY + top - 6,
                             width: iconSize + 12, height: iconSize + (showLabels ? 30 : 12))
            if hit.contains(p) { return path }
        }
        return nil
    }

    /// 판 좌표의 점 → 놓일 칸 번호
    func slot(at point: CGPoint) -> Int {
        let p = iconsContainer.convert(point, from: self)
        let c = max(0, min(cols - 1, Int(p.x / cellW)))
        let r = max(0, Int(p.y / cellH))
        return min(r * cols + c, max(0, apps.count - 1))
    }

    func scroll(by dy: CGFloat) {
        scrollOffset -= dy
        needsLayout = true
    }

    func setJiggle(_ on: Bool) {
        for v in iconViews.values { v.setJiggle(on) }
    }

    // MARK: 이름 바꾸기

    func controlTextDidEndEditing(_ obj: Notification) {
        recenterTitle()
        onRename?(titleField.stringValue)
    }

    /// 한글 입력기가 글자 속성을 바꿔 넣으면서 가운데 정렬이 풀리는 것을 되돌린다
    func recenterTitle() {
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        para.lineBreakMode = .byTruncatingTail
        titleField.attributedStringValue = NSAttributedString(string: titleField.stringValue, attributes: [
            .font: NSFont.systemFont(ofSize: 26, weight: .semibold),
            .foregroundColor: NSColor.white,
            .paragraphStyle: para,
        ])
        titleField.alignment = .center
    }

    func controlTextDidChange(_ obj: Notification) {
        titleField.currentEditor()?.alignment = .center
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) ||
            commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            window?.makeFirstResponder(nil)
            recenterTitle()
            onRename?(titleField.stringValue)
            return true
        }
        return false
    }
}
