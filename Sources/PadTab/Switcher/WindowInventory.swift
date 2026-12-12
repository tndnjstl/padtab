import AppKit
import ApplicationServices

final class WindowEntry {
    let pid: pid_t
    let windowID: CGWindowID?
    let appName: String
    let icon: NSImage
    var title: String
    var axElement: AXUIElement?
    var isMinimized: Bool
    var isHiddenApp: Bool
    var thumbnail: NSImage?
    let bundleURL: URL?

    init(pid: pid_t, windowID: CGWindowID?, appName: String, icon: NSImage, title: String,
         axElement: AXUIElement?, isMinimized: Bool, isHiddenApp: Bool, bundleURL: URL?) {
        self.pid = pid
        self.windowID = windowID
        self.appName = appName
        self.icon = icon
        self.title = title
        self.axElement = axElement
        self.isMinimized = isMinimized
        self.isHiddenApp = isHiddenApp
        self.bundleURL = bundleURL
    }

    var displayTitle: String { title.isEmpty || title == appName ? appName : title }
}

/// 지금 열린 창 목록 (앞에 있는 창부터)
enum WindowInventory {
    private struct AXWindow {
        let element: AXUIElement
        let id: CGWindowID?
        let title: String
        let minimized: Bool
        let standard: Bool
    }

    static func build(appMode: Bool, includeMinimized: Bool) -> [WindowEntry] {
        let myPID = ProcessInfo.processInfo.processIdentifier
        let regularApps = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.processIdentifier != myPID
        }
        var appByPID: [pid_t: NSRunningApplication] = [:]
        for app in regularApps { appByPID[app.processIdentifier] = app }

        var axCache: [pid_t: [AXWindow]] = [:]
        func axWindows(_ pid: pid_t) -> [AXWindow] {
            if let cached = axCache[pid] { return cached }
            let list = readAXWindows(pid)
            axCache[pid] = list
            return list
        }

        var entries: [WindowEntry] = []
        var seen = Set<CGWindowID>()

