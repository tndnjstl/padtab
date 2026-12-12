import AppKit
import ServiceManagement
import SwiftUI

final class SettingsWindowController: NSObject, NSWindowDelegate {
    static let shared = SettingsWindowController()
    private var window: NSWindow?

    var isVisible: Bool { window?.isVisible ?? false }

    func show() {
        if window == nil {
            let hosting = NSHostingController(rootView: SettingsView())
            let w = NSWindow(contentViewController: hosting)
            w.title = "PadTab 설정"
            w.styleMask = [.titled, .closable, .miniaturizable]
            w.isReleasedWhenClosed = false
            w.delegate = self
            w.setContentSize(NSSize(width: 560, height: 520))
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

struct SettingsView: View {
    var body: some View {
        TabView {
            LaunchpadSettings().tabItem { Label("런치패드", systemImage: "square.grid.3x3") }
            GestureSettings().tabItem { Label("제스처", systemImage: "hand.pinch") }
            SwitcherSettings().tabItem { Label("앱 전환", systemImage: "rectangle.stack") }
            GeneralSettings().tabItem { Label("일반", systemImage: "gearshape") }
        }
        .padding(16)
        .frame(width: 560, height: 520)
    }
}

// MARK: 런치패드

private struct LaunchpadSettings: View {
    @ObservedObject private var s = Settings.shared
    @State private var confirmReset = false

    var body: some View {
        Form {
            Section("칸 배치") {
                Stepper("가로 \(s.columns)칸", value: $s.columns, in: 3 ... 14)
                Stepper("세로 \(s.rows)칸", value: $s.rows, in: 2 ... 10)
                Text("한 쪽에 \(s.columns * s.rows)개").foregroundStyle(.secondary).font(.caption)
                HStack {
                    Text("아이콘 크기")
                    Slider(value: $s.iconSize, in: 48 ... 160, step: 4)
                    Text("\(Int(s.iconSize))").monospacedDigit().frame(width: 36)
                }
                HStack {
                    Text("아이콘 간격")
                    Slider(value: $s.iconSpacing, in: 0 ... 1)
                    Text(s.iconSpacing < 0.34 ? "좁게" : (s.iconSpacing > 0.66 ? "넓게" : "보통")).frame(width: 36)
                }
                Toggle("앱 이름 표시", isOn: $s.showLabels)
            }
            Section("쪽 넘기기 (두 손가락 가로 쓸기)") {
                Picker("방향", selection: $s.reverseSwipe) {
                    Text("왼쪽으로 쓸면 이전 쪽 · 오른쪽이면 다음 쪽").tag(true)
                    Text("왼쪽으로 쓸면 다음 쪽 (손가락 따라가기)").tag(false)
                }
                .pickerStyle(.radioGroup)
            }
            Section("모양") {
                Picker("배경", selection: $s.background) {
                    ForEach(LaunchpadBackground.allCases) { Text($0.title).tag($0) }
                }
            }
            Section("열기") {
                HotKeyRecorder(title: "단축키", spec: $s.launchpadHotKey)
                Text("메뉴 막대 아이콘, Dock 에 넣은 PadTab 아이콘, 트랙패드 오므리기로도 열 수 있습니다.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("숨긴 앱") {
                if s.hiddenApps.isEmpty {
                    Text("없음 (아이콘을 오른쪽 클릭 → 런치패드에서 숨기기)").foregroundStyle(.secondary)
                } else {
                    ForEach(s.hiddenApps, id: \.self) { path in
                        HStack {
                            Image(nsImage: AppCatalog.shared.icon(path)).resizable().frame(width: 20, height: 20)
                            Text(AppCatalog.shared.name(path))
                            Spacer()
                            Button("다시 보이기") {
                                s.hiddenApps.removeAll { $0 == path }
                                LaunchpadController.shared.resyncApps()
                            }
                        }
                    }
                }
            }
            Section {
                Button("배치를 처음 상태로 (이름순)…") { confirmReset = true }
                    .confirmationDialog("폴더와 순서를 모두 지우고 처음 상태로 되돌릴까요?", isPresented: $confirmReset) {
                        Button("되돌리기", role: .destructive) { LaunchpadController.shared.resyncApps(resetLayout: true) }
                    }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: 제스처

private struct GestureSettings: View {
    @ObservedObject private var s = Settings.shared
    @State private var status = ""

    var body: some View {
        Form {
            Section("트랙패드") {
                Toggle("손가락 오므리기로 런치패드 열기", isOn: $s.pinchEnabled)
                Picker("손가락 수", selection: $s.pinchFingers) {
                    Text("3개").tag(3)
                    Text("4개 (엄지 + 세 손가락)").tag(4)
                    Text("5개 (엄지 + 네 손가락)").tag(5)
                }
                .disabled(!s.pinchEnabled)
                Toggle("벌리면 런치패드 닫기", isOn: $s.spreadToClose).disabled(!s.pinchEnabled)
                HStack {
                    Text("민감도")
                    Slider(value: $s.pinchSensitivity, in: 0 ... 1)
                    Text(s.pinchSensitivity < 0.34 ? "둔함" : (s.pinchSensitivity > 0.66 ? "예민함" : "보통"))
                        .frame(width: 44)
                }
                .disabled(!s.pinchEnabled)
            }
            Section("상태") {
                Text(status).font(.callout)
                Text("시스템 설정 → 트랙패드 → 추가 제스처에서 같은 손가락 수를 쓰는 제스처(앱 Exposé 등)가 있으면 겹칠 수 있습니다.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: refresh)
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in refresh() }
    }

    private func refresh() {
        let d = PinchDetector.shared
        if !s.pinchEnabled { status = "꺼짐"; return }
        if !d.running { status = "트랙패드를 찾지 못했습니다"; return }
        var text = "트랙패드 \(d.deviceCount)개 감지됨"
        if let last = d.lastFrameAt, Date().timeIntervalSince(last) < 3 { text += " · 터치 받는 중 ✓" }
        status = text
    }
}

// MARK: 앱 전환

private struct SwitcherSettings: View {
    @ObservedObject private var s = Settings.shared
    @State private var ax = Permissions.accessibility
    @State private var screen = Permissions.screenRecording

    var body: some View {
        Form {
            Section("앱 전환기 (AltTab)") {
                Toggle("사용", isOn: $s.switcherEnabled)
                Picker("단축키", selection: $s.switcherTrigger) {
                    ForEach(SwitcherTrigger.allCases) { Text($0.title).tag($0) }
                }
                .disabled(!s.switcherEnabled)
                Picker("목록 단위", selection: $s.switcherAppMode) {
                    Text("창마다").tag(false)
                    Text("앱마다").tag(true)
                }
                .pickerStyle(.segmented)
                .disabled(!s.switcherEnabled)
                Toggle("창 미리보기 (화면 기록 권한 필요)", isOn: $s.switcherThumbnails).disabled(!s.switcherEnabled)
                Toggle("최소화된 창·가린 앱도 보이기", isOn: $s.switcherIncludeMinimized).disabled(!s.switcherEnabled)
                Picker("손을 떼면", selection: $s.switcherStayOpen) {
                    Text("바로 그 창으로 이동 (기본)").tag(false)
                    Text("목록 고정 — ↩·Space·클릭으로 선택, Esc 로 닫기").tag(true)
                }
                .pickerStyle(.radioGroup)
                .disabled(!s.switcherEnabled)
            }
            Section("쓰는 법") {
                Text(s.switcherStayOpen
                     ? "단축키로 목록을 열면 손을 떼도 남아 있습니다. ⇥·화살표로 고르고 ↩·Space·클릭으로 이동.\n열린 동안 W 창 닫기 · M 최소화 · H 앱 가리기 · Q 앱 종료 · Esc 또는 바깥 클릭으로 닫기"
                     : "단축키를 누른 채 ⇥ 로 다음, ⇧⇥ 또는 ← 로 이전, 손을 떼면 그 창으로 이동.\n열린 동안 W 창 닫기 · M 최소화 · H 앱 가리기 · Q 앱 종료 · Esc 취소")
                    .font(.callout)
            }
            Section("권한") {
                PermissionRow(title: "손쉬운 사용 (필수)", granted: ax) {
                    OnboardingWindowController.shared.show()
                }
                PermissionRow(title: "화면 기록 (미리보기용)", granted: screen) {
                    OnboardingWindowController.shared.show()
                }
            }
        }
        .formStyle(.grouped)
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
            ax = Permissions.accessibility
            screen = Permissions.screenRecording
        }
    }
}

private struct PermissionRow: View {
    let title: String
    let granted: Bool
    let action: () -> Void

    var body: some View {
        HStack {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle")
                .foregroundStyle(granted ? .green : .orange)
            Text(title)
            Spacer()
            if !granted { Button("권한 켜기…", action: action) }
        }
    }
}

// MARK: 일반

private struct GeneralSettings: View {
    @ObservedObject private var s = Settings.shared
    @State private var loginItem = SMAppService.mainApp.status == .enabled
    @State private var loginError = ""

    var body: some View {
        Form {
            Section {
                Toggle("로그인할 때 PadTab 실행", isOn: Binding(get: { loginItem }, set: setLoginItem))
                if !loginError.isEmpty { Text(loginError).font(.caption).foregroundStyle(.red) }
                Toggle("메뉴 막대에 아이콘 보이기", isOn: $s.showMenuBarIcon)
                Text("메뉴 막대 아이콘을 숨기면 설정은 런치패드에서 ⌘, 또는 빈 곳 오른쪽 클릭으로 엽니다.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("다른 곳에서 부르기") {
                Text("터미널: /Applications/PadTab.app/Contents/MacOS/PadTab --toggle\n주소: open padtab://toggle  ·  open padtab://settings")
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
            }
            Section {
                HStack {
                    Text("PadTab \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "개발판")")
                    Spacer()
                    Button("PadTab 종료") { NSApp.terminate(nil) }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func setLoginItem(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginError = ""
        } catch {
            loginError = "설정 실패: \(error.localizedDescription)"
        }
        loginItem = SMAppService.mainApp.status == .enabled
    }
}

// MARK: 단축키 기록기

struct HotKeyRecorder: View {
    let title: String
    @Binding var spec: HotKeySpec?
    @State private var recording = false
    @State private var monitor: Any?

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Button(recording ? "키를 누르세요…" : (spec?.display ?? "없음")) {
                recording ? stop() : start()
            }
            .frame(minWidth: 140)
            if spec != nil && !recording {
                Button { spec = nil } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless)
            }
        }
    }

    private func start() {
        recording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 { stop(); return nil }  // Esc = 취소
            let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
            let isFunctionKey = (122 ... 135).contains(Int(event.keyCode)) || [96, 97, 98, 99, 100, 101, 103, 105, 106, 107, 109, 111, 113, 118, 120].contains(Int(event.keyCode))
            guard !mods.isEmpty || isFunctionKey else { NSSound.beep(); return nil }
            spec = HotKeySpec(keyCode: UInt32(event.keyCode), modifiers: mods.rawValue)
            stop()
            return nil
        }
    }

    private func stop() {
        recording = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}
