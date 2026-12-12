# PadTab

macOS Tahoe 에서 사라진 **런치패드**와 **AltTab 식 창 전환기**를 한 앱에 합친 개인용 메뉴 막대 앱.
앱스토어 배포용이 아니며, 비공개 시스템 기능(트랙패드 원시 터치, 창 포커스)을 쓴다.

## 기능

### 런치패드
- 전체 화면 아이콘 격자, 쪽(page) 넘기기 — 두 손가락 가로 쓸기 / 마우스 휠 / ← → / 아래 점 클릭
- **가로 × 세로 칸 수**, 아이콘 크기, 아이콘 간격 설정
- **쓸기 방향 설정** — 왼쪽으로 쓸면 이전 쪽(기본) 또는 손가락 따라가기
- **아이폰처럼 길게 누르면 흔들림(편집) 모드**, 끌어서 위치 이동, 화면 끝으로 끌면 옆 쪽으로
- **폴더** — 앱을 다른 앱 위에 잠깐 올려두면 폴더 생성(이름은 앱 분류에서 자동), 폴더 이름 바꾸기, 폴더 안 순서 변경, 밖으로 끌어내기, 오른쪽 클릭 → 폴더 해제
- 검색 — 한글 초성(ㅅㅍ → 사파리), 영문 파일 이름(safari) 모두, ↑↓←→ 로 고르고 ↩ 로 실행
- 오른쪽 클릭 → Finder 에서 보기 / 런치패드에서 숨기기 (설정에서 되살리기)
- 배경: 뒤 화면 반투명 / 바탕화면 흐리게 / 어둡게
- 새로 설치·삭제된 앱 자동 반영, 배치는 `~/Library/Application Support/PadTab/layout.json`

### 트랙패드 오므리기 제스처
- 손가락 오므리기(기본 엄지+네 손가락 = 5개, 3·4개로 바꿀 수 있음) → 런치패드 열기, 벌리기 → 닫기 (설정에서 스위치로 켜고 끄기, 민감도)

### 앱 전환기 (AltTab)
- **⌥⇥**(기본) 또는 **⌘⇥**(시스템 전환기 대체)로 창 단위/앱 단위 전환
- 창 미리보기(화면 기록 권한), 최소화된 창·가린 앱 포함
- 열린 동안: ⇥/⇧⇥/←→↑↓ 이동, 손 떼면 전환, `W` 창 닫기 · `M` 최소화 · `H` 가리기 · `Q` 종료 · `Esc` 취소

### 기타
- 전역 단축키(기본 ⌃⌥Space) — 설정에서 바꾸기
- Dock 에 PadTab 을 넣고 누르면 런치패드
- 로그인 시 실행
- 외부 호출: `open padtab://toggle`, `PadTab --toggle`, `PadTab --settings`

## 설치

GitHub Releases 의 `PadTab-<버전>.dmg` 를 열고 PadTab 을 Applications 로 끌어 넣은 뒤 실행.
처음 실행하면 안내 창이 뜬다 — **켜러 가기** 를 누르면 시스템 설정의 해당 목록이 열리고,
켜야 할 곳이 주황색으로 깜빡인다. 스위치를 켜면 자동으로 다음 단계로 넘어간다.
로그인 시 자동 실행은 처음 실행 때 켜진다 (설정 → 일반에서 끌 수 있음).

## 개발자용 빌드

Xcode 라이선스 동의 없이 Command Line Tools 로 빌드한다. 개발자 인증서(Apple Development)가
있으면 그걸로 서명해 다시 빌드해도 권한이 유지된다.

```bash
scripts/build-app.sh             # build/PadTab.app
scripts/build-app.sh --install   # /Applications/PadTab.app 설치 후 실행
scripts/make-dmg.sh              # build/PadTab-<버전>.dmg
.build/debug/PadTab --selftest   # 배치 로직 자체 시험 (swift build 후)
```

## 권한

| 권한 | 필요한 기능 |
|---|---|
| 손쉬운 사용 | 앱 전환기 (키 가로채기, 창 올리기) |
| 화면 기록 | 앱 전환기 창 미리보기 (없으면 아이콘으로) |
| 없음 | 런치패드, 오므리기 제스처, 단축키 |

권한은 처음 실행 때 안내 창이 단계별로 도와준다 (메뉴 막대 → 권한 항목으로 다시 열 수 있음).

## 구조

```
Sources/PadTab/
  App/          AppDelegate(메뉴 막대·설정 반영), SettingsWindow(SwiftUI 설정)
  Launchpad/    AppCatalog(앱 목록·아이콘), LayoutStore(쪽·폴더 배치),
                LaunchpadView(격자·끌기·검색), FolderPanelView, IconView, LaunchpadController
  Gesture/      PinchDetector (MultitouchSupport)
  Switcher/     Switcher(이벤트 탭), WindowInventory, SwitcherPanel, Thumbnails, PrivateAPI
  Support/      Settings, HotKeyCenter, Permissions, RemoteCommand, SelfTest
```
