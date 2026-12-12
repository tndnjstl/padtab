import Foundation

struct LPFolder: Codable, Equatable {
    var id: String
    var name: String
    var apps: [String]
}

enum LPItem: Codable, Equatable {
    case app(String)        // 앱 경로
    case folder(LPFolder)

    var id: String {
        switch self {
        case .app(let path): return path
        case .folder(let f): return "folder:" + f.id
        }
    }

    var isFolder: Bool { if case .folder = self { return true } else { return false } }

    var folder: LPFolder? { if case .folder(let f) = self { return f } else { return nil } }
}

private struct LayoutFile: Codable {
    var version = 1
    var pages: [[LPItem]]
}

/// 런치패드 배치: 쪽(page) 목록, 각 쪽은 칸 순서대로 놓인 앱/폴더.
/// 쪽이 넘치면 넘친 항목은 다음 쪽 맨 앞으로 밀린다 (원래 런치패드와 같은 방식).
final class LayoutStore {
    private(set) var pages: [[LPItem]] = [[]]
    var perPage: Int

    private let fileURL: URL?

    init(perPage: Int, fileURL: URL? = LayoutStore.defaultURL) {
        self.perPage = max(1, perPage)
        self.fileURL = fileURL
    }

    static var defaultURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PadTab", isDirectory: true)
        return base.appendingPathComponent("layout.json")
    }

    var hasSavedLayout: Bool {
        guard let fileURL else { return false }
        return FileManager.default.fileExists(atPath: fileURL.path)
    }

    // MARK: 저장

    func load() {
        guard let fileURL, let data = try? Data(contentsOf: fileURL),
              let file = try? JSONDecoder().decode(LayoutFile.self, from: data) else { return }
        pages = file.pages.isEmpty ? [[]] : file.pages
    }

    func save() {
        guard let fileURL else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(LayoutFile(pages: pages)) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    func setPages(_ newPages: [[LPItem]]) {
        pages = newPages.isEmpty ? [[]] : newPages
    }

    // MARK: 설치된 앱과 맞추기

    /// 처음 실행: 애플 앱 → 기타(유틸리티) 폴더 → 나머지 앱 (이름순)
    func buildDefault(from catalog: [String: AppInfo], hidden: Set<String>) {
        let visible = catalog.values.filter { !hidden.contains($0.path) }
        let byName: (AppInfo, AppInfo) -> Bool = {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        let system = visible.filter { $0.isSystem && !$0.isUtility }.sorted(by: byName)
        let utilities = visible.filter { $0.isUtility }.sorted(by: byName)
        let others = visible.filter { !$0.isSystem && !$0.isUtility }.sorted(by: byName)

        var flat: [LPItem] = system.map { .app($0.path) }
        if !utilities.isEmpty {
            flat.append(.folder(LPFolder(id: UUID().uuidString, name: "기타", apps: utilities.map(\.path))))
        }
        flat += others.map { .app($0.path) }
        pages = chunk(flat)
    }

    /// 지워진 앱·숨긴 앱은 빼고, 새로 깔린 앱은 마지막 쪽에 붙인다.
    /// - Returns: 바뀐 것이 있으면 true
    @discardableResult
    func sync(with catalog: [String: AppInfo], hidden: Set<String>) -> Bool {
        let before = pages
        var seen = Set<String>()
        var newPages: [[LPItem]] = []
        for page in pages {
            var newPage: [LPItem] = []
            for item in page {
                switch item {
                case .app(let path):
                    if catalog[path] != nil, !hidden.contains(path), !seen.contains(path) {
                        seen.insert(path); newPage.append(item)
                    }
                case .folder(var folder):
                    folder.apps = folder.apps.filter { path in
                        guard catalog[path] != nil, !hidden.contains(path), !seen.contains(path) else { return false }
                        seen.insert(path); return true
                    }
                    if folder.apps.count >= 2 {
                        newPage.append(.folder(folder))
                    } else if let only = folder.apps.first {
                        newPage.append(.app(only))
                    }
                }
            }
            newPages.append(newPage)
        }
        pages = newPages.isEmpty ? [[]] : newPages

        let newApps = catalog.values
            .filter { !seen.contains($0.path) && !hidden.contains($0.path) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        for app in newApps {
            insert(.app(app.path), page: max(0, pages.count - 1), index: Int.max)
        }
        normalize()
        return before != pages
    }

    /// 칸 수(가로×세로)가 바뀌면 순서는 그대로 두고 다시 나눈다.
    func reflow(perPage newPerPage: Int) {
        perPage = max(1, newPerPage)
        pages = chunk(pages.flatMap { $0 })
    }

    // MARK: 찾기

    func locate(_ id: String) -> (page: Int, index: Int)? {
        for (p, page) in pages.enumerated() {
            if let i = page.firstIndex(where: { $0.id == id }) { return (p, i) }
        }
        return nil
    }

    func item(_ id: String) -> LPItem? {
        guard let loc = locate(id) else { return nil }
        return pages[loc.page][loc.index]
    }

    func folder(_ folderItemID: String) -> LPFolder? { item(folderItemID)?.folder }

    /// 폴더 안 앱까지 모두 (검색용)
    var allAppPaths: [String] {
        pages.flatMap { $0 }.flatMap { item -> [String] in
            switch item {
            case .app(let p): return [p]
            case .folder(let f): return f.apps
            }
        }
    }

    // MARK: 옮기기

    @discardableResult
    func remove(_ id: String) -> LPItem? {
        guard let loc = locate(id) else { return nil }
        return pages[loc.page].remove(at: loc.index)
    }

    /// 지정한 쪽·칸에 넣고, 넘치면 다음 쪽으로 밀어낸다.
    func insert(_ item: LPItem, page: Int, index: Int) {
        var p = max(0, page)
        while pages.count <= p { pages.append([]) }
        let i = max(0, min(index, pages[p].count))
        pages[p].insert(item, at: i)
        while pages[p].count > perPage {
            let overflow = pages[p].removeLast()
            p += 1
            if pages.count <= p { pages.append([]) }
            pages[p].insert(overflow, at: 0)
        }
    }

    /// 항목을 (쪽, 칸)으로 옮긴다. 칸 번호는 '옮긴 뒤 그 쪽에서의 위치'.
    func move(_ id: String, toPage page: Int, index: Int) {
        guard let item = remove(id) else { return }
        insert(item, page: page, index: index)
    }

    /// 빈 쪽 정리 (최소 한 쪽은 남김)
    func normalize() {
        pages.removeAll { $0.isEmpty }
        if pages.isEmpty { pages = [[]] }
    }

    // MARK: 폴더

    /// dragged 를 target 위에 놓았을 때: target 이 앱이면 새 폴더, 폴더면 그 안에 넣는다.
    /// - Returns: 폴더 항목 id
    @discardableResult
    func merge(_ draggedID: String, into targetID: String, catalog: [String: AppInfo]) -> String? {
        guard draggedID != targetID,
              let dragged = item(draggedID), case .app(let draggedPath) = dragged,
              let targetLoc = locate(targetID) else { return nil }
        let target = pages[targetLoc.page][targetLoc.index]
        switch target {
        case .folder(var folder):
            folder.apps.append(draggedPath)
            pages[targetLoc.page][targetLoc.index] = .folder(folder)
            remove(draggedID)
            return LPItem.folder(folder).id
        case .app(let targetPath):
            let category = catalog[targetPath]?.category ?? catalog[draggedPath]?.category
            let name = AppCatalog.folderName(forCategory: category) ?? "폴더"
            let folder = LPFolder(id: UUID().uuidString, name: name, apps: [targetPath, draggedPath])
            pages[targetLoc.page][targetLoc.index] = .folder(folder)
            remove(draggedID)
            return LPItem.folder(folder).id
        }
    }

    func renameFolder(_ folderItemID: String, to name: String) {
        guard let loc = locate(folderItemID), var f = pages[loc.page][loc.index].folder else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        f.name = trimmed.isEmpty ? f.name : trimmed
        pages[loc.page][loc.index] = .folder(f)
    }

    func moveInFolder(_ folderItemID: String, app: String, to index: Int) {
        guard let loc = locate(folderItemID), var f = pages[loc.page][loc.index].folder,
              let from = f.apps.firstIndex(of: app) else { return }
        f.apps.remove(at: from)
        f.apps.insert(app, at: max(0, min(index, f.apps.count)))
        pages[loc.page][loc.index] = .folder(f)
    }

    /// 폴더에서 앱을 꺼내 (page, index) 에 놓는다. 폴더에 1개만 남으면 폴더를 풀고, 0개면 없앤다.
    /// - Returns: 폴더가 남아 있으면 그 id, 풀렸으면 nil
    @discardableResult
    func takeOut(_ app: String, from folderItemID: String, toPage page: Int, index: Int) -> String? {
        guard let loc = locate(folderItemID), var f = pages[loc.page][loc.index].folder else { return nil }
        f.apps.removeAll { $0 == app }
        var remainingID: String? = folderItemID
        if f.apps.count >= 2 {
            pages[loc.page][loc.index] = .folder(f)
        } else if let only = f.apps.first {
            pages[loc.page][loc.index] = .app(only)
            remainingID = nil
        } else {
            pages[loc.page].remove(at: loc.index)
            remainingID = nil
        }
        insert(.app(app), page: page, index: index)
        return remainingID
    }

    /// 폴더 해제: 안의 앱들을 폴더 자리부터 차례로 놓는다.
    func ungroup(_ folderItemID: String) {
        guard let loc = locate(folderItemID), let f = pages[loc.page][loc.index].folder else { return }
        pages[loc.page].remove(at: loc.index)
        for (k, app) in f.apps.enumerated() {
            insert(.app(app), page: loc.page, index: loc.index + k)
        }
    }

    /// 앱을 배치에서 뺀다 (폴더 안에 있어도)
    func removeApp(_ path: String) {
        for p in pages.indices {
            for i in pages[p].indices.reversed() {
                switch pages[p][i] {
                case .app(let x) where x == path:
                    pages[p].remove(at: i)
                case .folder(var f) where f.apps.contains(path):
                    f.apps.removeAll { $0 == path }
                    if f.apps.count >= 2 { pages[p][i] = .folder(f) }
                    else if let only = f.apps.first { pages[p][i] = .app(only) }
                    else { pages[p].remove(at: i) }
                default: break
                }
            }
        }
    }

    // MARK: 내부

    private func chunk(_ flat: [LPItem]) -> [[LPItem]] {
        guard !flat.isEmpty else { return [[]] }
        return stride(from: 0, to: flat.count, by: perPage).map {
            Array(flat[$0 ..< min($0 + perPage, flat.count)])
        }
    }
}
