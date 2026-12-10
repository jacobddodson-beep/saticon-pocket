import AVFoundation
import Foundation

/// Bespoke 2002 Tokyo / ALTIMIT OS × 1983 Optical Broadcast Sound Effects.
enum SaticonSFX: CaseIterable {
    case diamondTap        // Crisp glassy ALTIMIT spine diamond chime
    case blackHoleCollapse // Gravitational vortex pull into spinning Astrolabe
    case blackHoleExpand   // Crystalline celadon unfurl erupting out of Astrolabe
    case subBladeOpen      // Delicate brass/glass double-relay fan-out (◇ CAM)
    case directorCue       // Dreamy NHK/ALTIMIT 4-note shimmer when DIR drops a visual plate
    case recStart          // 1983 broadcast relay click + warm double-tone tally confirm
    case recStop           // Warm descending tape-stop relay latch
    case muteToggle        // Subtle tactile broadcast desk switch click
    case rotatePrism       // Ethereal glass prism whoosh on screen orientation change

    var wavBaseName: String {
        switch self {
        case .blackHoleCollapse: return "01_blackhole_collapse"
        case .blackHoleExpand:   return "02_blackhole_reemerge"
        case .diamondTap:        return "03_altimit_diamond_tap"
        case .subBladeOpen:      return "04_cam_subblade_fanout"
        case .directorCue:       return "05_dir_visual_cue"
        case .recStart:          return "06_rec_start_tally"
        case .recStop:           return "07_rec_stop_latch"
        case .muteToggle:        return "08_mic_mute_switch"
        case .rotatePrism:       return "09_rotate_prism_sweep"
        }
    }
}

/// Pure 48 kHz procedural synthesizer & 4-voice polyphonic SFX player.
/// Pre-bakes all 9 bespoke optical/botanical sound waveforms into memory at launch (< 10ms, ~200 KB)
/// and simultaneously feeds BroadcastAudioEngine's master bus so YouTube viewers hear crisp digital OS SFX!
final class SaticonSFXEngine: ObservableObject {
    @Published var enabled: Bool = true
    @Published var volume: Float = 0.65            // 0..1 local & stream SFX gain
    @Published var routeToStream: Bool = true      // Mix crystal-clear SFX directly into YouTube Live & Photos!

    /// Direct broadcast bus callback: (mono48kFloatSamples, gain)
    var onBroadcastSFX: (([Float], Float) -> Void)?

    private let sampleRate: Double = 48000.0
    private var samplesBySFX: [SaticonSFX: [Float]] = [:]
    private var buffersBySFX: [SaticonSFX: AVAudioPCMBuffer] = [:]

    private let engine = AVAudioEngine()
    private var players: [AVAudioPlayerNode] = []
    private var nextVoice: Int = 0
    private var isEngineStarted: Bool = false
    private let lock = NSLock()
    private let pcmFormat: AVAudioFormat

