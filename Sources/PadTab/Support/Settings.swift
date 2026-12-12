import AppKit
import Carbon
import Combine

/// 단축키 하나 (가상 키 코드 + 수정키).
struct HotKeySpec: Codable, Equatable {
    var keyCode: UInt32
    var modifiers: UInt  // NSEvent.ModifierFlags.rawValue (command/option/control/shift 만)

    static let defaultLaunchpad = HotKeySpec(
        keyCode: UInt32(kVK_Space),
        modifiers: NSEvent.ModifierFlags([.control, .option]).rawValue)

    var flags: NSEvent.ModifierFlags { NSEvent.ModifierFlags(rawValue: modifiers) }

    var carbonModifiers: UInt32 {
        var m: UInt32 = 0
        if flags.contains(.command) { m |= UInt32(cmdKey) }
        if flags.contains(.option) { m |= UInt32(optionKey) }
        if flags.contains(.control) { m |= UInt32(controlKey) }
        if flags.contains(.shift) { m |= UInt32(shiftKey) }
        return m
    }

    var display: String {
        var s = ""
        if flags.contains(.control) { s += "⌃" }
        if flags.contains(.option) { s += "⌥" }
        if flags.contains(.shift) { s += "⇧" }
        if flags.contains(.command) { s += "⌘" }
        return s + KeyNames.name(for: keyCode)
    }
}

enum KeyNames {
    static func name(for keyCode: UInt32) -> String {
        switch Int(keyCode) {
        case kVK_Space: return "Space"
        case kVK_Tab: return "⇥"
        case kVK_Return: return "↩"
        case kVK_Escape: return "⎋"
        case kVK_Delete: return "⌫"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_UpArrow: return "↑"
        case kVK_DownArrow: return "↓"
        case kVK_F1: return "F1"
        case kVK_F2: return "F2"
        case kVK_F3: return "F3"
        case kVK_F4: return "F4"
        case kVK_F5: return "F5"
        case kVK_F6: return "F6"
        case kVK_F7: return "F7"
        case kVK_F8: return "F8"
        case kVK_F9: return "F9"
        case kVK_F10: return "F10"
        case kVK_F11: return "F11"
        case kVK_F12: return "F12"
        case kVK_F13: return "F13"
        case kVK_F14: return "F14"
        case kVK_F15: return "F15"
        case kVK_F16: return "F16"
        case kVK_F17: return "F17"
        case kVK_F18: return "F18"
        case kVK_F19: return "F19"
        default: return translated(keyCode) ?? "#\(keyCode)"
        }
    }

    /// 현재 영문 자판 기준으로 키 이름을 얻는다 (한글 입력기 상태여도 영문으로).
    private static func translated(_ keyCode: UInt32) -> String? {
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        return data.withUnsafeBytes { buf -> String? in
            guard let layout = buf.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return nil }
            var deadKeys: UInt32 = 0
            var chars = [UniChar](repeating: 0, count: 4)
            var length = 0
            let status = UCKeyTranslate(layout, UInt16(keyCode), UInt16(kUCKeyActionDisplay), 0,
                                        UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit),
                                        &deadKeys, chars.count, &length, &chars)
            guard status == noErr, length > 0 else { return nil }
            return String(utf16CodeUnits: chars, count: length).uppercased()
        }
    }
}

enum LaunchpadBackground: String, CaseIterable, Identifiable {
    case wallpaper  // 바탕화면 그림을 흐리게 (예전 런치패드 느낌)
    case blur       // 뒤에 있는 창들을 반투명하게
    case dark       // 어두운 단색
    var id: String { rawValue }
    var title: String {
        switch self {
        case .wallpaper: return "바탕화면 흐리게"
        case .blur: return "뒤 화면 반투명"
        case .dark: return "어두운 배경"
        }
    }
}

enum SwitcherTrigger: String, CaseIterable, Identifiable {
    case option   // ⌥⇥
    case command  // ⌘⇥ (시스템 앱 전환기 대신)
    var id: String { rawValue }
    var title: String { self == .option ? "⌥ Option + ⇥ Tab" : "⌘ Command + ⇥ Tab (기본 앱 전환 대체)" }
}

/// 모든 설정. 값이 바뀌면 바로 저장되고 objectWillChange 로 알린다.
final class Settings: ObservableObject {
    static let shared = Settings()
    private let d = UserDefaults.standard

    // 런치패드
    @Published var columns: Int { didSet { d.set(columns, forKey: "columns") } }
    @Published var rows: Int { didSet { d.set(rows, forKey: "rows") } }
    @Published var iconSize: Double { didSet { d.set(iconSize, forKey: "iconSize") } }
    @Published var background: LaunchpadBackground { didSet { d.set(background.rawValue, forKey: "background") } }
    @Published var launchpadHotKey: HotKeySpec? { didSet { saveCodable(launchpadHotKey, "launchpadHotKey") } }
    @Published var hiddenApps: [String] { didSet { d.set(hiddenApps, forKey: "hiddenApps") } }
    @Published var showLabels: Bool { didSet { d.set(showLabels, forKey: "showLabels") } }
    /// 0(좁게) ~ 1(넓게)
    @Published var iconSpacing: Double { didSet { d.set(iconSpacing, forKey: "iconSpacing") } }
    /// true: 왼쪽으로 쓸면 이전 쪽, 오른쪽으로 쓸면 다음 쪽 (자연스러운 스크롤 끈 느낌)
    @Published var reverseSwipe: Bool { didSet { d.set(reverseSwipe, forKey: "reverseSwipe") } }

