import CoreVideo
import Foundation

/// Coordinates live UDP:5000 MPEG-2 PS ingestion (via MPEG2DecoderBridge) with a built-in
/// synthetic Saticon test-bar generator so the user can test LUTs, Tint, ProRes recording,
/// and YouTube Live streaming even when the VRD-MC3 isn't plugged in!
final class MPEG2UDPReceiver: ObservableObject {
    @Published var statusText: String = "Waiting for VRD-MC3 on UDP :5000..."
    @Published var isReceivingLive: Bool = false
    @Published var demoMode: Bool = false
    @Published var fps: Double = 0.0
    @Published var vrdAudioDetected: Bool = false
    @Published var vrdAudioFormat: String = "NO AUDIO PID"

    private let bridge = MPEG2DecoderBridge()
    private let stateLock = NSLock()
    private var demoModeLocked: Bool = false
    private var demoTimer: DispatchSourceTimer?
    private var watchdogTimer: DispatchSourceTimer?
    private var demoFrameCount: Int = 0
    private var fpsCounter: Int = 0
    private var fpsStart: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()
    private var lastFrameWallTime: CFAbsoluteTime = 0
    private var lastAudioReportTime: CFAbsoluteTime = 0

    var onYUVFrame: ((UnsafeRawPointer, Int, UnsafeRawPointer, Int, UnsafeRawPointer, Int) -> Void)?
    var onVRDAudioPCM: ((UnsafePointer<Float>, Int, Double, String) -> Void)?

    deinit {
        stop()
    }

    func start(port: Int32 = 5000) {
        startSignalWatchdog()
        bridge.startUDPPort(port, onFrame: { [weak self] y, ys, cb, cbs, cr, crs, _, _ in
            guard let self = self else { return }
            self.stateLock.lock()
            let isDemo = self.demoModeLocked
            self.stateLock.unlock()
            guard !isDemo else { return }
            self.tickFPS(live: true)
            self.onYUVFrame?(y, Int(ys), cb, Int(cbs), cr, Int(crs))
        }, onAudio: { [weak self] samples, count, sampleRate, codecName in
            guard let self = self else { return }
            self.stateLock.lock()
            let isDemo = self.demoModeLocked
            let now = CFAbsoluteTimeGetCurrent()
            let shouldReport = !isDemo && (now - self.lastAudioReportTime > 1.5)
            if shouldReport { self.lastAudioReportTime = now }
            self.stateLock.unlock()
            guard !isDemo else { return }
            if shouldReport {
                let fmtLabel = "\(codecName) \(sampleRate / 1000)kHz"
                DispatchQueue.main.async {
                    self.vrdAudioDetected = true
                    self.vrdAudioFormat = fmtLabel
                }
            }
            self.onVRDAudioPCM?(samples, Int(count), Double(sampleRate), codecName)
        }, onStatus: { [weak self] msg in
            DispatchQueue.main.async {
                self?.statusText = msg
            }
        })
    }

    func setDemoMode(_ enabled: Bool) {
        stateLock.lock()
        demoModeLocked = enabled
        fpsCounter = 0
        fpsStart = CFAbsoluteTimeGetCurrent()
        stateLock.unlock()
        demoMode = enabled
        if enabled {
            startDemoGenerator()
        } else {
            demoTimer?.cancel()
            demoTimer = nil
        }
    }

    func stop() {
        bridge.stop()
        demoTimer?.cancel()
        demoTimer = nil
        watchdogTimer?.cancel()
        watchdogTimer = nil
    }

    /// Resets live signal / FPS telemetry cleanly within 2 seconds if VRD-MC3 cable is unplugged!
    private func startSignalWatchdog() {
        watchdogTimer?.cancel()
        let t = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        t.schedule(deadline: .now() + 2.0, repeating: .seconds(1))
        t.setEventHandler { [weak self] in
            guard let self = self else { return }
            self.stateLock.lock()
            let isDemo = self.demoModeLocked
            let lastT = self.lastFrameWallTime
            let lastAud = self.lastAudioReportTime
            self.stateLock.unlock()
            let now = CFAbsoluteTimeGetCurrent()
            if !isDemo && lastT > 0 && (now - lastT) > 2.0 {
                DispatchQueue.main.async {
                    if self.isReceivingLive || self.fps > 0.1 {
                        self.isReceivingLive = false
                        self.fps = 0.0
                    }
                }
            }
            if lastAud > 0 && (now - lastAud) > 4.0 {
                DispatchQueue.main.async {
                    if self.vrdAudioDetected {
                        self.vrdAudioDetected = false
                        self.vrdAudioFormat = "NO AUDIO PID"
                    }
                }
            }
        }
        watchdogTimer = t
        t.resume()
    }