    init() {
        self.pcmFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48000.0, channels: 1, interleaved: false)!
        bakeAllWaveforms()
        setupAudioEngine()
    }

    private func setupAudioEngine() {
        for _ in 0..<4 {
            let p = AVAudioPlayerNode()
            engine.attach(p)
            engine.connect(p, to: engine.mainMixerNode, format: pcmFormat)
            players.append(p)
        }
        engine.prepare()
    }

    private func ensureEngineRunning() {
        guard !isEngineStarted else { return }
        do {
            let sess = AVAudioSession.sharedInstance()
            try sess.setCategory(.playAndRecord, mode: .videoRecording, options: [.defaultToSpeaker, .allowBluetooth, .mixWithOthers])
            try sess.setActive(true)
            try engine.start()
            isEngineStarted = true
        } catch {
            // Silently ignore if audio session is busy; never crash UI!
        }
    }

    func play(_ sfx: SaticonSFX, gainScale: Float = 1.0) {
        guard enabled, volume > 0.01 else { return }
        guard let rawSamples = samplesBySFX[sfx], let buf = buffersBySFX[sfx] else { return }
        let finalGain = min(1.0, max(0.0, volume * gainScale))

        // 1. Feed directly into YouTube Live & MasterRecorder broadcast audio bus (crystal clear!)
        if routeToStream {
            // Balanced studio broadcast SFX level right alongside your voice (protected by -1 dBFS limiter!)
            onBroadcastSFX?(rawSamples, finalGain * 0.62)
        }

        // 2. Polyphonic local iPhone playback (zero clipping, overlaps gracefully!)
        lock.lock()
        ensureEngineRunning()
        guard isEngineStarted, !players.isEmpty else {
            lock.unlock()
            return
        }
        let player = players[nextVoice]
        nextVoice = (nextVoice + 1) % players.count
        player.volume = finalGain * 0.72
        player.scheduleBuffer(buf, at: nil, options: [], completionHandler: nil)
        if !player.isPlaying {
            player.play()
        }
        lock.unlock()
    }

    // =========================================================================
    // PROCEDURAL 48 kHz 2002 TOKYO / ALTIMIT / OPTICAL BROADCAST SOUND DESIGN
    // =========================================================================
    private func loadBundledWAV(_ name: String) -> [Float]? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "wav"),
              let file = try? AVAudioFile(forReading: url) else { return nil }
        let frames = AVAudioFrameCount(file.length)
        guard frames > 0,
              let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: file.fileFormat.sampleRate, channels: file.fileFormat.channelCount, interleaved: false),
              let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: frames) else { return nil }
        do {
            try file.read(into: buf)
        } catch {
            return nil
        }
        guard let ch0 = buf.floatChannelData?[0] else { return nil }
        let count = Int(buf.frameLength)
        return Array(UnsafeBufferPointer(start: ch0, count: count))
    }

    private func bakeAllWaveforms() {
        for sfx in SaticonSFX.allCases {
            let data: [Float]
            if let wav = loadBundledWAV(sfx.wavBaseName) {
                data = wav
            } else {
                switch sfx {
                case .diamondTap:        data = synthDiamondTap()
                case .blackHoleCollapse: data = synthBlackHoleCollapse()
                case .blackHoleExpand:   data = synthBlackHoleExpand()
                case .subBladeOpen:      data = synthSubBladeOpen()
                case .directorCue:       data = synthDirectorCue()
                case .recStart:          data = synthRecStart()
                case .recStop:           data = synthRecStop()
                case .muteToggle:        data = synthMuteToggle()
                case .rotatePrism:       data = synthRotatePrism()
                }
            }
            samplesBySFX[sfx] = data
            if let buf = AVAudioPCMBuffer(pcmFormat: pcmFormat, frameCapacity: AVAudioFrameCount(data.count)) {
                buf.frameLength = AVAudioFrameCount(data.count)
                if let ch = buf.floatChannelData?[0] {
                    data.withUnsafeBufferPointer { src in
                        if let base = src.baseAddress {
                            ch.update(from: base, count: data.count)
                        }
                    }
                }
                buffersBySFX[sfx] = buf
            }
        }
    }

    /// 1. Crisp glassy 2002 ALTIMIT diamond click-chime (E6 crystal pluck + soft harmonic ping)
    private func synthDiamondTap() -> [Float] {
        let dur = 0.11
        let n = Int(dur * sampleRate)
        var out = [Float](repeating: 0, count: n)
        for i in 0..<n {
            let t = Double(i) / sampleRate
            let att = min(1.0, t / 0.0025)
            let env1 = att * exp(-t * 42.0)
            let env2 = att * exp(-t * 95.0)
            let fm = 0.55 * sin(2.0 * .pi * 2637.0 * t) * exp(-t * 60.0)
            let body = sin(2.0 * .pi * 1318.5 * t + fm) * env1 * 0.42
            let ping = sin(2.0 * .pi * 3951.0 * t) * env2 * 0.14
            out[i] = Float(body + ping)
        }
        return out
    }

    /// 2. Gravitational Black-Hole Vortex Pull (stretching collapse INTO the spinning Astrolabe!)
    private func synthBlackHoleCollapse() -> [Float] {
        let dur = 0.24
        let n = Int(dur * sampleRate)
        var out = [Float](repeating: 0, count: n)
        var phaseSub = 0.0
        var phaseAir = 0.0
        var rng: UInt64 = 0x5A71C083
        var lpState = 0.0

        for i in 0..<n {
            let t = Double(i) / sampleRate
            let u = t / dur // 0 -> 1
            // Smooth swell that pinches cleanly right at the singularity!
            let env = sin(u * .pi) * pow(1.0 - u * 0.35, 0.7)

            // Descending gravitational sub-tone (210 Hz -> 52 Hz)
            let fSub = 210.0 * pow(0.25, u)
            phaseSub += 2.0 * .pi * fSub / sampleRate
            let sub = sin(phaseSub) * 0.34

            // Glassy descending harmonic shimmer (1480 Hz -> 370 Hz)
            let fAir = 1480.0 * pow(0.25, u)
            phaseAir += 2.0 * .pi * fAir / sampleRate
            let glass = sin(phaseAir + 0.4 * sin(phaseAir * 1.5)) * 0.14 * (1.0 - 0.5 * u)

            // Filtered air-suck noise sweeping downward
            rng = rng &* 6364136223846793005 &+ 1442695040888963407
            let white = Double(Int64(bitPattern: rng) >> 33) / Double(1 << 30)
            let cutoff = 0.24 * (1.0 - 0.82 * u) + 0.02
            lpState += cutoff * (white - lpState)
            let whoosh = lpState * 0.36

            out[i] = Float((sub + glass + whoosh) * env)
        }
        return out
    }

    /// 3. Luminous Crystalline Unfurl (re-expanding OUT OF the spinning Astrolabe wheel!)
    private func synthBlackHoleExpand() -> [Float] {
        let dur = 0.38
        let n = Int(dur * sampleRate)
        var out = [Float](repeating: 0, count: n)
        var phaseRise = 0.0
        var rng: UInt64 = 0x83C83019
        var lpState = 0.0

        // Lush 2002 Japanese crystal triad: E5 (659.25), B5 (987.77), F#6 (1479.98)
        let freqs = [659.25, 987.77, 1479.98]
        for i in 0..<n {
            let t = Double(i) / sampleRate
            let u = t / dur
            let att = min(1.0, t / 0.018)
            let decay = exp(-t * 7.8)

            // Upward singularity bloom (90 Hz -> 440 Hz fast spring lift)
            let fRise = 90.0 + 350.0 * (1.0 - exp(-t * 14.0))
            phaseRise += 2.0 * .pi * fRise / sampleRate
            let lift = sin(phaseRise) * exp(-t * 14.0) * 0.22

            var chord = 0.0
            for (idx, f) in freqs.enumerated() {
                let stagger = max(0.0, t - Double(idx) * 0.018)
                if stagger > 0 {
                    let cEnv = min(1.0, stagger / 0.008) * exp(-stagger * (7.5 + Double(idx) * 2.0))
                    chord += sin(2.0 * .pi * f * stagger) * cEnv * (0.16 / (1.0 + Double(idx) * 0.25))
                }
            }

            // Soft upward misty air shimmer
            rng = rng &* 6364136223846793005 &+ 1442695040888963407
            let white = Double(Int64(bitPattern: rng) >> 33) / Double(1 << 30)
            let cutoff = 0.04 + 0.26 * min(1.0, u * 1.4)
            lpState += cutoff * (white - lpState)
            let mist = lpState * att * exp(-t * 11.0) * 0.22

            out[i] = Float((lift + chord + mist) * (0.35 + 0.65 * decay))
        }
        return out
    }

    /// 4. Backstage ◇ CAM Double-Relay Fan-Out (warm copper/optical two-step chime)
    private func synthSubBladeOpen() -> [Float] {
        let dur = 0.20
        let n = Int(dur * sampleRate)
        var out = [Float](repeating: 0, count: n)
        for i in 0..<n {
            let t = Double(i) / sampleRate
            var s = 0.0
            // Note 1: A5 (880 Hz)
            s += sin(2.0 * .pi * 880.0 * t) * min(1.0, t / 0.003) * exp(-t * 28.0) * 0.30
            // Note 2: E6 (1318.5 Hz) 48ms later
            let t2 = t - 0.048
            if t2 > 0 {
                s += sin(2.0 * .pi * 1318.5 * t2) * min(1.0, t2 / 0.003) * exp(-t2 * 24.0) * 0.28
            }
            out[i] = Float(s)
        }
        return out
    }

    /// 5. Dreamy 2002 NHK / ALTIMIT Visual Plate Arrival Shimmer (DIR drops a molecule/photo!)
    private func synthDirectorCue() -> [Float] {
        let dur = 0.52
        let n = Int(dur * sampleRate)
        var out = [Float](repeating: 0, count: n)
        // Airy Japanese sus2 pentatonic arpeggio: D5 (587.3), A5 (880.0), E6 (1318.5)
        let notes: [(Double, Double)] = [(0.0, 587.33), (0.055, 880.0), (0.115, 1318.51)]
        for i in 0..<n {
            let t = Double(i) / sampleRate
            var s = 0.0
            for (idx, (start, freq)) in notes.enumerated() {
                let dt = t - start
                if dt > 0 {
                    let env = min(1.0, dt / 0.010) * exp(-dt * 6.8)
                    let bell = sin(2.0 * .pi * freq * dt + 0.3 * sin(2.0 * .pi * freq * 2.0 * dt) * exp(-dt * 18.0))
                    s += bell * env * (0.20 - Double(idx) * 0.03)
                }
            }
            out[i] = Float(s)
        }
        return out
    }

    /// 6. 1983 Broadcast Mechanical Relay Click + Warm Double-Tone Tally Confirm
    private func synthRecStart() -> [Float] {
        let dur = 0.28
        let n = Int(dur * sampleRate)
        var out = [Float](repeating: 0, count: n)
        for i in 0..<n {
            let t = Double(i) / sampleRate
            // Crisp 6ms mechanical relay tick at t=0
            let click = sin(2.0 * .pi * 240.0 * t) * exp(-t * 320.0) * 0.45
            // Warm tube double-tone (440 Hz -> 659.25 Hz)
            let t1 = t - 0.012
            var tone = 0.0
            if t1 > 0 && t1 < 0.095 {
                tone += sin(2.0 * .pi * 440.0 * t1) * min(1.0, t1 / 0.005) * exp(-t1 * 18.0) * 0.28
            }
            let t2 = t - 0.092
            if t2 > 0 {
                tone += sin(2.0 * .pi * 659.25 * t2) * min(1.0, t2 / 0.005) * exp(-t2 * 14.0) * 0.30
            }
            out[i] = Float(click + tone)
        }
        return out
    }

    /// 7. Warm Descending Tape-Stop Relay Latch
    private func synthRecStop() -> [Float] {
        let dur = 0.26
        let n = Int(dur * sampleRate)
        var out = [Float](repeating: 0, count: n)
        for i in 0..<n {
            let t = Double(i) / sampleRate
            var s = 0.0
            if t < 0.09 {
                s += sin(2.0 * .pi * 659.25 * t) * min(1.0, t / 0.005) * exp(-t * 18.0) * 0.25
            }
            let t2 = t - 0.082
            if t2 > 0 {
                s += sin(2.0 * .pi * 440.0 * t2) * min(1.0, t2 / 0.005) * exp(-t2 * 15.0) * 0.28
                s += sin(2.0 * .pi * 180.0 * t2) * exp(-t2 * 260.0) * 0.32
            }
            out[i] = Float(s)
        }
        return out
    }

    /// 8. Subtle Tactile Broadcast Desk Mute Switch Thud
    private func synthMuteToggle() -> [Float] {
        let dur = 0.055
        let n = Int(dur * sampleRate)
        var out = [Float](repeating: 0, count: n)
        for i in 0..<n {
            let t = Double(i) / sampleRate
            let thud = sin(2.0 * .pi * 310.0 * t) * exp(-t * 120.0) * 0.38
            let tick = sin(2.0 * .pi * 1680.0 * t) * exp(-t * 240.0) * 0.14
            out[i] = Float(thud + tick)
        }
        return out
    }

    /// 9. Ethereal Glass Prism Whoosh on Orientation Sweep
    private func synthRotatePrism() -> [Float] {
        let dur = 0.30
        let n = Int(dur * sampleRate)
        var out = [Float](repeating: 0, count: n)
        var phase = 0.0
        for i in 0..<n {
            let t = Double(i) / sampleRate
            let u = t / dur
            let env = sin(u * .pi) * exp(-u * 1.4)
            let f = 520.0 + 780.0 * sin(u * .pi * 0.85)
            phase += 2.0 * .pi * f / sampleRate
            out[i] = Float(sin(phase) * env * 0.18)
        }
        return out
    }
}
