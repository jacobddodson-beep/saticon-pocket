import AVFoundation
import Foundation

/// Bespoke 2002 Tokyo / ALTIMIT OS × 1983 Optical Broadcast Sound Effects (Pure Electronic Bells).
enum SaticonSFX: CaseIterable {
    case diamondTap        // Crisp glassy ALTIMIT spine diamond bell
    case blackHoleCollapse // Descending glassy bell vortex pull into spinning Astrolabe
    case blackHoleExpand   // Luminous DX7/ALTIMIT celadon triad bloom out of Astrolabe
    case subBladeOpen      // Delicate brass/glass double-bell fan-out (◇ CAM)
    case directorCue       // Dreamy NHK/ALTIMIT 4-note electronic wind-bell shimmer
    case recStart          // Warm double-bell broadcast tally confirm
    case recStop           // Gentle descending two-bell latch
    case muteToggle        // Subtle muted electronic bell tap
    case rotatePrism       // Crystalline rising bell chord on screen orientation change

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

/// Bulletproof 48 kHz Pure Electronic Bell SFX Engine.
/// Uses an in-memory RAM-cached `AVAudioPlayer` polyphonic pool for local iPhone playback
/// (zero `AVAudioEngine` graph/sample-rate failures, immune to route changes & silent switch!)
/// while simultaneously feeding exact 48 kHz PCM into `BroadcastAudioEngine` for YouTube Live & Photos!
final class SaticonSFXEngine: NSObject, ObservableObject {
    @Published var enabled: Bool = true
    @Published var volume: Float = 0.80            // 0..1 local & stream bell gain (-7.5 dBFS WAV headroom = zero clip!)
    @Published var routeToStream: Bool = true      // Mix crystal-clear bells directly into YouTube Live & Photos!
    @Published var statusSummary: String = "INITIALIZING BELLS…"

    /// Direct broadcast bus callback: (mono48kFloatSamples, gain)
    var onBroadcastSFX: (([Float], Float) -> Void)?

    /// Queries whether microphone capture / recording / streaming is currently active so we never disrupt mic input!
    var isMicActive: () -> Bool = { false }

    private let sampleRate: Double = 48000.0
    private var samplesBySFX: [SaticonSFX: [Float]] = [:]
    private var wavDataBySFX: [SaticonSFX: Data] = [:]

    // 6-voice strongly-held AVAudioPlayer ring so overlapping bell tails play out smoothly without ARC cutoff!
    private var activePlayers: [AVAudioPlayer] = []
    private let maxPolyphony = 6
    private let lock = NSLock()
    private var loadedWavCount = 0

    override init() {
        super.init()
        bakeAllWaveforms()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAudioRouteOrInterruption),
            name: AVAudioSession.routeChangeNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAudioRouteOrInterruption),
            name: AVAudioSession.interruptionNotification,
            object: nil
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func handleAudioRouteOrInterruption() {
        refreshStatus()
    }

    private func refreshStatus(errorNote: String? = nil) {
        let sess = AVAudioSession.sharedInstance()
        let outPort = sess.currentRoute.outputs.first?.portName ?? "SPEAKER"
        let msg: String
        if let err = errorNote {
            msg = "SFX ERR: \(err)"
        } else {
            msg = "\(loadedWavCount)/\(SaticonSFX.allCases.count) BELLS READY • \(outPort.uppercased())"
        }
        DispatchQueue.main.async {
            self.statusSummary = msg
        }
    }

    /// Ensures iOS audio session always routes local SFX cleanly to the main loudspeaker (or headphones/BT),
    /// NEVER stuck on the quiet top earpiece and NEVER killed by AVAudioEngine config changes!
    private func configureAudioSessionForSFX() {
        let sess = AVAudioSession.sharedInstance()
        let micOn = isMicActive()
        do {
            if micOn {
                if sess.category != .playAndRecord || sess.mode != .default {
                    try sess.setCategory(
                        .playAndRecord,
                        mode: .default,
                        options: [.defaultToSpeaker, .allowBluetooth, .allowBluetoothA2DP, .mixWithOthers]
                    )
                }
                try sess.setActive(true)
                // Only force bottom loudspeaker when no external headphones / Bluetooth / USB DAC output is plugged in
                let hasExternalOut = sess.currentRoute.outputs.contains { port in
                    port.portType != .builtInReceiver && port.portType != .builtInSpeaker
                }
                if !hasExternalOut {
                    try? sess.overrideOutputAudioPort(.speaker)
                }
            } else {
                // Pure .playback ignores the iPhone silent/mute switch and plays full stereo through main speakers!
                if sess.category != .playback {
                    try sess.setCategory(.playback, mode: .default, options: [.mixWithOthers])
                }
                try sess.setActive(true)
            }
        } catch {
            refreshStatus(errorNote: error.localizedDescription)
        }
    }

