import AppKit

struct AppInfo: Equatable {
    let path: String
    let name: String          // 현재 언어로 보이는 이름 (예: 계산기)
    let fileName: String      // 파일 이름 (예: Calculator) — 영문 검색용
    let category: String?     // LSApplicationCategoryType
    let isSystem: Bool        // /System/Applications 소속
    let isUtility: Bool       // 유틸리티 폴더 소속
}

/// 설치된 앱 목록과 아이콘 캐시.
final class AppCatalog {
    static let shared = AppCatalog()

    private(set) var apps: [String: AppInfo] = [:]
    private var iconCache: [String: NSImage] = [:]
    private let lock = NSLock()

    static var searchRoots: [(path: String, system: Bool, utility: Bool)] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return [
            ("/System/Applications", true, false),
            ("/System/Applications/Utilities", true, true),
            ("/Applications", false, false),
            ("/Applications/Utilities", false, true),
            (home + "/Applications", false, false),
        ]
    }

    /// 앱 폴더들을 훑어 목록을 새로 만든다 (백그라운드에서 불러도 된다).
    @discardableResult
    func scan() -> [String: AppInfo] {
        var found: [String: AppInfo] = [:]
        let fm = FileManager.default
        for root in AppCatalog.searchRoots {
            guard let entries = try? fm.contentsOfDirectory(atPath: root.path) else { continue }
            for entry in entries where !entry.hasPrefix(".") {
                let full = (root.path as NSString).appendingPathComponent(entry)
                if entry.hasSuffix(".app") {
                    add(full, root.system, root.utility, into: &found)
                } else if !root.utility, entry != "Utilities", isDirectory(full) {
                    // /Applications/회사 폴더/xxx.app 같은 한 단계 아래 앱
                    if let inner = try? fm.contentsOfDirectory(atPath: full) {
                        for sub in inner where sub.hasSuffix(".app") {
                            add((full as NSString).appendingPathComponent(sub), root.system, false, into: &found)
                        }
                    }
                }
            }
        }
        lock.lock()
        apps = found
        lock.unlock()
        return found
    }

    func info(_ path: String) -> AppInfo? {
        lock.lock(); defer { lock.unlock() }
        return apps[path]
    }

    func name(_ path: String) -> String {
        info(path)?.name ?? ((path as NSString).lastPathComponent as NSString).deletingPathExtension
    }

    func icon(_ path: String) -> NSImage {
        lock.lock()
        if let cached = iconCache[path] { lock.unlock(); return cached }
        lock.unlock()
        let image = NSWorkspace.shared.icon(forFile: path)
        lock.lock()
        iconCache[path] = image
        lock.unlock()
        return image
    }

    func forgetIcons() {
        lock.lock(); iconCache.removeAll(); lock.unlock()
    }

    private func add(_ path: String, _ system: Bool, _ utility: Bool, into found: inout [String: AppInfo]) {
        let fm = FileManager.default
        var name = fm.displayName(atPath: path)
        if name.hasSuffix(".app") { name = String(name.dropLast(4)) }
        let fileName = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        let bundle = Bundle(path: path)
        let info = bundle?.infoDictionary
        // 백그라운드 전용 앱(메뉴 막대 도우미 등)도 런치패드엔 원래 나온다. 다만 숨은 시스템 도우미는 뺀다.
        if info?["LSBackgroundOnly"] as? Bool == true { return }
        let category = info?["LSApplicationCategoryType"] as? String
        found[path] = AppInfo(path: path, name: name, fileName: fileName, category: category,
                              isSystem: system, isUtility: utility)
    }

    private func isDirectory(_ path: String) -> Bool {
        var dir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &dir) && dir.boolValue
    }

    /// 앱 분류 → 폴더 기본 이름
    static func folderName(forCategory category: String?) -> String? {
        guard let c = category?.replacingOccurrences(of: "public.app-category.", with: "") else { return nil }
        if c.hasSuffix("-games") || c == "games" { return "게임" }
        let map: [String: String] = [
            "business": "비즈니스", "developer-tools": "개발 도구", "education": "교육",
            "entertainment": "엔터테인먼트", "finance": "금융", "graphics-design": "그래픽 및 디자인",
            "healthcare-fitness": "건강 및 피트니스", "lifestyle": "라이프스타일", "medical": "의료",
            "music": "음악", "news": "뉴스", "photography": "사진", "productivity": "생산성",
            "reference": "참고", "social-networking": "소셜 네트워킹", "sports": "스포츠",
            "travel": "여행", "utilities": "유틸리티", "video": "비디오", "weather": "날씨",
        ]
        return map[c]
    }
}

/// 한글 초성 검색 도우미 ("ㅅㅍ" → 사파리)
enum HangulSearch {
    private static let initials: [Character] = Array("ㄱㄲㄴㄷㄸㄹㅁㅂㅃㅅㅆㅇㅈㅉㅊㅋㅌㅍㅎ")

    static func initialsOf(_ s: String) -> String {
        var out = ""
        for scalar in s.unicodeScalars {
            let v = scalar.value
            if v >= 0xAC00 && v <= 0xD7A3 {
                out.append(initials[Int((v - 0xAC00) / 588)])
            } else {
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    static func isAllInitials(_ s: String) -> Bool {
        !s.isEmpty && s.allSatisfy { initials.contains($0) }
    }

    /// 0 = 안 맞음, 클수록 잘 맞음
    static func score(_ query: String, name: String, fileName: String) -> Int {
        let q = query.lowercased().trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return 0 }
        let n = name.lowercased()
        let f = fileName.lowercased()
        if n.hasPrefix(q) || f.hasPrefix(q) { return 100 }
        if n.split(separator: " ").contains(where: { $0.hasPrefix(q) }) { return 80 }
        if f.split(separator: " ").contains(where: { $0.hasPrefix(q) }) { return 80 }
        if n.contains(q) || f.contains(q) { return 60 }
        if isAllInitials(q) {
            let ini = initialsOf(n)
            if ini.hasPrefix(q) { return 70 }
            if ini.contains(q) { return 50 }
        }
        return 0
    }
}
