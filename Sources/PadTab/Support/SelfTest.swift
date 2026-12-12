import Foundation

/// `PadTab --selftest` : 배치 로직(옮기기·넘침·폴더)을 확인한다.
enum SelfTest {
    static func run() -> Bool {
        var failures = 0
        func check(_ cond: Bool, _ msg: String) {
            if cond { print("  통과  \(msg)") } else { print("  실패  \(msg)"); failures += 1 }
        }
        func appInfo(_ p: String, _ cat: String? = nil) -> AppInfo {
            AppInfo(path: p, name: p, fileName: p, category: cat, isSystem: false, isUtility: false)
        }
        func ids(_ s: LayoutStore) -> [[String]] { s.pages.map { $0.map(\.id) } }

        print("PadTab 자체 시험")
        var catalog: [String: AppInfo] = [:]
        for n in ["a", "b", "c", "d", "e", "f", "g"] { catalog[n] = appInfo(n, "public.app-category.productivity") }

        let s = LayoutStore(perPage: 3, fileURL: nil)
        s.setPages([[.app("a"), .app("b"), .app("c")], [.app("d"), .app("e")]])

        s.move("e", toPage: 0, index: 0)
        check(ids(s) == [["e", "a", "b"], ["c", "d"]], "앞 쪽으로 옮기면 넘친 항목이 다음 쪽으로 밀림")

        s.move("e", toPage: 1, index: 2)
        check(ids(s) == [["a", "b"], ["c", "d", "e"]], "뒤 쪽 끝으로 옮기기")

        s.move("a", toPage: 2, index: 0)
        check(ids(s) == [["b"], ["c", "d", "e"], ["a"]], "새 쪽으로 옮기기")

        let fid = s.merge("a", into: "b", catalog: catalog)
        check(fid != nil && s.folder(fid!)?.apps == ["b", "a"], "앱 위에 놓으면 폴더 생성")
        check(s.folder(fid!)?.name == "생산성", "폴더 이름은 앱 분류에서")
        s.normalize()
        check(s.pages.count == 2, "빈 쪽 정리")

        s.merge("c", into: fid!, catalog: catalog)
        check(s.folder(fid!)?.apps == ["b", "a", "c"], "폴더에 앱 추가")

        s.moveInFolder(fid!, app: "c", to: 0)
        check(s.folder(fid!)?.apps == ["c", "b", "a"], "폴더 안 순서 바꾸기")

        let remain = s.takeOut("c", from: fid!, toPage: 1, index: 0)
        check(remain == fid && s.folder(fid!)?.apps == ["b", "a"], "폴더에서 꺼내기 (2개 남음)")
        check(s.pages[1].first?.id == "c", "꺼낸 앱이 지정 위치에")

        let remain2 = s.takeOut("a", from: fid!, toPage: 0, index: 1)
        check(remain2 == nil && s.item("b") != nil && s.item(fid!) == nil, "1개 남으면 폴더 해제")

        // 동기화: 지워진 앱 제거, 새 앱 추가, 숨김
        catalog["d"] = nil
        catalog["z"] = appInfo("z")
        s.sync(with: catalog, hidden: ["e"])
        let all = Set(s.allAppPaths)
        check(!all.contains("d") && !all.contains("e") && all.contains("z"), "동기화: 삭제·숨김 제외, 새 앱 추가")
        check(s.allAppPaths.count == Set(s.allAppPaths).count, "중복 없음")

        // 칸 수 변경
        s.reflow(perPage: 2)
        check(s.pages.allSatisfy { $0.count <= 2 }, "칸 수 줄이면 다시 나눔")

        // 폴더 해제
        let f2 = s.merge("z", into: "b", catalog: catalog)!
        s.ungroup(f2)
        check(s.item(f2) == nil && s.item("b") != nil && s.item("z") != nil, "폴더 해제")

        // 초성 검색
        check(HangulSearch.score("ㅅㅍ", name: "사파리", fileName: "Safari") > 0, "초성 검색 ㅅㅍ→사파리")
        check(HangulSearch.score("saf", name: "사파리", fileName: "Safari") == 100, "영문 파일 이름 검색")
        check(HangulSearch.score("xyz", name: "사파리", fileName: "Safari") == 0, "안 맞는 검색")

        print(failures == 0 ? "전부 통과" : "실패 \(failures)건")
        return failures == 0
    }
}
