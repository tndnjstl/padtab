import AppKit
import SwiftUI

/// 실행했을 때 권한이 꺼져 있으면 뜨는 안내 창
final class OnboardingWindowController: NSObject, NSWindowDelegate {
    static let shared = OnboardingWindowController()
    private var window: NSWindow?

    static let dontAskKey = "onboardingDontAsk"

    /// 앱 전환기를 쓰는데 필요한 권한이 없으면 true
    static var needed: Bool {
        let s = Settings.shared
        guard s.switcherEnabled else { return false }
        return !Permissions.accessibility || (s.switcherThumbnails && !Permissions.screenRecording)
    }

    func showIfNeeded() {
        guard OnboardingWindowController.needed,
              !UserDefaults.standard.bool(forKey: OnboardingWindowController.dontAskKey) else { return }
        show()
    }

    func show() {
        if window == nil {
            let hosting = NSHostingController(rootView: OnboardingView(close: { [weak self] in self?.close() }))
            let w = NSWindow(contentViewController: hosting)
            w.title = "PadTab 권한 설정"
            w.styleMask = [.titled, .closable]
            w.isReleasedWhenClosed = false
            w.level = .floating
            w.delegate = self
            w.center()
            window = w
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func close() {
        PermissionGuide.shared.stop()
        window?.orderOut(nil)
    }

    func windowWillClose(_ notification: Notification) {
        PermissionGuide.shared.stop()
    }

    /// 안내 중에는 시스템 설정을 가리지 않게 화면 구석으로 비켜 둔다
    func moveAside() {
        guard let window, let screen = window.screen ?? NSScreen.main else { return }
        let f = screen.visibleFrame
        window.setFrameOrigin(NSPoint(x: f.minX + 20, y: f.minY + 20))
    }
}

private struct OnboardingView: View {
    let close: () -> Void
    @State private var ax = Permissions.accessibility
    @State private var screen = Permissions.screenRecording
    @State private var guiding: PermissionKind?
    @State private var dontAsk = UserDefaults.standard.bool(forKey: OnboardingWindowController.dontAskKey)
    @ObservedObject private var s = Settings.shared

    private var allDone: Bool { ax && (!s.switcherThumbnails || screen) }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 56, height: 56)
                VStack(alignment: .leading, spacing: 6) {
                    Text(allDone ? "준비 완료!" : "권한을 켜주세요").font(.title2.bold())
                    Text(allDone
                         ? "앱 전환기(⌥⇥)를 쓸 수 있습니다."
                         : "버튼을 누르면 시스템 설정의 해당 화면이 열리고, 켜야 할 곳이 주황색으로 깜빡입니다. 스위치만 켜면 자동으로 다음 단계로 넘어갑니다.")
                        .fixedSize(horizontal: false, vertical: true)
                        .foregroundStyle(.secondary)
                }
            }

            StepRow(number: 1, title: "손쉬운 사용", detail: "앱 전환기 단축키·창 올리기에 필요 (필수)",
                    granted: ax, active: guiding == .accessibility) { start(.accessibility) }
            if s.switcherThumbnails {
                StepRow(number: 2, title: "화면 기록", detail: "앱 전환기 창 미리보기에 필요 (선택)",
                        granted: screen, active: guiding == .screenRecording,
                        disabled: !ax) { start(.screenRecording) }
            }

            if !allDone {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "questionmark.circle").foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("목록에서 켜져 있는데도 완료가 안 되나요?").font(.callout.bold())
                        Text("예전 버전으로 등록된 항목이 남아 있는 경우입니다. 아래 버튼이 PadTab 항목만 지우고 새로 등록한 뒤 다시 안내합니다.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        Button("PadTab 다시 등록하기") { reregister() }
                    }
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.08)))
            }

            Text("런치패드와 트랙패드 오므리기는 권한 없이도 됩니다.")
                .font(.caption).foregroundStyle(.secondary)

            HStack {
                Toggle("다시 묻지 않기", isOn: $dontAsk)
                    .onChange(of: dontAsk) { _, v in UserDefaults.standard.set(v, forKey: OnboardingWindowController.dontAskKey) }
                Spacer()
                Button(allDone ? "완료" : "나중에") { close() }
                    .keyboardShortcut(allDone ? .defaultAction : .cancelAction)
            }
        }
        .padding(24)
        .frame(width: 500)
        .onReceive(Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()) { _ in refresh() }
        .onAppear {
            PermissionGuide.shared.onFinished = { kind in
                refresh()
                guiding = nil
                // 손쉬운 사용이 끝나면 이어서 화면 기록 안내
                if kind == .accessibility, s.switcherThumbnails, !Permissions.screenRecording {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { start(.screenRecording) }
                }
            }
        }
    }

    private func refresh() {
        ax = Permissions.accessibility
        screen = Permissions.screenRecording
        if PermissionGuide.shared.kind == nil { guiding = nil }
    }

    private func reregister() {
        let kind: PermissionKind = Permissions.accessibility ? .screenRecording : .accessibility
        PermissionGuide.shared.stop()
        Permissions.resetOwnEntry(kind == .accessibility ? "Accessibility" : "ScreenCapture")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { start(kind) }
    }

    private func start(_ kind: PermissionKind) {
        guiding = kind
        OnboardingWindowController.shared.moveAside()
        PermissionGuide.shared.start(kind)
    }
}

private struct StepRow: View {
    let number: Int
    let title: String
    let detail: String
    let granted: Bool
    var active = false
    var disabled = false
    let action: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(granted ? Color.green : (active ? Color.orange : Color.secondary.opacity(0.3)))
                    .frame(width: 30, height: 30)
                if granted {
                    Image(systemName: "checkmark").font(.system(size: 14, weight: .bold)).foregroundStyle(.white)
                } else {
                    Text("\(number)").font(.system(size: 14, weight: .bold)).foregroundStyle(.white)
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if granted {
                Text("켜짐").foregroundStyle(.green).font(.callout.bold())
            } else if active {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("설정에서 켜는 중…").font(.callout)
                }
            } else {
                Button("켜러 가기", action: action).disabled(disabled)
                    .help(disabled ? "1번을 먼저 켜주세요" : "")
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.secondary.opacity(active ? 0.15 : 0.07)))
    }
}