    func play(_ sfx: SaticonSFX, gainScale: Float = 1.0) {
        guard enabled, volume > 0.01 else { return }
        guard let rawSamples = samplesBySFX[sfx], let wavData = wavDataBySFX[sfx] else { return }
        let finalGain = min(1.0, max(0.0, volume * gainScale))

        // 1. Feed directly into YouTube Live & MasterRecorder 48 kHz broadcast bus (protected by -1 dBFS limiter!)
        if routeToStream {
            onBroadcastSFX?(rawSamples, finalGain * 0.72)
        }

        // 2. Rock-solid polyphonic local iPhone playback via RAM-cached AVAudioPlayer!
        lock.lock()
        configureAudioSessionForSFX()
        // Prune finished players first
        activePlayers.removeAll { !$0.isPlaying }
        if activePlayers.count >= maxPolyphony {
            let oldest = activePlayers.removeFirst()
            oldest.stop()
        }
        do {
            let player = try AVAudioPlayer(data: wavData, fileTypeHint: AVFileType.wav.rawValue)
            // WAVs are already studio-mastered at -7.5 dBFS peak so 0.92 is crisp, clear, and mathematically clip-free!
            player.volume = min(1.0, finalGain * 0.92)
            player.prepareToPlay()
            if player.play() {
                activePlayers.append(player)
                lock.unlock()
                refreshStatus()
            } else {
                lock.unlock()
                refreshStatus(errorNote: "PLAY RETURNED FALSE")
            }
        } catch {
            lock.unlock()
            refreshStatus(errorNote: error.localizedDescription)
        }
    }

    // =========================================================================
    // ZERO-FAIL PURE SWIFT RIFF WAV LOADER & ENCODER + PURE BELL FALLBACKS
    // =========================================================================
    private static func readU32LE(_ b: [UInt8], at idx: Int) -> UInt32 {
        let b0 = UInt32(b[idx])
        let b1 = UInt32(b[idx + 1]) << 8
        let b2 = UInt32(b[idx + 2]) << 16
        let b3 = UInt32(b[idx + 3]) << 24
        return b0 | b1 | b2 | b3
    }