    private func tickFPS(live: Bool) {
        stateLock.lock()
        fpsCounter += 1
        let now = CFAbsoluteTimeGetCurrent()
        lastFrameWallTime = now
        var measured: Double? = nil
        if now - fpsStart >= 1.0 {
            measured = Double(fpsCounter) / (now - fpsStart) * 2.0  // 29.97i -> 59.94p!
            fpsCounter = 0
            fpsStart = now
        }
        stateLock.unlock()
        if let m = measured {
            DispatchQueue.main.async {
                self.fps = m
                self.isReceivingLive = live
            }
        }
    }

    private func startDemoGenerator() {
        demoTimer?.cancel()
        // Pre-bake static 1-row bar patterns ONCE so each 33ms frame is pure memcpy (~40x faster!)
        let barY:  [UInt8] = [180, 162, 131, 112, 84, 65, 35]
        let barCb: [UInt8] = [122,  44, 156,  72, 184, 100, 212]
        let barCr: [UInt8] = [120, 142,  44,  58, 198, 212, 114]

        var yRowBase = [UInt8](repeating: 16, count: 720)
        for x in 0..<720 { yRowBase[x] = barY[min(6, (x * 7) / 720)] }
        var yRowCur = yRowBase
        var yBuf  = [UInt8](repeating: 16,  count: 720 * 480)
        var cbBuf = [UInt8](repeating: 128, count: 360 * 240)
        var crBuf = [UInt8](repeating: 128, count: 360 * 240)

        var cbRow = [UInt8](repeating: 128, count: 360)
        var crRow = [UInt8](repeating: 128, count: 360)
        for x in 0..<360 {
            let b = min(6, (x * 7) / 360)
            cbRow[x] = barCb[b]
            crRow[x] = barCr[b]
        }
        cbBuf.withUnsafeMutableBytes { dst in
            cbRow.withUnsafeBytes { src in
                for y in 0..<240 { memcpy(dst.baseAddress!.advanced(by: y * 360), src.baseAddress!, 360) }
            }
        }
        crBuf.withUnsafeMutableBytes { dst in
            crRow.withUnsafeBytes { src in
                for y in 0..<240 { memcpy(dst.baseAddress!.advanced(by: y * 360), src.baseAddress!, 360) }
            }
        }

        var localPhase = 0
        let t = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .userInteractive))
        t.schedule(deadline: .now(), repeating: .milliseconds(33))
        t.setEventHandler { [weak self] in
            guard let self = self else { return }
            self.stateLock.lock()
            let active = self.demoModeLocked
            self.stateLock.unlock()
            guard active else { return }
            let phase = localPhase
            localPhase += 1

            let sweep = (phase * 4) % 720
            yRowCur = yRowBase
            let lo = max(0, sweep - 9), hi = min(719, sweep + 9)
            for x in lo...hi { yRowCur[x] = 220 }
            yBuf.withUnsafeMutableBytes { dst in
                yRowCur.withUnsafeBytes { src in
                    for y in 0..<480 { memcpy(dst.baseAddress!.advanced(by: y * 720), src.baseAddress!, 720) }
                }
            }
            self.tickFPS(live: false)
            yBuf.withUnsafeBytes { yp in
                cbBuf.withUnsafeBytes { cbp in
                    crBuf.withUnsafeBytes { crp in
                        self.onYUVFrame?(yp.baseAddress!, 720, cbp.baseAddress!, 360, crp.baseAddress!, 360)
                    }
                }
            }
        }
        demoTimer = t
        t.resume()
        DispatchQueue.main.async {
            self.statusText = "DEMO SIGNAL ACTIVE (Test Color Grade / LUT / YouTube RTMP)"
        }
    }
}
