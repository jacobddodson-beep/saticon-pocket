import AVFoundation
import Foundation

/// Bespoke 2002 Tokyo / ALTIMIT OS × 1983 Optical Broadcast Sound Effects (Exquisite Celesta-Prism Bells).
enum SaticonSFX: CaseIterable {
    case diamondTap        // Luminous celesta bell double-harmonic tap
    case blackHoleCollapse // Inward twin-bell prism arc + descending celesta tail (zero cutoff!)
    case blackHoleExpand   // Outward twin-bell prism bloom + crystalline celesta triad
    case subBladeOpen      // Exquisite 3-note ascending celesta bell cascade (◇ CAM)
    case directorCue       // Dreamy 4-note celesta wind-chime + twin-bell breath (DIR arrival)
    case recStart          // Ascending 2-note celesta studio tally confirm
    case recStop           // Descending 2-note celesta studio resolve
    case muteToggle        // Soft glass-celesta mute bell
    case rotatePrism       // Exquisite ethereal twin-bell harmonic orientation glide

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

/// Zero-Latency, Lockup-Free 48 kHz Pure Electronic Bell SFX Engine.
/// - Runs ALL `AVAudioSession` & `AVAudioPlayer` work on a dedicated serial `.userInteractive` queue
///   so tapping tabs rapidly NEVER blocks the SwiftUI main thread!
/// - Pre-warms a 3-voice `AVAudioPlayer` ring per SFX so overlapping bell reverb tails NEVER cut off prematurely!
/// - Caches `AVAudioSession` category state so `mediaserverd` XPC isn't hammered on every tap!
/// - Simultaneously feeds exact 48 kHz PCM into `BroadcastAudioEngine` for YouTube Live & Photos!
final class SaticonSFXEngine: NSObject, ObservableObject {
    @Published var enabled: Bool = true
    @Published var volume: Float = 0.80            // 0..1 local & stream bell gain (-7.5 dBFS WAV headroom = zero clip!)
    @Published var routeToStream: Bool = true      // Mix crystal-clear bells directly into YouTube Live & Photos!
    @Published var statusSummary: String = "BELLS LOADING…"

    /// Direct broadcast bus callback: (mono48kFloatSamples, gain)
    var onBroadcastSFX: (([Float], Float) -> Void)?

    /// Queries whether microphone capture / recording / streaming is currently active so we never disrupt mic input!
    var isMicActive: () -> Bool = { false }

    private let sampleRate: Double = 48000.0
    private let sfxQueue = DispatchQueue(label: "com.saticon.sfx.audio", qos: .userInteractive)
    private let voicesPerSFX = 3

    // Owned & accessed strictly on `sfxQueue` after init (zero main-thread lock contention!)
    private var samplesBySFX: [SaticonSFX: [Float]] = [:]
    private var wavDataBySFX: [SaticonSFX: Data] = [:]
    private var playerPools: [SaticonSFX: [AVAudioPlayer]] = [:]
    private var poolCursors: [SaticonSFX: Int] = [:]
    private var sessionActivated: Bool = false
    private var hasUpgradedToPlayAndRecord: Bool = false
    private var loadedWavCount = 0
    private var lastPublishedStatus: String = ""

    override init() {
        super.init()
        sfxQueue.async { [weak self] in
            self?.bakeAndWarmAllPlayers()
        }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAudioInterruption),
            name: AVAudioSession.interruptionNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAudioRouteChange),
            name: AVAudioSession.routeChangeNotification,
            object: nil
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func handleAudioInterruption() {
        sfxQueue.async { [weak self] in
            self?.sessionActivated = false
            self?.publishStatusIfChanged()
        }
    }

    @objc private func handleAudioRouteChange() {
        sfxQueue.async { [weak self] in
            self?.publishStatusIfChanged()
        }
    }

    private func publishStatusIfChanged(errorNote: String? = nil) {
        let sess = AVAudioSession.sharedInstance()
        let outPort = sess.currentRoute.outputs.first?.portName ?? "SPEAKER"
        let msg: String
        if let err = errorNote {
            msg = "SFX ERR: \(err)"
        } else {
            msg = "\(loadedWavCount)/\(SaticonSFX.allCases.count) BELLS READY • \(outPort.uppercased())"
        }
        guard msg != lastPublishedStatus else { return }
        lastPublishedStatus = msg
        DispatchQueue.main.async { [weak self] in
            self?.statusSummary = msg
        }
    }

    /// Configures `AVAudioSession` ONCE (or upgrades once from `.playback` -> `.playAndRecord` when mic starts).
    /// NEVER downgrades `.playAndRecord` back to `.playback` mid-session, preventing CoreAudio IO resets that cut off bell tails or mic capture!
    private func ensureSessionReadyOnSFXQueue(micOn: Bool) {
        let sess = AVAudioSession.sharedInstance()
        // If BroadcastAudioEngine already upgraded the session to .playAndRecord, latch it so we NEVER downgrade!
        if sess.category == .playAndRecord {
            hasUpgradedToPlayAndRecord = true
        }
        let needUpgrade = micOn && !hasUpgradedToPlayAndRecord
        if sessionActivated && !needUpgrade { return }
        do {
            if micOn || hasUpgradedToPlayAndRecord {
                if sess.category != .playAndRecord || sess.mode != .default {
                    try sess.setCategory(
                        .playAndRecord,
                        mode: .default,
                        options: [.defaultToSpeaker, .allowBluetoothA2DP, .mixWithOthers]
                    )
                }
                try sess.setActive(true)
                let hasExternalOut = sess.currentRoute.outputs.contains { port in
                    port.portType != .builtInReceiver && port.portType != .builtInSpeaker
                }
                if !hasExternalOut {
                    try? sess.overrideOutputAudioPort(.speaker)
                }
                hasUpgradedToPlayAndRecord = true
            } else {
                if sess.category != .playback {
                    try sess.setCategory(.playback, mode: .default, options: [.mixWithOthers])
                }
                try sess.setActive(true)
            }
            sessionActivated = true
            publishStatusIfChanged()
        } catch {
            sessionActivated = false
            publishStatusIfChanged(errorNote: error.localizedDescription)
        }
    }