    private func loadBundledWAVDataAndSamples(_ name: String) -> (Data, [Float])? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "wav"),
              let data = try? Data(contentsOf: url),
              data.count > 44 else { return nil }

        // Parse 16-bit PCM mono WAV "data" chunk directly into [-1, 1] Float samples for BroadcastAudioEngine!
        let bytes = [UInt8](data)
        let total = bytes.count
        var offset = 12
        var samples: [Float] = []

        while offset + 8 <= total {
            let isData = bytes[offset] == 0x64
                && bytes[offset + 1] == 0x61
                && bytes[offset + 2] == 0x74
                && bytes[offset + 3] == 0x61
            let chunkSize = Int(Self.readU32LE(bytes, at: offset + 4))
            let payloadStart = offset + 8
            let payloadEnd = min(total, payloadStart + chunkSize)
            if isData {
                let sampleCount = max(0, (payloadEnd - payloadStart) / 2)
                samples.reserveCapacity(sampleCount)
                var p = payloadStart
                while p + 1 < payloadEnd {
                    let lo = UInt16(bytes[p])
                    let hi = UInt16(bytes[p + 1]) << 8
                    let s16 = Int16(bitPattern: lo | hi)
                    samples.append(Float(s16) / 32768.0)
                    p += 2
                }
                break
            }
            offset = payloadStart + chunkSize + (chunkSize & 1)
        }
        guard !samples.isEmpty else { return nil }
        return (data, samples)
    }

    private func encodeMono48kWAV(_ samples: [Float]) -> Data {
        let dataBytes = samples.count * 2
        var out = Data(capacity: 44 + dataBytes)
        func appendU32(_ v: UInt32) {
            let le = v.littleEndian
            Swift.withUnsafeBytes(of: le) { out.append(contentsOf: $0) }
        }
        func appendU16(_ v: UInt16) {
            let le = v.littleEndian
            Swift.withUnsafeBytes(of: le) { out.append(contentsOf: $0) }
        }
        out.append(contentsOf: [0x52, 0x49, 0x46, 0x46]) // RIFF
        appendU32(UInt32(36 + dataBytes))
        out.append(contentsOf: [0x57, 0x41, 0x56, 0x45]) // WAVE
        out.append(contentsOf: [0x66, 0x6D, 0x74, 0x20]) // fmt 
        appendU32(16)
        appendU16(1)       // PCM
        appendU16(1)       // Mono
        appendU32(48000)   // Sample rate
        appendU32(96000)   // Byte rate
        appendU16(2)       // Block align
        appendU16(16)      // Bits per sample
        out.append(contentsOf: [0x64, 0x61, 0x74, 0x61]) // data
        appendU32(UInt32(dataBytes))
        for s in samples {
            let clamped = max(-0.98, min(0.98, s))
            let i16 = Int16(clamped * 32767.0).littleEndian
            Swift.withUnsafeBytes(of: i16) { out.append(contentsOf: $0) }
        }
        return out
    }

    private func bakeAllWaveforms() {
        loadedWavCount = 0
        for sfx in SaticonSFX.allCases {
            if let (wavData, pcm) = loadBundledWAVDataAndSamples(sfx.wavBaseName) {
                wavDataBySFX[sfx] = wavData
                samplesBySFX[sfx] = pcm
                loadedWavCount += 1
            } else {
                let pcm: [Float]
                switch sfx {
                case .diamondTap:        pcm = synthDiamondTap()
                case .blackHoleCollapse: pcm = synthBlackHoleCollapse()
                case .blackHoleExpand:   pcm = synthBlackHoleExpand()
                case .subBladeOpen:      pcm = synthSubBladeOpen()
                case .directorCue:       pcm = synthDirectorCue()
                case .recStart:          pcm = synthRecStart()
                case .recStop:           pcm = synthRecStop()
                case .muteToggle:        pcm = synthMuteToggle()
                case .rotatePrism:       pcm = synthRotatePrism()
                }
                samplesBySFX[sfx] = pcm
                wavDataBySFX[sfx] = encodeMono48kWAV(pcm)
            }
        }
        refreshStatus()
    }

    // Pure electronic bell fallbacks (zero air/noise/harsh clicks)
    private func synthDiamondTap() -> [Float] {
        let dur = 0.22
        let n = Int(dur * sampleRate)
        var out = [Float](repeating: 0, count: n)
        for i in 0..<n {
            let t = Double(i) / sampleRate
            let att = 0.5 - 0.5 * cos(.pi * min(1.0, t / 0.004))
            let env = att * exp(-t * 16.0)
            let fm = 0.45 * sin(2.0 * .pi * 2637.0 * t) * exp(-t * 28.0)
            out[i] = Float(sin(2.0 * .pi * 1318.5 * t + fm) * env * 0.36)
        }
        return out
    }

    private func synthBlackHoleCollapse() -> [Float] {
        let dur = 0.25
        let n = Int(dur * sampleRate)
        var out = [Float](repeating: 0, count: n)
        var phase = 0.0
        for i in 0..<n {
            let t = Double(i) / sampleRate
            let u = t / dur
            let env = sin(min(1.0, t / 0.008) * .pi * 0.5) * exp(-t * 12.0) * (1.0 - 0.85 * u * u)
            let f = 1480.0 * pow(0.32, u)
            phase += 2.0 * .pi * f / sampleRate
            let fm = 0.45 * sin(phase * 2.0) * exp(-t * 16.0)
            out[i] = Float(sin(phase + fm) * env * 0.36)
        }
        return out
    }

    private func synthBlackHoleExpand() -> [Float] {
        let dur = 0.60
        let n = Int(dur * sampleRate)
        var out = [Float](repeating: 0, count: n)
        let freqs = [659.25, 987.77, 1479.98]
        for i in 0..<n {
            let t = Double(i) / sampleRate
            var chord = 0.0
            for (idx, f) in freqs.enumerated() {
                let stagger = max(0.0, t - Double(idx) * 0.024)
                if stagger > 0 {
                    let att = 0.5 - 0.5 * cos(.pi * min(1.0, stagger / 0.010))
                    let cEnv = att * exp(-stagger * (5.5 + Double(idx) * 1.2))
                    let fm = 0.35 * sin(2.0 * .pi * f * 2.0 * stagger) * exp(-stagger * 15.0)
                    chord += sin(2.0 * .pi * f * stagger + fm) * cEnv * (0.18 / (1.0 + Double(idx) * 0.22))
                }
            }
            out[i] = Float(chord)
        }
        return out
    }

    private func synthSubBladeOpen() -> [Float] {
        let dur = 0.30
        let n = Int(dur * sampleRate)
        var out = [Float](repeating: 0, count: n)
        for i in 0..<n {
            let t = Double(i) / sampleRate
            var s = 0.0
            s += sin(2.0 * .pi * 880.0 * t) * (0.5 - 0.5 * cos(.pi * min(1.0, t / 0.005))) * exp(-t * 14.0) * 0.28
            let t2 = t - 0.055
            if t2 > 0 {
                s += sin(2.0 * .pi * 1318.5 * t2) * (0.5 - 0.5 * cos(.pi * min(1.0, t2 / 0.005))) * exp(-t2 * 12.0) * 0.26
            }
            out[i] = Float(s)
        }
        return out
    }

    private func synthDirectorCue() -> [Float] {
        let dur = 0.62
        let n = Int(dur * sampleRate)
        var out = [Float](repeating: 0, count: n)
        let notes: [(Double, Double)] = [(0.0, 587.33), (0.055, 880.0), (0.115, 1318.51)]
        for i in 0..<n {
            let t = Double(i) / sampleRate
            var s = 0.0
            for (idx, (start, freq)) in notes.enumerated() {
                let dt = t - start
                if dt > 0 {
                    let att = 0.5 - 0.5 * cos(.pi * min(1.0, dt / 0.010))
                    let env = att * exp(-dt * 6.0)
                    let bell = sin(2.0 * .pi * freq * dt + 0.3 * sin(2.0 * .pi * freq * 2.0 * dt) * exp(-dt * 18.0))
                    s += bell * env * (0.20 - Double(idx) * 0.03)
                }
            }
            out[i] = Float(s)
        }
        return out
    }

    private func synthRecStart() -> [Float] {
        let dur = 0.38
        let n = Int(dur * sampleRate)
        var out = [Float](repeating: 0, count: n)
        for i in 0..<n {
            let t = Double(i) / sampleRate
            var s = 0.0
            s += sin(2.0 * .pi * 587.33 * t) * (0.5 - 0.5 * cos(.pi * min(1.0, t / 0.006))) * exp(-t * 14.0) * 0.28
            let t2 = t - 0.085
            if t2 > 0 {
                s += sin(2.0 * .pi * 880.0 * t2) * (0.5 - 0.5 * cos(.pi * min(1.0, t2 / 0.006))) * exp(-t2 * 11.0) * 0.30
            }
            out[i] = Float(s)
        }
        return out
    }

    private func synthRecStop() -> [Float] {
        let dur = 0.36
        let n = Int(dur * sampleRate)
        var out = [Float](repeating: 0, count: n)
        for i in 0..<n {
            let t = Double(i) / sampleRate
            var s = 0.0
            s += sin(2.0 * .pi * 880.0 * t) * (0.5 - 0.5 * cos(.pi * min(1.0, t / 0.006))) * exp(-t * 15.0) * 0.26
            let t2 = t - 0.085
            if t2 > 0 {
                s += sin(2.0 * .pi * 587.33 * t2) * (0.5 - 0.5 * cos(.pi * min(1.0, t2 / 0.006))) * exp(-t2 * 12.0) * 0.28
            }
            out[i] = Float(s)
        }
        return out
    }

    private func synthMuteToggle() -> [Float] {
        let dur = 0.16
        let n = Int(dur * sampleRate)
        var out = [Float](repeating: 0, count: n)
        for i in 0..<n {
            let t = Double(i) / sampleRate
            let att = 0.5 - 0.5 * cos(.pi * min(1.0, t / 0.004))
            out[i] = Float(sin(2.0 * .pi * 740.0 * t) * att * exp(-t * 24.0) * 0.30)
        }
        return out
    }

    private func synthRotatePrism() -> [Float] {
        let dur = 0.42
        let n = Int(dur * sampleRate)
        var out = [Float](repeating: 0, count: n)
        let freqs = [783.99, 1174.66]
        for i in 0..<n {
            let t = Double(i) / sampleRate
            var s = 0.0
            for (idx, f) in freqs.enumerated() {
                let dt = max(0.0, t - Double(idx) * 0.04)
                if dt > 0 {
                    let att = 0.5 - 0.5 * cos(.pi * min(1.0, dt / 0.010))
                    s += sin(2.0 * .pi * f * dt) * att * exp(-dt * 9.0) * 0.22
                }
            }
            out[i] = Float(s)
        }
        return out
    }
}