        // 1) 화면에 보이는 창 (앞에서부터)
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        let infos = (CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]]) ?? []
        for info in infos {
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                  let app = appByPID[pid],
                  let wid = info[kCGWindowNumber as String] as? CGWindowID,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0.01,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict),
                  bounds.width >= 60, bounds.height >= 60 else { continue }
            let ax = axWindows(pid).first { $0.id == wid }
            // AX 로 확인되는 창이면 일반 창만 (팔레트·툴팁 제외)
            if let ax, !ax.standard { continue }
            let cgTitle = info[kCGWindowName as String] as? String ?? ""
            entries.append(WindowEntry(
                pid: pid, windowID: wid, appName: app.localizedName ?? "앱",
                icon: app.icon ?? NSWorkspace.shared.icon(forFile: app.bundleURL?.path ?? ""),
                title: ax?.title ?? cgTitle, axElement: ax?.element, isMinimized: false,
                isHiddenApp: false, bundleURL: app.bundleURL))
            seen.insert(wid)
        }

        // 2) 다른 데스크톱(Space)·전체 화면에 있는 창 — AltTab 처럼 모두 보여 준다
        let allInfos = (CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
        for info in allInfos {
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  (info[kCGWindowIsOnscreen as String] as? Bool) != true,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                  let app = appByPID[pid], !app.isHidden,
                  let wid = info[kCGWindowNumber as String] as? CGWindowID, !seen.contains(wid),
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0.01,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict),
                  bounds.width >= 100, bounds.height >= 100,
                  PrivateAPI.isOnSomeSpace(wid) else { continue }
            let ax = axWindows(pid).first { $0.id == wid }
            if let ax, !ax.standard || ax.minimized { continue }  // 최소화 창은 아래에서
            let cgTitle = info[kCGWindowName as String] as? String ?? ""
            entries.append(WindowEntry(
                pid: pid, windowID: wid, appName: app.localizedName ?? "앱",
                icon: app.icon ?? NSWorkspace.shared.icon(forFile: app.bundleURL?.path ?? ""),
                title: ax?.title ?? cgTitle, axElement: ax?.element, isMinimized: false,
                isHiddenApp: false, bundleURL: app.bundleURL))
            seen.insert(wid)
        }

        // 3) 최소화된 창, 가려진(⌘H) 앱의 창
        if includeMinimized {
            for app in regularApps {
                let pid = app.processIdentifier
                for w in axWindows(pid) where w.standard {
                    if let id = w.id, seen.contains(id) { continue }
                    guard w.minimized || app.isHidden else { continue }
                    entries.append(WindowEntry(
                        pid: pid, windowID: w.id, appName: app.localizedName ?? "앱",
                        icon: app.icon ?? NSImage(), title: w.title, axElement: w.element,
                        isMinimized: w.minimized, isHiddenApp: app.isHidden, bundleURL: app.bundleURL))
                    if let id = w.id { seen.insert(id) }
                }
            }
        }

        // 최근에 포커스를 받은 순서로 (기록 없는 창은 화면 겹침 순서대로 뒤에)
        let history = FocusHistory.shared
        entries = entries.enumerated().sorted { a, b in
            let ra = history.rank(a.element.windowID).map { $0 } ?? (100_000 + a.offset)
            let rb = history.rank(b.element.windowID).map { $0 } ?? (100_000 + b.offset)
            return ra < rb
        }.map(\.element)
        // 지금 포커스된 창이 맨 앞이 아니면(기록이 늦은 경우) 화면 맨 앞 창을 맨 앞으로
        if let front = NSWorkspace.shared.frontmostApplication?.processIdentifier,
           let first = entries.first, first.pid != front,
           let idx = entries.firstIndex(where: { $0.pid == front && !$0.isMinimized }) {
            entries.insert(entries.remove(at: idx), at: 0)
        }

        guard appMode else { return entries }

        // 앱 단위: 앱마다 맨 앞 창 하나, 창 없는 앱도 뒤에 붙인다
        var result: [WindowEntry] = []
        var pids = Set<pid_t>()
        for e in entries where !pids.contains(e.pid) {
            pids.insert(e.pid)
            e.title = e.appName
            result.append(e)
        }
        for app in regularApps where !pids.contains(app.processIdentifier) {
            result.append(WindowEntry(
                pid: app.processIdentifier, windowID: nil, appName: app.localizedName ?? "앱",
                icon: app.icon ?? NSImage(), title: app.localizedName ?? "", axElement: nil,
                isMinimized: false, isHiddenApp: app.isHidden, bundleURL: app.bundleURL))
        }
        return result
    }

    private static func readAXWindows(_ pid: pid_t) -> [AXWindow] {
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.15)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else { return [] }
        return windows.map { w in
            AXWindow(element: w, id: PrivateAPI.windowID(of: w),
                     title: stringAttr(w, kAXTitleAttribute) ?? "",
                     minimized: boolAttr(w, kAXMinimizedAttribute) ?? false,
                     standard: isStandard(w))
        }
    }

    private static func isStandard(_ w: AXUIElement) -> Bool {
        let subrole = stringAttr(w, kAXSubroleAttribute)
        return subrole == nil || subrole == (kAXStandardWindowSubrole as String) || subrole == (kAXDialogSubrole as String)
    }

    static func stringAttr(_ e: AXUIElement, _ attr: String) -> String? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, attr as CFString, &v) == .success else { return nil }
        return v as? String
    }

    static func boolAttr(_ e: AXUIElement, _ attr: String) -> Bool? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, attr as CFString, &v) == .success else { return nil }
        return (v as? NSNumber)?.boolValue
    }

    // MARK: 동작

    static func focus(_ e: WindowEntry) {
        guard let app = NSRunningApplication(processIdentifier: e.pid) else { return }
        if app.isHidden { app.unhide() }
        if e.isMinimized, let ax = e.axElement {
            AXUIElementSetAttributeValue(ax, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        }
        guard let wid = e.windowID else {
            // 창 없는 앱: Dock 아이콘 누른 것처럼 다시 열기 (새 창이 뜬다)
            if let url = e.bundleURL {
                NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            } else {
                app.activate()
            }
            return
        }
        FocusHistory.shared.touch(wid)
        if !PrivateAPI.focus(pid: e.pid, windowID: wid) {
            app.activate()
        }
        if let ax = e.axElement {
            AXUIElementPerformAction(ax, kAXRaiseAction as CFString)
            AXUIElementSetAttributeValue(ax, kAXMainAttribute as CFString, kCFBooleanTrue)
        } else {
            // 다른 데스크톱의 창: 그 창의 AX 핸들을 찾아 직접 올려야 macOS 가 그 데스크톱으로 넘어간다
            // (Finder 처럼 지금 데스크톱에도 창이 있는 앱은 앱만 앞으로 와서는 안 넘어감)
            let pid = e.pid
            DispatchQueue.global(qos: .userInteractive).async {
                let ax = PrivateAPI.axWindowOnOtherSpace(pid: pid, windowID: wid)
                DispatchQueue.main.async {
                    guard let ax else { return }
                    AXUIElementPerformAction(ax, kAXRaiseAction as CFString)
                    AXUIElementSetAttributeValue(ax, kAXMainAttribute as CFString, kCFBooleanTrue)
                    _ = PrivateAPI.focus(pid: pid, windowID: wid)
                }
            }
        }
    }

    static func close(_ e: WindowEntry) {
        guard let ax = e.axElement else { return }
        var button: CFTypeRef?
        if AXUIElementCopyAttributeValue(ax, kAXCloseButtonAttribute as CFString, &button) == .success, let button {
            AXUIElementPerformAction(button as! AXUIElement, kAXPressAction as CFString)
        }
    }

    static func minimize(_ e: WindowEntry) {
        guard let ax = e.axElement else { return }
        AXUIElementSetAttributeValue(ax, kAXMinimizedAttribute as CFString,
                                     (e.isMinimized ? kCFBooleanFalse : kCFBooleanTrue) as CFTypeRef)
    }

    static func quit(_ e: WindowEntry) {
        NSRunningApplication(processIdentifier: e.pid)?.terminate()
    }

    static func hideApp(_ e: WindowEntry) {
        NSRunningApplication(processIdentifier: e.pid)?.hide()
    }
}
