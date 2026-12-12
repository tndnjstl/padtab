import AppKit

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
    private var baseSpread: Float?
    private var baseCount = 0
    private var fired = false

    /// MTTouch 구조체 크기와 위치 (수년간 바뀌지 않은 배치)
    private static let callback: ContactCallback = { _, data, count, _, _ in
        PinchDetector.shared.handleFrame(data, Int(count))
        return 0
    }

    private static let touchStride = 96
    private static let stateOffset = 20
    private static let posXOffset = 32
    private static let posYOffset = 36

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
        baseSpread = nil
        fired = false
    }

    func restart() {
        stop()
        start()
    }

    private func handleFrame(_ data: UnsafeMutableRawPointer?, _ count: Int) {
        lastFrameAt = Date()
        guard let data else { return }
        var xs: [Float] = []
        var ys: [Float] = []
        xs.reserveCapacity(count)
        for i in 0 ..< count {
            let base = data.advanced(by: i * PinchDetector.touchStride)
            let state = base.load(fromByteOffset: PinchDetector.stateOffset, as: Int32.self)
            guard state == 3 || state == 4 else { continue }  // 닿는 중
            xs.append(base.load(fromByteOffset: PinchDetector.posXOffset, as: Float.self) * 1.5)  // 트랙패드는 가로가 길다
            ys.append(base.load(fromByteOffset: PinchDetector.posYOffset, as: Float.self))
        }
        let n = xs.count
        if n == 0 {
            baseSpread = nil
            fired = false
            return
        }
        guard n >= fingers else {
            if !fired { baseSpread = nil }
            return
        }
        let cx = xs.reduce(0, +) / Float(n)
        let cy = ys.reduce(0, +) / Float(n)
        var spread: Float = 0
        for k in 0 ..< n { spread += hypotf(xs[k] - cx, ys[k] - cy) }
        spread /= Float(n)

        guard let base = baseSpread, baseCount == n else {
            baseSpread = spread
            baseCount = n
            return
        }
        guard !fired, base > 0.01 else { return }
        let ratio = spread / base
        let s = Float(max(0, min(1, sensitivity)))
        let inThreshold: Float = 0.60 + 0.18 * s   // 0.5 → 0.69
        let outThreshold: Float = 1.55 - 0.30 * s  // 0.5 → 1.40
        if ratio < inThreshold {
            fired = true
            DispatchQueue.main.async { self.onPinchIn?() }
        } else if ratio > outThreshold {
            fired = true
            DispatchQueue.main.async { self.onSpreadOut?() }
        }
    }
}
