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
    private var demoTimer: DispatchSourceTimer?
    private var demoFrameCount: Int = 0
    private var fpsCounter: Int = 0
    private var fpsStart: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()
    private var lastAudioReportTime: CFAbsoluteTime = 0

    var onYUVFrame: ((UnsafeRawPointer, Int, UnsafeRawPointer, Int, UnsafeRawPointer, Int) -> Void)?
    var onVRDAudioPCM: ((UnsafePointer<Float>, Int, Double, String) -> Void)?

    func start(port: Int32 = 5000) {
        bridge.startUDPPort(port, onFrame: { [weak self] y, ys, cb, cbs, cr, crs, _, _ in
            guard let self = self, !self.demoMode else { return }
            self.tickFPS(live: true)
            self.onYUVFrame?(y, Int(ys), cb, Int(cbs), cr, Int(crs))
        }, onAudio: { [weak self] samples, count, sampleRate, codecName in
            guard let self = self, !self.demoMode else { return }
            let now = CFAbsoluteTimeGetCurrent()
            if now - self.lastAudioReportTime > 1.5 {
                self.lastAudioReportTime = now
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
    }

    private func tickFPS(live: Bool) {
        fpsCounter += 1
        let now = CFAbsoluteTimeGetCurrent()
        if now - fpsStart >= 1.0 {
            let measured = Double(fpsCounter) / (now - fpsStart) * 2.0  // 29.97i -> 59.94p!
            fpsCounter = 0
            fpsStart = now
            DispatchQueue.main.async {
                self.fps = measured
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

        let t = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .userInteractive))
        t.schedule(deadline: .now(), repeating: .milliseconds(33))
        t.setEventHandler { [weak self] in
            guard let self = self, self.demoMode else { return }
            let phase = self.demoFrameCount
            self.demoFrameCount += 1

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