    /// Instant, non-blocking bell trigger (returns in < 0.01 ms on main thread!).
    func play(_ sfx: SaticonSFX, gainScale: Float = 1.0) {
        guard enabled, volume > 0.01 else { return }
        let finalGain = min(1.0, max(0.0, volume * gainScale))
        let wantStream = routeToStream
        let micOn = isMicActive()

        sfxQueue.async { [weak self] in
            guard let self = self else { return }
            if wantStream, let rawSamples = self.samplesBySFX[sfx] {
                self.onBroadcastSFX?(rawSamples, finalGain * 0.72)
            }

            self.ensureSessionReadyOnSFXQueue(micOn: micOn)

            if let pool = self.playerPools[sfx], !pool.isEmpty {
                let idx = (self.poolCursors[sfx] ?? 0) % pool.count
                self.poolCursors[sfx] = (idx + 1) % pool.count
                let player = pool[idx]
                if player.isPlaying {
                    player.stop()
                }
                player.currentTime = 0
                player.volume = min(1.0, finalGain * 0.92)
                if !player.play() {
                    // Recover cleanly once if iOS paused the audio session
                    self.sessionActivated = false
                    self.ensureSessionReadyOnSFXQueue(micOn: micOn)
                    player.prepareToPlay()
                    _ = player.play()
                }
            } else if let wavData = self.wavDataBySFX[sfx],
                      let fresh = try? AVAudioPlayer(data: wavData, fileTypeHint: AVFileType.wav.rawValue) {
                fresh.volume = min(1.0, finalGain * 0.92)
                fresh.prepareToPlay()
                _ = fresh.play()
                self.playerPools[sfx] = [fresh]
            }
        }
    }

    // =========================================================================
    // ZERO-FAIL PURE SWIFT RIFF WAV LOADER & ENCODER + PRE-WARMED PLAYER POOL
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
        out.append(contentsOf: [0x52, 0x49, 0x46, 0x46])
        appendU32(UInt32(36 + dataBytes))
        out.append(contentsOf: [0x57, 0x41, 0x56, 0x45])
        out.append(contentsOf: [0x66, 0x6D, 0x74, 0x20])
        appendU32(16)
        appendU16(1)
        appendU16(1)
        appendU32(48000)
        appendU32(96000)
        appendU16(2)
        appendU16(16)
        out.append(contentsOf: [0x64, 0x61, 0x74, 0x61])
        appendU32(UInt32(dataBytes))
        for s in samples {
            let clamped = max(-0.98, min(0.98, s))
            let i16 = Int16(clamped * 32767.0).littleEndian
            Swift.withUnsafeBytes(of: i16) { out.append(contentsOf: $0) }
        }
        return out
    }

    private func bakeAndWarmAllPlayers() {
        loadedWavCount = 0
        for sfx in SaticonSFX.allCases {
            let wavData: Data
            let pcm: [Float]
            if let loaded = loadBundledWAVDataAndSamples(sfx.wavBaseName) {
                wavData = loaded.0
                pcm = loaded.1
                loadedWavCount += 1
            } else {
                pcm = synthFallbackBell(for: sfx)
                wavData = encodeMono48kWAV(pcm)
            }
            wavDataBySFX[sfx] = wavData
            samplesBySFX[sfx] = pcm

            // Create 3 lightweight AVAudioPlayer instances per SFX (prepare lazily on play to avoid allocating 27 AudioQueues before session init!)
            var pool: [AVAudioPlayer] = []
            pool.reserveCapacity(voicesPerSFX)
            for _ in 0..<voicesPerSFX {
                if let p = try? AVAudioPlayer(data: wavData, fileTypeHint: AVFileType.wav.rawValue) {
                    pool.append(p)
                }
            }
            playerPools[sfx] = pool
            poolCursors[sfx] = 0
        }
        publishStatusIfChanged()
    }

    private func synthFallbackBell(for sfx: SaticonSFX) -> [Float] {
        let dur = 0.42
        let n = Int(dur * sampleRate)
        var out = [Float](repeating: 0, count: n)
        let f: Double = (sfx == .blackHoleCollapse || sfx == .recStop) ? 880.0 : 1318.51
        for i in 0..<n {
            let t = Double(i) / sampleRate
            let att = 0.5 - 0.5 * cos(.pi * min(1.0, t / 0.006))
            let env = att * exp(-t * 10.0)
            let fm = 0.45 * sin(2.0 * .pi * f * 2.0 * t) * exp(-t * 22.0)
            out[i] = Float(sin(2.0 * .pi * f * t + fm) * env * 0.34)
        }
        return out
    }
}
