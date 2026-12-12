import AppKit
import simd

/// 트랙패드 손가락 오므리기/벌리기 감지.
/// 맥OS 공개 API 로는 시스템 전체 제스처를 받을 수 없어서, 트랙패드 원시 터치를 주는
/// 비공개 MultitouchSupport 프레임워크를 쓴다 (BetterTouchTool 등과 같은 방식).
final class PinchDetector {
    static let shared = PinchDetector()

    var onPinchIn: (() -> Void)?
    var onSpreadOut: (() -> Void)?

    /// 몇 손가락부터 (3~5). 기본은 엄지+네 손가락 = 5
    var fingers = 5
    /// 0(둔함) ~ 1(예민함)
    var sensitivity = 0.5

    private(set) var running = false
    private(set) var deviceCount = 0
    /// 마지막으로 터치 프레임을 받은 시각 (설정 화면 상태 표시용)
    private(set) var lastFrameAt: Date?

    // MultitouchSupport 함수들
    private typealias CreateListFn = @convention(c) () -> Unmanaged<CFArray>?
    private typealias ContactCallback = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, Int32, Double, Int32) -> Int32
    private typealias RegisterFn = @convention(c) (UnsafeMutableRawPointer, ContactCallback) -> Void
    private typealias StartFn = @convention(c) (UnsafeMutableRawPointer, Int32) -> Void
    private typealias StopFn = @convention(c) (UnsafeMutableRawPointer) -> Void

    private var handle: UnsafeMutableRawPointer?
    private var devices: [UnsafeMutableRawPointer] = []
    private var deviceList: CFArray?
    private var register: RegisterFn?
    private var unregister: RegisterFn?
    private var startFn: StartFn?
    private var stopFn: StopFn?

    // 제스처 상태 (콜백 스레드에서만 만진다)
    /// 손가락 ID → 위치. 다 닿은 프레임 중 가장 벌어졌을 때 / 가장 오므렸을 때
    private var peakRef: [Int32: SIMD2<Float>] = [:]
    private var peakSpread: Float = 0
    private var minRef: [Int32: SIMD2<Float>] = [:]
    private var minSpread: Float = .greatestFiniteMagnitude
    private var fired = false
    // 진단 기록용
    private var sesMaxN = 0
    private var sesMinRatio: Float = 9
    private var sesMaxRatio: Float = 0
    private var sesFired = ""
    private var sesMinThumb: Float = 9
    private var sesMaxDrop: Float = 0
    /// 원시 기록 (진단용): 프레임마다 [id, x, y]
    private var rawFrames: [[[Float]]] = []

    /// MTTouch 구조체 크기와 위치 (수년간 바뀌지 않은 배치)
    private static let callback: ContactCallback = { _, data, count, _, _ in
        PinchDetector.shared.handleFrame(data, Int(count))
        return 0
    }

    private static let touchStride = 96
    private static let idOffset = 16
    private static let stateOffset = 20
    private static let posXOffset = 32
    private static let posYOffset = 36
    /// 접촉 면적 (진단 기록용)
    private static let sizeOffset = 48

    /// 트랙패드 맨 가장자리에 걸친 접점 (손바닥·모서리에 반쯤 걸친 손가락).
    /// 위치가 가장자리 값으로 고정돼 보고되므로 개수에는 넣되 거리 계산에서는 뺀다.
    private static func isEdge(_ p: SIMD2<Float>) -> Bool {
        p.y < 0.03 || p.y > 0.97 || p.x < 0.045 || p.x > 1.455
    }

    @discardableResult
    func start() -> Bool {
        guard !running else { return true }
        if handle == nil {
            handle = dlopen("/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_NOW)
        }
        guard let handle,
              let createSym = dlsym(handle, "MTDeviceCreateList"),
              let registerSym = dlsym(handle, "MTRegisterContactFrameCallback"),
              let startSym = dlsym(handle, "MTDeviceStart") else {
            NSLog("PadTab: MultitouchSupport 를 열 수 없음")
            return false
        }
        let create = unsafeBitCast(createSym, to: CreateListFn.self)
        register = unsafeBitCast(registerSym, to: RegisterFn.self)
        startFn = unsafeBitCast(startSym, to: StartFn.self)
        if let s = dlsym(handle, "MTUnregisterContactFrameCallback") { unregister = unsafeBitCast(s, to: RegisterFn.self) }
        if let s = dlsym(handle, "MTDeviceStop") { stopFn = unsafeBitCast(s, to: StopFn.self) }

        guard let list = create()?.takeRetainedValue() else { return false }
        deviceList = list
        devices = []
        for i in 0 ..< CFArrayGetCount(list) {
            if let raw = CFArrayGetValueAtIndex(list, i) {
                devices.append(UnsafeMutableRawPointer(mutating: raw))
            }
        }
        deviceCount = devices.count
        guard !devices.isEmpty else { return false }

        for d in devices {
            register?(d, PinchDetector.callback)
            startFn?(d, 0)
        }
        running = true
        return true
    }

    func stop() {
        guard running else { return }
        for d in devices {
            unregister?(d, PinchDetector.callback)
            stopFn?(d)
        }
        devices = []
        deviceList = nil
        running = false
        resetSession()
    }

    func restart() {
        stop()
        start()
    }

    private func resetSession() {
        peakRef = [:]; peakSpread = 0
        minRef = [:]; minSpread = .greatestFiniteMagnitude
        fired = false
        sesMaxN = 0; sesMinRatio = 9; sesMaxRatio = 0; sesFired = ""
        sesMinThumb = 9; sesMaxDrop = 0
        rawFrames = []
    }

    /// 점들의 무게중심에서 평균 거리
    private static func spread(_ pts: [SIMD2<Float>]) -> Float {
        guard pts.count >= 2 else { return 0 }
        var c = SIMD2<Float>(0, 0)
        for p in pts { c += p }
        c /= Float(pts.count)
        var s: Float = 0
        for p in pts { s += simd_distance(p, c) }
        return s / Float(pts.count)
    }

    /// 기준 프레임과 지금 프레임에 함께 있는 손가락끼리만 비교한 간격 비율.
    /// 필요한 손가락보다 많이 닿아 있으면 (손바닥 등) 가장 덜 움직인 접점을 뺀다.
    private static func ratio(_ ref: [Int32: SIMD2<Float>], _ now: [Int32: SIMD2<Float>],
                              minCommon: Int, keep: Int) -> Float? {
        var pairs: [(SIMD2<Float>, SIMD2<Float>)] = []
        for (id, p) in now { if let q = ref[id] { pairs.append((q, p)) } }
        guard pairs.count >= minCommon else { return nil }
        if pairs.count > keep {
            pairs.sort { simd_distance($0.0, $0.1) > simd_distance($1.0, $1.1) }
            pairs = Array(pairs.prefix(keep))
        }
        let a = pairs.map { $0.0 }, b = pairs.map { $0.1 }
        let base = spread(a)
        guard base > 0.015 else { return nil }
        return spread(b) / base
    }

    /// 엄지와 나머지 손가락 사이 평균 거리 (기준, 지금).
    /// 엄지 = 기준 프레임에서 나머지 손가락들의 가운데로부터 가장 멀리 떨어진 접점.
    /// 접점 크기를 보지 않으므로 엄지를 세우든(45°) 눕히든, 트랙패드 어디서 하든 같다.
    private static func thumbDistances(_ ref: [Int32: SIMD2<Float>], _ now: [Int32: SIMD2<Float>],
                                       minCommon: Int, keep: Int) -> (base: Float, cur: Float)? {
        var pairs: [(SIMD2<Float>, SIMD2<Float>)] = []
        for (id, p) in now { if let q = ref[id] { pairs.append((q, p)) } }
        guard pairs.count >= max(3, minCommon) else { return nil }
        if pairs.count > keep {  // 손바닥처럼 거의 안 움직인 접점은 뺀다
            pairs.sort { simd_distance($0.0, $0.1) > simd_distance($1.0, $1.1) }
            pairs = Array(pairs.prefix(keep))
        }
        let refPts = pairs.map { $0.0 }
        var thumb = 0, best: Float = -1
        for i in refPts.indices {
            var c = SIMD2<Float>(0, 0)
            for j in refPts.indices where j != i { c += refPts[j] }
            c /= Float(refPts.count - 1)
            let d = simd_distance(refPts[i], c)
            if d > best { best = d; thumb = i }
        }
        func mean(_ pts: [SIMD2<Float>]) -> Float {
            var s: Float = 0
            for j in pts.indices where j != thumb { s += simd_distance(pts[thumb], pts[j]) }
            return s / Float(pts.count - 1)
        }
        let base = mean(refPts)
        guard base > 0.03 else { return nil }
        return (base, mean(pairs.map { $0.1 }))
    }

    private func handleFrame(_ data: UnsafeMutableRawPointer?, _ count: Int) {
        lastFrameAt = Date()
        guard let data else { return }
        var now: [Int32: SIMD2<Float>] = [:]
        let recording = rawFrames.count < 600 && UserDefaults.standard.bool(forKey: "gestureLog")
        var raw: [[Float]] = []
        for i in 0 ..< count {
            let base = data.advanced(by: i * PinchDetector.touchStride)
            let state = base.load(fromByteOffset: PinchDetector.stateOffset, as: Int32.self)
            if recording {
                raw.append([Float(base.load(fromByteOffset: PinchDetector.idOffset, as: Int32.self)),
                            base.load(fromByteOffset: PinchDetector.posXOffset, as: Float.self) * 1.5,
                            base.load(fromByteOffset: PinchDetector.posYOffset, as: Float.self),
                            Float(state),
                            base.load(fromByteOffset: PinchDetector.sizeOffset, as: Float.self)])
            }
            guard state >= 3 && state <= 5 else { continue }  // 닿는 중 ~ 떼는 중
            let id = base.load(fromByteOffset: PinchDetector.idOffset, as: Int32.self)
            let x = base.load(fromByteOffset: PinchDetector.posXOffset, as: Float.self) * 1.5  // 트랙패드는 가로가 길다
            let y = base.load(fromByteOffset: PinchDetector.posYOffset, as: Float.self)
            now[id] = SIMD2(x, y)
        }
        let n = now.count
        if n == 0 {
            if sesMaxN >= 3 { logSession() }
            resetSession()
            return
        }
        sesMaxN = max(sesMaxN, n)
        if recording, !raw.isEmpty { rawFrames.append(raw) }

        // 손가락이 다 닿은 프레임에서 기준(가장 벌어짐 / 가장 오므림)을 갱신
        // 개수는 가장자리 접점까지 세고, 위치 비교는 안쪽 접점만
        let inner = now.filter { !PinchDetector.isEdge($0.value) }
        if n >= fingers, inner.count >= 3 {
            let sp = PinchDetector.spread(Array(inner.values))
            if sp > peakSpread { peakSpread = sp; peakRef = inner }
            if sp < minSpread { minSpread = sp; minRef = inner }
        }
        guard !fired, !peakRef.isEmpty else { return }

        // 오므리는 중에 손가락 1~2개가 붙거나 떨어져도 남은 손가락끼리 계속 비교
        let minCommon = 3
        let s = Float(max(0, min(1, sensitivity)))
        // 실제 기록: 일부러 오므리면 간격이 20~30% 줄어든다
        let inThreshold: Float = 0.70 + 0.20 * s   // 0.5 → 0.80 (20% 이상 오므리면)
        let outThreshold: Float = 1.50 - 0.30 * s  // 0.5 → 1.35
        // BTT 처럼 실제로 움직인 거리로도 본다 (트랙패드 세로 = 1 기준). 0.5 → 0.10
        let requiredDrop: Float = 0.15 - 0.10 * s
        var pinched = false
        if let r = PinchDetector.ratio(peakRef, inner, minCommon: minCommon, keep: fingers) {
            sesMinRatio = min(sesMinRatio, r)
            if r < inThreshold { pinched = true; sesFired = "오므리기(전체)" }
        }
        if !pinched, let t = PinchDetector.thumbDistances(peakRef, inner, minCommon: minCommon, keep: fingers) {
            let r = t.cur / t.base
            sesMinThumb = min(sesMinThumb, r)
            sesMaxDrop = max(sesMaxDrop, t.base - t.cur)
            // 엄지-손가락 거리가 비율로 충분히 줄거나, 절대 거리로 충분히 줄면
            let thumbThreshold = inThreshold + 0.04  // 엄지 기준은 움직임이 덜 희석되므로 조금 느슨하게. 0.5 → 0.84
            if r < thumbThreshold || (t.base - t.cur > requiredDrop && r < 0.92) {
                pinched = true; sesFired = r < thumbThreshold ? "오므리기(엄지)" : "오므리기(거리)"
            }
        }
        if pinched {
            fired = true
            DispatchQueue.main.async { self.onPinchIn?() }
            return
        }
        if let r = PinchDetector.ratio(minRef, inner, minCommon: minCommon, keep: fingers) {
            sesMaxRatio = max(sesMaxRatio, r)
            if r > outThreshold {
                fired = true; sesFired = "벌리기"
                DispatchQueue.main.async { self.onSpreadOut?() }
            }
        }
    }

    // MARK: 진단 기록 — `defaults write com.tndnjstl.padtab gestureLog -bool true` 일 때만

    private func logSession() {
        guard UserDefaults.standard.bool(forKey: "gestureLog") else { return }
        let stamp = ISO8601DateFormatter().string(from: Date())
        let line = String(format: "%@ 최대손가락=%d 필요=%d 최대간격=%.3f 최소비율=%.2f 엄지비율=%.2f 엄지줄어든거리=%.3f 최대비율=%.2f 민감도=%.2f 결과=%@\n",
                          stamp, sesMaxN, fingers, peakSpread,
                          sesMinRatio, sesMinThumb, sesMaxDrop, sesMaxRatio, sensitivity, sesFired.isEmpty ? "없음" : sesFired)
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/PadTab")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("gesture.log")
        // 다섯 손가락이 다 닿았던 동작만 원시 기록 (나중에 기준 맞추기용)
        if sesMaxN >= fingers, !rawFrames.isEmpty,
           let json = try? JSONSerialization.data(withJSONObject: ["t": stamp, "result": sesFired, "frames": rawFrames]) {
            let rawURL = dir.appendingPathComponent("gesture-raw.jsonl")
            var chunk = json; chunk.append(0x0A)
            if let h = try? FileHandle(forWritingTo: rawURL) {
                h.seekToEndOfFile(); h.write(chunk); try? h.close()
            } else {
                try? chunk.write(to: rawURL)
            }
        }
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close()
        } else {
            try? Data(line.utf8).write(to: url)
        }
    }
}