    // 제스처
    @Published var pinchEnabled: Bool { didSet { d.set(pinchEnabled, forKey: "pinchEnabled") } }
    @Published var pinchFingers: Int { didSet { d.set(pinchFingers, forKey: "pinchFingers") } }
    @Published var spreadToClose: Bool { didSet { d.set(spreadToClose, forKey: "spreadToClose") } }
    @Published var pinchSensitivity: Double { didSet { d.set(pinchSensitivity, forKey: "pinchSensitivity") } }

    // 앱 전환 (AltTab)
    @Published var switcherEnabled: Bool { didSet { d.set(switcherEnabled, forKey: "switcherEnabled") } }
    @Published var switcherTrigger: SwitcherTrigger { didSet { d.set(switcherTrigger.rawValue, forKey: "switcherTrigger") } }
    @Published var switcherThumbnails: Bool { didSet { d.set(switcherThumbnails, forKey: "switcherThumbnails") } }
    @Published var switcherAppMode: Bool { didSet { d.set(switcherAppMode, forKey: "switcherAppMode") } }
    @Published var switcherIncludeMinimized: Bool { didSet { d.set(switcherIncludeMinimized, forKey: "switcherIncludeMinimized") } }
    /// true: 수정키를 떼도 목록이 남아 있고 ↩·클릭으로 고른다
    @Published var switcherStayOpen: Bool { didSet { d.set(switcherStayOpen, forKey: "switcherStayOpen") } }

    // 일반
    @Published var showMenuBarIcon: Bool { didSet { d.set(showMenuBarIcon, forKey: "showMenuBarIcon") } }

    private init() {
        d.register(defaults: [
            "columns": 7, "rows": 5, "iconSize": 88.0, "background": LaunchpadBackground.blur.rawValue,
            "showLabels": true, "iconSpacing": 0.3, "reverseSwipe": true,
            "pinchEnabled": true, "pinchFingers": 4, "spreadToClose": true, "pinchSensitivity": 0.5,
            "switcherEnabled": true, "switcherTrigger": SwitcherTrigger.option.rawValue,
            "switcherThumbnails": true, "switcherAppMode": false, "switcherIncludeMinimized": true, "switcherStayOpen": false,
            "showMenuBarIcon": true,
        ])
        columns = d.integer(forKey: "columns")
        rows = d.integer(forKey: "rows")
        iconSize = d.double(forKey: "iconSize")
        background = LaunchpadBackground(rawValue: d.string(forKey: "background") ?? "") ?? .blur
        hiddenApps = d.stringArray(forKey: "hiddenApps") ?? []
        showLabels = d.bool(forKey: "showLabels")
        iconSpacing = d.double(forKey: "iconSpacing")
        reverseSwipe = d.bool(forKey: "reverseSwipe")
        pinchEnabled = d.bool(forKey: "pinchEnabled")
        pinchFingers = d.integer(forKey: "pinchFingers")
        spreadToClose = d.bool(forKey: "spreadToClose")
        pinchSensitivity = d.double(forKey: "pinchSensitivity")
        switcherEnabled = d.bool(forKey: "switcherEnabled")
        switcherTrigger = SwitcherTrigger(rawValue: d.string(forKey: "switcherTrigger") ?? "") ?? .option
        switcherThumbnails = d.bool(forKey: "switcherThumbnails")
        switcherAppMode = d.bool(forKey: "switcherAppMode")
        switcherIncludeMinimized = d.bool(forKey: "switcherIncludeMinimized")
        switcherStayOpen = d.bool(forKey: "switcherStayOpen")
        showMenuBarIcon = d.bool(forKey: "showMenuBarIcon")
        if d.object(forKey: "launchpadHotKey") == nil {
            launchpadHotKey = .defaultLaunchpad
        } else {
            launchpadHotKey = Settings.loadCodable("launchpadHotKey", d)
        }
    }

    var perPage: Int { max(1, columns * rows) }

    private func saveCodable<T: Encodable>(_ value: T?, _ key: String) {
        if let value, let data = try? JSONEncoder().encode(value) {
            d.set(data, forKey: key)
        } else {
            d.set(Data(), forKey: key)  // 빈 값 = 단축키 없음
        }
    }

    private static func loadCodable<T: Decodable>(_ key: String, _ d: UserDefaults) -> T? {
        guard let data = d.data(forKey: key), !data.isEmpty else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
}
