import Accelerate
import AVFoundation
import CoreMedia
import Foundation
import QuartzCore

/// Selectable live audio ingest source for SaticonPocket.
enum AudioInputSource: String, CaseIterable, Identifiable {
    case iosMic  = "USB / MIC"
    case vrdRCA  = "VRD-MC3"
    case bothMix = "BOTH MIX"
    var id: String { rawValue }
}

/// 1-Tap Broadcast Microphone Presets tailored for vintage dynamic mics & live copy-shop streaming.
enum AudioPreset: String, CaseIterable, Identifiable {
    case prologueSM58  = "24L → SM58"
    case midnightRadio = "MIDNIGHT"
    case callInDesk    = "CALL-IN"
    case rawBypass     = "RAW"
    var id: String { rawValue }
}

/// Thread-safe value snapshot of all real-time audio DSP parameters.
struct AudioDSPParams: Equatable {
    var inputSource: AudioInputSource = .iosMic
    var vrdAuxMix: Float = 0.65           // 0 .. 1 blend level for VRD-MC3 RCA in BOTH MIX mode
    var bypass: Bool = false
    var muted: Bool = false
    var inputGainDb: Float = 3.0          // -12 .. +24 dB preamp trim

    // 1. Steep 24 dB/oct 4th-order Butterworth High-Pass Filter (kills handling thumps!)
    var hpfEnabled: Bool = true
    var hpfHz: Float = 95.0               // 60 .. 160 Hz

    // 2. 48 kHz STFT Spectral Denoiser + Low-Mid Handling-Thump Suppressor + Downward Expander
    var denoiseAmount: Float = 0.55       // 0 .. 1
    var thumpKiller: Float = 0.65         // 0 .. 1
    var gateThresholdDb: Float = -48.0    // -65 (off) .. -20 dB

    // 3. SM58 Sculpting Parametric EQ + 13.5 kHz Capsule Hiss Guard
    var mudCutDb: Float = -3.0            // 260 Hz bell (-8 .. +4 dB)
    var presenceDb: Float = 4.0           // 4.5 kHz wide SM58 bell (-3 .. +8 dB)
    var airShelfDb: Float = 2.5           // 9.0 kHz high shelf (0 .. +6 dB)
    var hissGuardEnabled: Bool = true     // 13.5 kHz gentle LPF (Prologue 24L tops out @ 13 kHz)

    // 4. High-Frequency Harmonic Exciter (synthesizes crisp 8-16 kHz sheen from 4-8 kHz!)
    var exciterMix: Float = 0.22          // 0 .. 1

    // 5. Broadcast Vocal Dynamics (Opto Compressor + 6.5 kHz De-Esser + -1 dBFS Safety Limiter)
    var compAmount: Float = 0.45          // 0 .. 1
    var deEsserAmount: Float = 0.35       // 0 .. 1

    // 6. Analog Capture Lip-Sync Mic Delay (aligns instant USB mic with VRD-MC3 video!)
    var syncDelayMs: Float = 90.0         // 0 .. 200 ms

    // Optional: Audio-reactive Astrolabe rings
    var reactiveAstrolabe: Bool = true
}

/// Double-precision Direct-Form II Transposed Biquad Filter (zero zipper noise, studio stability).
private struct BiquadFilter {
    var b0: Double = 1, b1: Double = 0, b2: Double = 0
    var a1: Double = 0, a2: Double = 0
    var z1: Double = 0, z2: Double = 0

    mutating func reset() { z1 = 0; z2 = 0 }

    @inline(__always)
    mutating func process(_ x: Double) -> Double {
        let y = b0 * x + z1
        z1 = b1 * x - a1 * y + z2
        z2 = b2 * x - a2 * y
        return y
    }

    mutating func setHighPass(fs: Double, fc: Double, q: Double) {
        let f = max(20.0, min(fc, fs * 0.45))
        let w0 = 2.0 * Double.pi * f / fs
        let cw = cos(w0), sw = sin(w0)
        let alpha = sw / (2.0 * max(0.1, q))
        let a0 = 1.0 + alpha
        b0 = ((1.0 + cw) * 0.5) / a0
        b1 = -(1.0 + cw) / a0
        b2 = ((1.0 + cw) * 0.5) / a0
        a1 = (-2.0 * cw) / a0
        a2 = (1.0 - alpha) / a0
    }

    mutating func setLowPass(fs: Double, fc: Double, q: Double) {
        let f = max(20.0, min(fc, fs * 0.45))
        let w0 = 2.0 * Double.pi * f / fs
        let cw = cos(w0), sw = sin(w0)
        let alpha = sw / (2.0 * max(0.1, q))
        let a0 = 1.0 + alpha
        b0 = ((1.0 - cw) * 0.5) / a0
        b1 = (1.0 - cw) / a0
        b2 = ((1.0 - cw) * 0.5) / a0
        a1 = (-2.0 * cw) / a0
        a2 = (1.0 - alpha) / a0
    }

    mutating func setBandPass(fs: Double, fc: Double, q: Double) {
        let f = max(20.0, min(fc, fs * 0.45))
        let w0 = 2.0 * Double.pi * f / fs
        let cw = cos(w0), sw = sin(w0)
        let alpha = sw / (2.0 * max(0.1, q))
        let a0 = 1.0 + alpha
        b0 = alpha / a0
        b1 = 0.0
        b2 = -alpha / a0
        a1 = (-2.0 * cw) / a0
        a2 = (1.0 - alpha) / a0
    }

    mutating func setPeaking(fs: Double, fc: Double, q: Double, gainDb: Double) {
        let f = max(20.0, min(fc, fs * 0.45))
        let A = pow(10.0, gainDb / 40.0)
        let w0 = 2.0 * Double.pi * f / fs
        let cw = cos(w0), sw = sin(w0)
        let alpha = sw / (2.0 * max(0.1, q))
        let a0 = 1.0 + alpha / A
        b0 = (1.0 + alpha * A) / a0
        b1 = (-2.0 * cw) / a0
        b2 = (1.0 - alpha * A) / a0
        a1 = (-2.0 * cw) / a0
        a2 = (1.0 - alpha / A) / a0
    }

    mutating func setHighShelf(fs: Double, fc: Double, slope: Double, gainDb: Double) {
        let f = max(20.0, min(fc, fs * 0.45))
        let A = pow(10.0, gainDb / 40.0)
        let w0 = 2.0 * Double.pi * f / fs
        let cw = cos(w0), sw = sin(w0)
        let alpha = (sw / 2.0) * sqrt(max(0.01, (A + 1.0 / A) * (1.0 / slope - 1.0) + 2.0))
        let twoSqrtAAlpha = 2.0 * sqrt(A) * alpha
        let a0 = (A + 1.0) - (A - 1.0) * cw + twoSqrtAAlpha
        b0 = (A * ((A + 1.0) + (A - 1.0) * cw + twoSqrtAAlpha)) / a0
        b1 = (-2.0 * A * ((A - 1.0) + (A + 1.0) * cw)) / a0
        b2 = (A * ((A + 1.0) + (A - 1.0) * cw - twoSqrtAAlpha)) / a0
        a1 = (2.0 * ((A - 1.0) - (A + 1.0) * cw)) / a0
        a2 = ((A + 1.0) - (A - 1.0) * cw - twoSqrtAAlpha) / a0
    }
}

/// Real-time 48 kHz 512-point Overlap-Add (5.3ms hop) Spectral Denoiser using Apple Accelerate vDSP.
/// Tracks stationary room/copier hum + applies smooth Ephraim-Malah Wiener suppression with zero metallic clipping.
private final class SpectralDenoiser {
    private let fftSize = 512
    private let hopSize = 256
    private let halfSize = 256
    private let log2n: vDSP_Length = 9
    private let fftSetup: FFTSetup?

    private var window: [Float]
    private var inRing: [Float]
    private var inCount: Int = 0
    private var olaBuf: [Float]
    private var outFifo: [Float]
    private var outFifoMask: Int = 4095
    private var outReadIdx: Int = 0
    private var outWriteIdx: Int = 512   // 1-frame (10.67ms) constant OLA priming for zero-underflow arbitrary buffer sizes!

    // Spectral buffers
    private var frame: [Float]
    private var realBuf: [Float]
    private var imagBuf: [Float]
    private var magSq: [Float]
    private var noisePsd: [Float]
    private var prevGain: [Float]
    private var learnFramesRemaining: Int = 0
    private var learnAccum: [Float]
    private var learnTotalFrames: Int = 0

    init() {
        self.fftSetup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))
        self.window = [Float](repeating: 0, count: fftSize)
        // CRITICAL: Use vDSP_HANN_DENORM (peak=1.0, 50% OLA sum of Hann = 1.0000 = exact 0.00 dB unity gain!).
        // vDSP_HANN_NORM scales by 1.633 (+4.26 dB unintended boost!).
        vDSP_hann_window(&self.window, vDSP_Length(fftSize), Int32(vDSP_HANN_DENORM))
        for i in 0..<fftSize {
            self.window[i] = sqrtf(max(0.0, self.window[i]))
        }
        self.inRing = [Float](repeating: 0, count: fftSize)
        self.olaBuf = [Float](repeating: 0, count: fftSize)
        self.outFifo = [Float](repeating: 0, count: 4096)
        self.frame = [Float](repeating: 0, count: fftSize)
        self.realBuf = [Float](repeating: 0, count: halfSize)
        self.imagBuf = [Float](repeating: 0, count: halfSize)
        self.magSq = [Float](repeating: 0, count: halfSize)
        self.noisePsd = [Float](repeating: 1e-6, count: halfSize)
        self.prevGain = [Float](repeating: 1.0, count: halfSize)
        self.learnAccum = [Float](repeating: 0, count: halfSize)
    }

    func resetState() {
        for i in 0..<fftSize { inRing[i] = 0; olaBuf[i] = 0 }
        for i in 0..<outFifo.count { outFifo[i] = 0 }
        for i in 0..<halfSize { prevGain[i] = 1.0 }
        inCount = 0
        outReadIdx = 0
        outWriteIdx = 512
    }

    deinit {
        if let setup = fftSetup {
            vDSP_destroy_fftsetup(setup)
        }
    }

    func triggerRoomLearn(frames: Int = 140) {
        learnTotalFrames = frames
        learnFramesRemaining = frames
        for i in 0..<halfSize { learnAccum[i] = 0 }
    }

    var isLearning: Bool { learnFramesRemaining > 0 }

    func processInPlace(_ samples: inout [Float], count: Int, strength: Float) {
        guard let setup = fftSetup, strength > 0.01 || learnFramesRemaining > 0 else { return }

        for i in 0..<count {
            inRing[inCount] = samples[i]
            inCount += 1

            if inCount == fftSize {
                processBlock(setup: setup, strength: strength)
                for k in 0..<hopSize {
                    outFifo[outWriteIdx] = olaBuf[k]
                    outWriteIdx = (outWriteIdx + 1) & outFifoMask
                }
                for k in 0..<hopSize {
                    inRing[k] = inRing[k + hopSize]
                    olaBuf[k] = olaBuf[k + hopSize]
                    olaBuf[k + hopSize] = 0
                }
                inCount = hopSize
            }

            // Pop exactly 1 continuous denoised sample per input sample!
            if outReadIdx != outWriteIdx {
                samples[i] = outFifo[outReadIdx]
                outReadIdx = (outReadIdx + 1) & outFifoMask
            }
        }
    }

    private func processBlock(setup: FFTSetup, strength: Float) {
        // Apply analysis root-Hann window
        vDSP_vmul(inRing, 1, window, 1, &frame, 1, vDSP_Length(fftSize))

        realBuf.withUnsafeMutableBufferPointer { rPtr in
            imagBuf.withUnsafeMutableBufferPointer { iPtr in
                var split = DSPSplitComplex(realp: rPtr.baseAddress!, imagp: iPtr.baseAddress!)
                frame.withUnsafeBytes { raw in
                    let cPtr = raw.bindMemory(to: DSPComplex.self).baseAddress!
                    vDSP_ctoz(cPtr, 2, &split, 1, vDSP_Length(halfSize))
                }
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))

                // Compute magnitude squared for each bin
                vDSP_zvmags(&split, 1, &magSq, 1, vDSP_Length(halfSize))

                // If user pressed LEARN ROOM, accumulate clean room noise fingerprint
                if learnFramesRemaining > 0 {
                    for b in 0..<halfSize {
                        learnAccum[b] += magSq[b]
                    }
                    learnFramesRemaining -= 1
                    if learnFramesRemaining == 0 {
                        let inv = 1.0 / Float(max(1, learnTotalFrames))
                        for b in 0..<halfSize {
                            noisePsd[b] = max(1e-7, learnAccum[b] * inv * 1.15)
                        }
                    }
                } else {
                    // Gentle automatic minimum-statistics noise floor tracking (never tracks voice!)
                    var totalPower: Float = 0
                    vDSP_sve(magSq, 1, &totalPower, vDSP_Length(halfSize))
                    let avgPower = totalPower / Float(halfSize)
                    let isQuietFrame = avgPower < 0.08
                    for b in 0..<halfSize {
                        let p = magSq[b]
                        if p < noisePsd[b] {
                            noisePsd[b] = 0.86 * noisePsd[b] + 0.14 * p
                        } else if isQuietFrame && p < noisePsd[b] * 3.5 {
                            noisePsd[b] = 0.985 * noisePsd[b] + 0.015 * p
                        }
                    }
                }

                // Smooth Decision-Directed Wiener Gain with organic floor (never sounds robotic!)
                // Bin 0 in vDSP_fft_zrip packs real DC (rPtr[0]) and real Nyquist (iPtr[0]) separately!
                let overSub: Float = 1.0 + 1.8 * strength
                let gainFloor: Float = max(0.08, 1.0 - 0.88 * strength)
                rPtr[0] *= gainFloor
                iPtr[0] *= gainFloor
                for b in 1..<halfSize {
                    let p = max(1e-9, magSq[b])
                    let n = max(1e-9, noisePsd[b] * overSub)
                    let postSnr = max(0.0, (p - n) / p)
                    let targetGain = max(gainFloor, sqrtf(postSnr))
                    // Temporal smoothing eliminates musical noise warble
                    let g = 0.62 * prevGain[b] + 0.38 * targetGain
                    prevGain[b] = g
                    // Blend wet/dry cleanly by strength
                    let finalG = (1.0 - strength) + strength * g
                    rPtr[b] *= finalG
                    iPtr[b] *= finalG
                }

                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_INVERSE))
                frame.withUnsafeMutableBytes { raw in
                    let cPtr = raw.bindMemory(to: DSPComplex.self).baseAddress!
                    vDSP_ztoc(&split, 1, cPtr, 2, vDSP_Length(halfSize))
                }
            }
        }

        // Scale inverse FFT by 1 / (2 * fftSize) and apply synthesis root-Hann window
        var scale: Float = 1.0 / Float(2 * fftSize)
        vDSP_vsmul(frame, 1, &scale, &frame, 1, vDSP_Length(fftSize))
        vDSP_vmul(frame, 1, window, 1, &frame, 1, vDSP_Length(fftSize))
        vDSP_vadd(olaBuf, 1, frame, 1, &olaBuf, 1, vDSP_Length(fftSize))
    }
}

/// Isolated lightweight ObservableObject for high-frequency VU & reactive energy telemetry.
/// Prevents 12-20 Hz meter ticks from rebuilding the entire 2,800-line ContentView hierarchy!
final class AudioMeterState: ObservableObject {
    @Published var inputPeakDb: Float = -60.0
    @Published var outputPeakDb: Float = -60.0
    @Published var gainReductionDb: Float = 0.0
    @Published var reactiveLevel: Float = 0.0
}

/// Unified Real-Time 48 kHz Broadcast Audio Engine for SaticonPocket.
/// Captures live audio ONCE from any USB-C XLR interface or built-in mic, sums cleanly to centered
/// broadcast mono, applies the full Shure Prologue 24L -> SM58 DSP chain + lip-sync delay, and feeds
/// mastered CMSampleBuffers simultaneously to BOTH MasterRecorder and YouTubeLiveManager!
final class BroadcastAudioEngine: NSObject, ObservableObject, AVCaptureAudioDataOutputSampleBufferDelegate {
    @Published var params = AudioDSPParams() {
        didSet {
            paramLock.lock()
            dspParams = params
            paramLock.unlock()
        }
    }
    @Published var activePreset: AudioPreset = .prologueSM58
    @Published var isRunning: Bool = false
    @Published var activeInputName: String = "iPhone Mic"
    @Published var micModeLabel: String = "STANDARD"
    @Published var isLearningNoise: Bool = false

    /// Isolated fast-updating meters (subscribed ONLY by VU bars & Astrolabe — zero ContentView redraw cascade!)
    let meters = AudioMeterState()
    /// Thread-safe instant voice energy for BroadcastDirectorEngine beat detection (no SwiftUI publish overhead!)
    private var reactiveLevelLocked: Float = 0.0
    var reactiveLevel: Float {
        paramLock.lock()
        defer { paramLock.unlock() }
        return reactiveLevelLocked
    }

    /// Called on audioQueue with every mastered 16-bit PCM mono CMSampleBuffer!
    var onProcessedSampleBuffer: ((CMSampleBuffer) -> Void)?

    private let audioQueue = DispatchQueue(label: "com.saticon.audiodsp", qos: .userInteractive)
    private let paramLock = NSLock()
    private var dspParams = AudioDSPParams()

    private var captureSession: AVCaptureSession?
    private var pendingStopWork: DispatchWorkItem?
    private var activeConsumers: Set<String> = []
    private let consumerLock = NSLock()
    private var isEngineActiveForSFX: Bool = false

    // Smoothed USB stereo channel envelopes (prevents per-sample zero-crossing 3 dB buzz!)
    private var usbEnvL: Float = 0.0
    private var usbEnvR: Float = 0.0
    private var wasDenoiserActive: Bool = false
    private var wasLearningNoise: Bool = false
    private var learnSafetyWork: DispatchWorkItem?

    // DSP Filter States (audioQueue-only!)
    private var currentSampleRate: Double = 48000.0
    private var lastFilterParams = AudioDSPParams()
    private var filtersInitialized: Bool = false

    private var hpf1 = BiquadFilter()
    private var hpf2 = BiquadFilter()
    private var mudEQ = BiquadFilter()
    private var presenceEQ = BiquadFilter()
    private var airShelf = BiquadFilter()
    private var hissLPF = BiquadFilter()

    // Handling-thump sub-band detector & dynamic dip filter (90-320 Hz vs vocal formants)
    private var thumpLowBP = BiquadFilter()
    private var thumpMidBP = BiquadFilter()
    private var thumpEnvLow: Double = 0.0
    private var thumpEnvMid: Double = 0.0
    private var thumpDipGain: Double = 1.0

    // Harmonic Air Exciter (4-8 kHz bandpass -> asymmetric saturation -> 7.5 kHz HPF)
    private var exciterBP = BiquadFilter()
    private var exciterOutHP = BiquadFilter()

    // 6.5 kHz Dynamic De-Esser
    private var deEssBP = BiquadFilter()
    private var deEssEnv: Double = 0.0

    // Spectral Denoiser
    private let denoiser = SpectralDenoiser()

    // Downward Expander, Opto Compressor, Safety Limiter & Mute Ramp envelopes
    private var gateEnv: Double = 0.0
    private var gateGain: Double = 1.0
    private var compEnv: Double = 0.0
    private var compGain: Double = 1.0
    private var limGain: Double = 1.0
    private var muteRamp: Double = 1.0

    // Zero-alloc Lip-Sync Delay Ring Buffer (up to 250ms @ 48kHz = 12000 samples)
    private var delayRing = [Float](repeating: 0, count: 16384)
    private var delayWriteIdx: Int = 0

    // Thread-safe FIFO holding decoded VRD-MC3 RCA audio samples for BOTH MIX mode
    private let vrdRingLock = NSLock()
    private var vrdRing = [Float](repeating: 0, count: 16384)
    private var vrdRingRead: Int = 0
    private var vrdRingWrite: Int = 0
    private var vrdScratch = [Float](repeating: 0, count: 4096)

    // Lock-free 4-voice OS SFX broadcast mixer bus (mixed post-voice-DSP & post-mute, pre-limiter!)
    private struct ActiveSFXVoice {
        var samples: [Float]
        var index: Int
        var gain: Float
    }
    private let sfxLock = NSLock()
    private var activeSFXVoices: [ActiveSFXVoice] = []
    private var sfxScratch = [Float](repeating: 0, count: 4096)

    /// Enqueues a 48 kHz mono SFX waveform directly onto the broadcast stream & recording master bus!
    /// Drops immediately when audio engine is idle so stale UI taps NEVER pile up and blast at t=0.0s!
    func enqueueBroadcastSFX(_ samples: [Float], gain: Float) {
        guard !samples.isEmpty, gain > 0.001 else { return }
        consumerLock.lock()
        let active = !activeConsumers.isEmpty && isEngineActiveForSFX
        consumerLock.unlock()
        guard active else { return }

        sfxLock.lock()
        if activeSFXVoices.count >= 4 {
            activeSFXVoices.removeFirst()
        }
        activeSFXVoices.append(ActiveSFXVoice(samples: samples, index: 0, gain: gain))
        sfxLock.unlock()
    }

    // Pre-allocated scratch buffers (zero heap churn on audio thread!)
    private var monoScratch = [Float](repeating: 0, count: 4096)
    private var outInt16Scratch = [Int16](repeating: 0, count: 4096)
    private var pcmFormatDesc: CMAudioFormatDescription?
    private var pcmFormatRate: Double = 0

    // Meter smoothing
    private var lastMeterPublish: CFTimeInterval = 0
    private var meterInMax: Float = 0
    private var meterOutMax: Float = 0
    private var meterGrMax: Float = 0

    override init() {
        super.init()
        dspParams = params
        refreshRouteInfo()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleRouteChange),
            name: AVAudioSession.routeChangeNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAudioInterruption(_:)),
            name: AVAudioSession.interruptionNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleCaptureInterruptionEnded),
            name: .AVCaptureSessionInterruptionEnded,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleCaptureRuntimeError),
            name: .AVCaptureSessionRuntimeError,
            object: nil
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        learnSafetyWork?.cancel()
    }

    // MARK: - Presets & Controls
    func applyPreset(_ preset: AudioPreset) {
        activePreset = preset
        var p = params
        p.bypass = (preset == .rawBypass)
        switch preset {
        case .prologueSM58:
            p.inputGainDb = 3.0
            p.hpfEnabled = true
            p.hpfHz = 95.0
            p.denoiseAmount = 0.55
            p.thumpKiller = 0.65
            p.gateThresholdDb = -48.0
            p.mudCutDb = -3.0
            p.presenceDb = 4.0
            p.airShelfDb = 2.5
            p.hissGuardEnabled = true
            p.exciterMix = 0.22
            p.compAmount = 0.45
            p.deEsserAmount = 0.35
        case .midnightRadio:
            p.inputGainDb = 4.0
            p.hpfEnabled = true
            p.hpfHz = 82.0
            p.denoiseAmount = 0.50
            p.thumpKiller = 0.60
            p.gateThresholdDb = -50.0
            p.mudCutDb = -1.5
            p.presenceDb = 3.0
            p.airShelfDb = 2.0
            p.hissGuardEnabled = true
            p.exciterMix = 0.16
            p.compAmount = 0.62
            p.deEsserAmount = 0.40
        case .callInDesk:
            p.inputGainDb = 6.0
            p.hpfEnabled = true
            p.hpfHz = 135.0
            p.denoiseAmount = 0.72
            p.thumpKiller = 0.80
            p.gateThresholdDb = -44.0
            p.mudCutDb = -4.5
            p.presenceDb = 5.0
            p.airShelfDb = 1.5
            p.hissGuardEnabled = true
            p.exciterMix = 0.12
            p.compAmount = 0.68
            p.deEsserAmount = 0.30
        case .rawBypass:
            break
        }
        params = p
    }

    func toggleMute() {
        params.muted.toggle()
    }

    func learnRoomNoise() {
        // Ensure denoiser is active during room-learn (if user is in RAW bypass, temporarily leave bypass off? No, only learn when not bypassed, or run learn cleanly!)
        acquireConsumer("monitor")
        DispatchQueue.main.async { self.isLearningNoise = true }
        audioQueue.async { [weak self] in
            guard let self = self else { return }
            self.denoiser.triggerRoomLearn(frames: 150) // ~0.8 seconds of room fingerprint!
            self.wasLearningNoise = true
            self.learnSafetyWork?.cancel()
            let safety = DispatchWorkItem { [weak self] in
                guard let self = self else { return }
                if self.wasLearningNoise {
                    self.wasLearningNoise = false
                    self.releaseConsumer("monitor")
                    DispatchQueue.main.async { self.isLearningNoise = false }
                }
            }
            self.learnSafetyWork = safety
            self.audioQueue.asyncAfter(deadline: .now() + 3.0, execute: safety)
        }
    }

    /// Opens Apple's native iOS 17+ Microphone Mode picker (Standard / Voice Isolation on A19 Pro!).
    func openAppleVoiceIsolationPicker() {
        if #available(iOS 17.0, *) {
            AVCaptureDevice.showSystemUserInterface(.microphoneModes)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            self?.refreshRouteInfo()
        }
    }

    var hasActiveConsumers: Bool {
        consumerLock.lock()
        defer { consumerLock.unlock() }
        return !activeConsumers.isEmpty
    }

    // MARK: - Consumer Lifecycle (Recorder / YouTube / AUD Blade Meter)
    func acquireConsumer(_ id: String) {
        consumerLock.lock()
        activeConsumers.insert(id)
        pendingStopWork?.cancel()
        pendingStopWork = nil
        consumerLock.unlock()
        requestPermissionAndStart()
    }

    func releaseConsumer(_ id: String) {
        consumerLock.lock()
        activeConsumers.remove(id)
        let nowEmpty = activeConsumers.isEmpty
        if nowEmpty {
            pendingStopWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self = self else { return }
                // Execute inline on audioQueue and re-check under consumerLock (zero start/stop race!)
                self.stopCaptureOnAudioQueueIfUnused()
            }
            pendingStopWork = work
            // Debounce stop by 1.5s so rapid tab switching past AUD never thrashes AVCaptureSession!
            audioQueue.asyncAfter(deadline: .now() + 1.5, execute: work)
        }
        consumerLock.unlock()
    }

    private func requestPermissionAndStart() {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        switch status {
        case .authorized:
            startCapture()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                if granted { self?.startCapture() }
            }
        default:
            break
        }
    }

    private func startCapture() {
        audioQueue.async { [weak self] in
            guard let self = self else { return }
            self.consumerLock.lock()
            let stillWanted = !self.activeConsumers.isEmpty
            self.consumerLock.unlock()
            guard stillWanted else { return }
            if self.captureSession != nil {
                self.consumerLock.lock()
                self.isEngineActiveForSFX = true
                self.consumerLock.unlock()
                return
            }
            guard let mic = AVCaptureDevice.default(for: .audio) else { return }
            do {
                let avSess = AVAudioSession.sharedInstance()
                if avSess.category != .playAndRecord || avSess.mode != .default {
                    try avSess.setCategory(
                        .playAndRecord,
                        mode: .default,
                        options: [.defaultToSpeaker, .allowBluetoothA2DP, .mixWithOthers]
                    )
                }
                try? avSess.setPreferredSampleRate(48000)
                try? avSess.setPreferredIOBufferDuration(0.0053)
                try avSess.setActive(true)
                let hasExternalOut = avSess.currentRoute.outputs.contains { port in
                    port.portType != .builtInReceiver && port.portType != .builtInSpeaker
                }
                if !hasExternalOut {
                    try? avSess.overrideOutputAudioPort(.speaker)
                }

                // Flush any stale SFX queued while idle so t=0.0s starts completely clean!
                self.sfxLock.lock()
                self.activeSFXVoices.removeAll()
                self.sfxLock.unlock()

                let sess = AVCaptureSession()
                sess.automaticallyConfiguresApplicationAudioSession = false
                let input = try AVCaptureDeviceInput(device: mic)
                let output = AVCaptureAudioDataOutput()
                output.setSampleBufferDelegate(self, queue: self.audioQueue)

                if sess.canAddInput(input) && sess.canAddOutput(output) {
                    sess.addInput(input)
                    sess.addOutput(output)
                    self.captureSession = sess
                    sess.startRunning()
                    self.consumerLock.lock()
                    self.isEngineActiveForSFX = true
                    self.consumerLock.unlock()
                    DispatchQueue.main.async {
                        self.isRunning = true
                        self.refreshRouteInfo()
                    }
                }
            } catch {
                print("[BroadcastAudioEngine] Start failed: \(error)")
            }
        }
    }

    private func stopCaptureOnAudioQueueIfUnused() {
        consumerLock.lock()
        let stillEmpty = activeConsumers.isEmpty
        if stillEmpty {
            isEngineActiveForSFX = false
        }
        consumerLock.unlock()
        guard stillEmpty else { return }

        self.captureSession?.stopRunning()
        self.captureSession = nil
        self.sfxLock.lock()
        self.activeSFXVoices.removeAll()
        self.sfxLock.unlock()
        self.paramLock.lock()
        self.reactiveLevelLocked = 0.0
        self.paramLock.unlock()
        DispatchQueue.main.async {
            self.isRunning = false
            self.meters.inputPeakDb = -60.0
            self.meters.outputPeakDb = -60.0
            self.meters.gainReductionDb = 0.0
            self.meters.reactiveLevel = 0.0
        }
    }

    @objc private func handleAudioInterruption(_ note: Notification) {
        guard let info = note.userInfo,
              let typeVal = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: typeVal) else { return }
        if type == .ended {
            audioQueue.async { [weak self] in
                guard let self = self else { return }
                self.consumerLock.lock()
                let wanted = !self.activeConsumers.isEmpty
                self.consumerLock.unlock()
                guard wanted else { return }
                try? AVAudioSession.sharedInstance().setActive(true)
                if let sess = self.captureSession, !sess.isRunning {
                    sess.startRunning()
                } else if self.captureSession == nil {
                    self.startCapture()
                }
            }
        }
    }

    @objc private func handleCaptureInterruptionEnded() {
        audioQueue.async { [weak self] in
            guard let self = self else { return }
            self.consumerLock.lock()
            let wanted = !self.activeConsumers.isEmpty
            self.consumerLock.unlock()
            if wanted, let sess = self.captureSession, !sess.isRunning {
                try? AVAudioSession.sharedInstance().setActive(true)
                sess.startRunning()
            }
        }
    }

    @objc private func handleCaptureRuntimeError() {
        audioQueue.async { [weak self] in
            guard let self = self else { return }
            self.consumerLock.lock()
            let wanted = !self.activeConsumers.isEmpty
            self.consumerLock.unlock()
            if wanted {
                self.captureSession?.stopRunning()
                self.captureSession = nil
                self.startCapture()
            }
        }
    }

    @objc private func handleRouteChange() {
        refreshRouteInfo()
    }

    func refreshRouteInfo() {
        let session = AVAudioSession.sharedInstance()
        let portName = session.currentRoute.inputs.first?.portName ?? "iPhone Mic"
        var modeStr = "STANDARD"
        if #available(iOS 17.0, *) {
            switch AVCaptureDevice.activeMicrophoneMode {
            case .voiceIsolation: modeStr = "A19 VOICE ISO"
            case .wideSpectrum:   modeStr = "WIDE SPECTRUM"
            default:              modeStr = "STANDARD"
            }
        }
        DispatchQueue.main.async {
            self.activeInputName = portName
            self.micModeLabel = modeStr
        }
    }

    // MARK: - Filter Coefficient Update
    private func updateFiltersIfNeeded(fs: Double, p: AudioDSPParams) {
        let rateChanged = !filtersInitialized || abs(fs - currentSampleRate) >= 1.0
        if !rateChanged &&
            p.hpfHz == lastFilterParams.hpfHz &&
            p.mudCutDb == lastFilterParams.mudCutDb &&
            p.presenceDb == lastFilterParams.presenceDb &&
            p.airShelfDb == lastFilterParams.airShelfDb {
            return
        }
        currentSampleRate = fs
        lastFilterParams = p

        // 4th-order Butterworth HPF (24 dB/oct, maximally flat passband)
        hpf1.setHighPass(fs: fs, fc: Double(p.hpfHz), q: 0.5411961)
        hpf2.setHighPass(fs: fs, fc: Double(p.hpfHz), q: 1.3065630)

        // Exact SM58 Sculpting EQ Curve
        mudEQ.setPeaking(fs: fs, fc: 260.0, q: 1.10, gainDb: Double(p.mudCutDb))
        presenceEQ.setPeaking(fs: fs, fc: 4500.0, q: 0.85, gainDb: Double(p.presenceDb))
        airShelf.setHighShelf(fs: fs, fc: 9000.0, slope: 0.75, gainDb: Double(p.airShelfDb))
        hissLPF.setLowPass(fs: fs, fc: 13500.0, q: 0.7071)

        if rateChanged {
            // Recompute detector, de-esser & harmonic-exciter biquads whenever hardware sample rate changes!
            thumpLowBP.setBandPass(fs: fs, fc: 175.0, q: 1.1)
            thumpMidBP.setBandPass(fs: fs, fc: 1400.0, q: 0.7)
            exciterBP.setBandPass(fs: fs, fc: 5800.0, q: 1.0)
            exciterOutHP.setHighPass(fs: fs, fc: 7600.0, q: 0.7071)
            deEssBP.setBandPass(fs: fs, fc: 6500.0, q: 2.0)
            filtersInitialized = true
        }
    }

    /// Ingests decoded 48 kHz mono Float samples straight from Sony VRD-MC3 UDP:5000 MPEG-2 PS!
    func ingestVRDAudio(samples: UnsafePointer<Float>, count: Int, sampleRate: Double) {
        guard count > 0 else { return }
        paramLock.lock()
        let src = dspParams.inputSource
        paramLock.unlock()

        if src == .iosMic {
            return
        }

        if src == .bothMix {
            // Queue into VRD aux ring buffer to mix smoothly with USB / iRig Pre 2 mic!
            vrdRingLock.lock()
            let mask = vrdRing.count - 1
            for i in 0..<count {
                vrdRing[vrdRingWrite] = samples[i]
                vrdRingWrite = (vrdRingWrite + 1) & mask
                if vrdRingWrite == vrdRingRead {
                    vrdRingRead = (vrdRingRead + 1) & mask
                }
            }
            vrdRingLock.unlock()
            return
        }

        // Pure VRD-MC3 RCA mode: copy samples and process directly through the full SM58 broadcast DSP!
        let copyBuf = Array(UnsafeBufferPointer(start: samples, count: count))
        let fs = sampleRate > 1000 ? sampleRate : 48000.0
        audioQueue.async { [weak self] in
            guard let self = self else { return }
            self.consumerLock.lock()
            let active = !self.activeConsumers.isEmpty
            self.consumerLock.unlock()
            guard active else { return }

            if self.monoScratch.count < copyBuf.count {
                self.monoScratch = [Float](repeating: 0, count: copyBuf.count)
                self.outInt16Scratch = [Int16](repeating: 0, count: copyBuf.count)
            }
            var inPeak: Float = 0
            for i in 0..<copyBuf.count {
                let v = copyBuf[i]
                self.monoScratch[i] = v
                inPeak = max(inPeak, abs(v))
            }
            let nowPts = CMTime(seconds: CACurrentMediaTime(), preferredTimescale: 60000)
            self.runBroadcastDSPAndEmit(
                numFrames: copyBuf.count,
                fs: fs,
                inPeak: inPeak,
                pts: nowPts,
                isVRDDirect: true
            )
        }
    }

    // MARK: - Real-Time Audio Callback (48 kHz iOS / USB-C Mic)
    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        paramLock.lock()
        let src = dspParams.inputSource
        paramLock.unlock()
        // In pure VRD-MC3 RCA mode, skip iPhone/USB mic callback cleanly!
        if src == .vrdRCA { return }

        guard let fmtDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(fmtDesc) else { return }
        let asbd = asbdPtr.pointee
        let fs = asbd.mSampleRate > 1000 ? asbd.mSampleRate : 48000.0
        let channels = max(1, Int(asbd.mChannelsPerFrame))
        let numFrames = CMSampleBufferGetNumSamples(sampleBuffer)
        guard numFrames > 0 else { return }

        if monoScratch.count < numFrames {
            monoScratch = [Float](repeating: 0, count: numFrames)
            outInt16Scratch = [Int16](repeating: 0, count: numFrames)
        }

        // 1. Extract incoming PCM safely via AudioBufferList (handles 16/24/32-bit int & 32-bit float, interleaved & non-interleaved!)
        var blockBufOut: CMBlockBuffer?
        var listSizeNeeded: Int = 0
        CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: &listSizeNeeded,
            bufferListOut: nil,
            bufferListSize: 0,
            blockBufferAllocator: kCFAllocatorDefault,
            blockBufferMemoryAllocator: kCFAllocatorDefault,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: nil
        )
        guard listSizeNeeded > 0 else { return }
        let rawABL = UnsafeMutableRawPointer.allocate(byteCount: listSizeNeeded, alignment: 16)
        defer { rawABL.deallocate() }
        let ablPtr = rawABL.bindMemory(to: AudioBufferList.self, capacity: 1)
        guard CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: ablPtr,
            bufferListSize: listSizeNeeded,
            blockBufferAllocator: kCFAllocatorDefault,
            blockBufferMemoryAllocator: kCFAllocatorDefault,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: &blockBufOut
        ) == noErr else { return }
        defer { _ = blockBufOut }

        let buffers = UnsafeMutableAudioBufferListPointer(ablPtr)
        guard !buffers.isEmpty, let mData0 = buffers[0].mData else { return }

        let isFloat = (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0
        let bits = Int(asbd.mBitsPerChannel)
        let bytesPerSample = max(1, bits / 8)
        let isNonInterleaved = (asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0

        @inline(__always)
        func decodeSample(_ base: UnsafeRawPointer, byteOffset: Int) -> Float {
            if isFloat && bits == 32 {
                return base.loadUnaligned(fromByteOffset: byteOffset, as: Float.self)
            } else if bits == 16 {
                return Float(base.loadUnaligned(fromByteOffset: byteOffset, as: Int16.self)) * (1.0 / 32768.0)
            } else if bits == 32 {
                return Float(base.loadUnaligned(fromByteOffset: byteOffset, as: Int32.self)) * (1.0 / 2147483648.0)
            } else if bits == 24 {
                let b0 = Int32(base.load(fromByteOffset: byteOffset, as: UInt8.self))
                let b1 = Int32(base.load(fromByteOffset: byteOffset + 1, as: UInt8.self))
                let b2 = Int32(base.load(fromByteOffset: byteOffset + 2, as: Int8.self))
                let s24 = (b2 << 16) | (b1 << 8) | b0
                return Float(s24) * (1.0 / 8388608.0)
            }
            return 0
        }

        var inPeak: Float = 0
        let hasStereo = (channels >= 2)
        if !hasStereo {
            let maxFrames = min(numFrames, Int(buffers[0].mDataByteSize) / bytesPerSample)
            for i in 0..<maxFrames {
                let v = decodeSample(mData0, byteOffset: i * bytesPerSample)
                monoScratch[i] = v
                inPeak = max(inPeak, abs(v))
            }
            if maxFrames < numFrames {
                for i in maxFrames..<numFrames { monoScratch[i] = 0 }
            }
        } else if isNonInterleaved && buffers.count >= 2, let mData1 = buffers[1].mData {
            let maxFrames = min(numFrames, min(Int(buffers[0].mDataByteSize), Int(buffers[1].mDataByteSize)) / bytesPerSample)
            var peakL: Float = 0, peakR: Float = 0
            for i in 0..<maxFrames {
                let l = decodeSample(mData0, byteOffset: i * bytesPerSample)
                let r = decodeSample(mData1, byteOffset: i * bytesPerSample)
                peakL = max(peakL, abs(l))
                peakR = max(peakR, abs(r))
            }
            usbEnvL = peakL > usbEnvL ? peakL : (usbEnvL * 0.96 + peakL * 0.04)
            usbEnvR = peakR > usbEnvR ? peakR : (usbEnvR * 0.96 + peakR * 0.04)
            let wL: Float = (usbEnvR < 0.001 && usbEnvL >= 0.002) ? 1.0 : ((usbEnvL < 0.001 && usbEnvR >= 0.002) ? 0.0 : 0.7071)
            let wR: Float = (usbEnvL < 0.001 && usbEnvR >= 0.002) ? 1.0 : ((usbEnvR < 0.001 && usbEnvL >= 0.002) ? 0.0 : 0.7071)
            for i in 0..<maxFrames {
                let v = decodeSample(mData0, byteOffset: i * bytesPerSample) * wL
                      + decodeSample(mData1, byteOffset: i * bytesPerSample) * wR
                monoScratch[i] = v
                inPeak = max(inPeak, abs(v))
            }
            if maxFrames < numFrames {
                for i in maxFrames..<numFrames { monoScratch[i] = 0 }
            }
        } else {
            let frameStride = bytesPerSample * channels
            let maxFrames = min(numFrames, Int(buffers[0].mDataByteSize) / max(1, frameStride))
            var peakL: Float = 0, peakR: Float = 0
            for i in 0..<maxFrames {
                let off = i * frameStride
                let l = decodeSample(mData0, byteOffset: off)
                let r = decodeSample(mData0, byteOffset: off + bytesPerSample)
                peakL = max(peakL, abs(l))
                peakR = max(peakR, abs(r))
            }
            usbEnvL = peakL > usbEnvL ? peakL : (usbEnvL * 0.96 + peakL * 0.04)
            usbEnvR = peakR > usbEnvR ? peakR : (usbEnvR * 0.96 + peakR * 0.04)
            let wL: Float = (usbEnvR < 0.001 && usbEnvL >= 0.002) ? 1.0 : ((usbEnvL < 0.001 && usbEnvR >= 0.002) ? 0.0 : 0.7071)
            let wR: Float = (usbEnvL < 0.001 && usbEnvR >= 0.002) ? 1.0 : ((usbEnvR < 0.001 && usbEnvL >= 0.002) ? 0.0 : 0.7071)
            for i in 0..<maxFrames {
                let off = i * frameStride
                let v = decodeSample(mData0, byteOffset: off) * wL
                      + decodeSample(mData0, byteOffset: off + bytesPerSample) * wR
                monoScratch[i] = v
                inPeak = max(inPeak, abs(v))
            }
            if maxFrames < numFrames {
                for i in maxFrames..<numFrames { monoScratch[i] = 0 }
            }
        }

        runBroadcastDSPAndEmit(
            numFrames: numFrames,
            fs: fs,
            inPeak: inPeak,
            pts: CMSampleBufferGetPresentationTimeStamp(sampleBuffer),
            isVRDDirect: false
        )
    }

    private func runBroadcastDSPAndEmit(
        numFrames: Int,
        fs: Double,
        inPeak: Float,
        pts: CMTime,
        isVRDDirect: Bool
    ) {
        // Snapshot DSP parameters atomically
        paramLock.lock()
        let p = dspParams
        paramLock.unlock()

        updateFiltersIfNeeded(fs: fs, p: p)

        let preampLin = pow(10.0, Double(p.inputGainDb) / 20.0)
        var maxGrDb: Float = 0.0

        // 2. Stage 1: Input Trim + Steep 24 dB/oct Butterworth HPF (MUST run BEFORE denoiser!)
        let wantDenoiser = (!p.bypass && p.denoiseAmount > 0.01) || denoiser.isLearning
        if wantDenoiser && !wasDenoiserActive {
            denoiser.resetState()
        }
        wasDenoiserActive = wantDenoiser

        if !p.bypass {
            for i in 0..<numFrames {
                var x = Double(monoScratch[i]) * preampLin
                if p.hpfEnabled {
                    x = hpf1.process(x)
                    x = hpf2.process(x)
                }
                monoScratch[i] = Float(x)
            }

            // 3. Stage 2: 48 kHz STFT Spectral Room/Hum Denoiser
            if wantDenoiser {
                denoiser.processInPlace(&monoScratch, count: numFrames, strength: p.denoiseAmount)
            }
        } else {
            for i in 0..<numFrames {
                monoScratch[i] = Float(Double(monoScratch[i]) * preampLin)
            }
            // If user tapped LEARN ROOM while in RAW bypass, still learn room fingerprint without altering output!
            if denoiser.isLearning {
                var learnCopy = Array(monoScratch[0..<numFrames])
                denoiser.processInPlace(&learnCopy, count: numFrames, strength: 0.0)
            }
        }

        // Pull VRD-MC3 Aux samples if in BOTH MIX mode
        let mixVRDAux = (!isVRDDirect && p.inputSource == .bothMix && p.vrdAuxMix > 0.005)
        if mixVRDAux {
            if vrdScratch.count < numFrames {
                vrdScratch = [Float](repeating: 0, count: numFrames)
            }
            vrdRingLock.lock()
            let vMask = vrdRing.count - 1
            for i in 0..<numFrames {
                if vrdRingRead != vrdRingWrite {
                    vrdScratch[i] = vrdRing[vrdRingRead]
                    vrdRingRead = (vrdRingRead + 1) & vMask
                } else {
                    vrdScratch[i] = 0
                }
            }
            vrdRingLock.unlock()
        }

        // Pre-mix active 2002 OS SFX voices ONCE per audio buffer (zero per-sample locking!)
        var hasActiveSFX = false
        sfxLock.lock()
        if !activeSFXVoices.isEmpty {
            hasActiveSFX = true
            if sfxScratch.count < numFrames {
                sfxScratch = [Float](repeating: 0, count: numFrames)
            }
            for i in 0..<numFrames { sfxScratch[i] = 0 }
            var vIdx = activeSFXVoices.count - 1
            while vIdx >= 0 {
                let total = activeSFXVoices[vIdx].samples.count
                var pos = activeSFXVoices[vIdx].index
                let g = activeSFXVoices[vIdx].gain
                let nCopy = min(numFrames, max(0, total - pos))
                for i in 0..<nCopy {
                    sfxScratch[i] += activeSFXVoices[vIdx].samples[pos + i] * g
                }
                pos += nCopy
                if pos >= total {
                    activeSFXVoices.remove(at: vIdx)
                } else {
                    activeSFXVoices[vIdx].index = pos
                }
                vIdx -= 1
            }
        }
        sfxLock.unlock()

        // 4. Stages 3-6 (Sample-by-Sample Zero-Latency Broadcast Strip):
        let gateThreshLin = pow(10.0, Double(p.gateThresholdDb) / 20.0)
        let gateActive = (p.gateThresholdDb > -64.0)
        let gateAtt = exp(-1.0 / (0.006 * fs))
        let gateRel = exp(-1.0 / (0.130 * fs))

        let compThreshDb = -14.0 - Double(p.compAmount) * 14.0
        let compRatio = 1.8 + Double(p.compAmount) * 2.4
        let compMakeupLin = pow(10.0, (Double(p.compAmount) * 5.0) / 20.0)
        let compAtt = exp(-1.0 / (0.010 * fs))
        let compRel = exp(-1.0 / (0.115 * fs))
        let limRel  = exp(-1.0 / (0.045 * fs))
        let deEssRel = exp(-1.0 / (0.025 * fs))
        let thumpRel = exp(-1.0 / (0.035 * fs))

        // VRD-MC3 embedded audio is already natively synced with MPEG-2 video (0 ms delay)!
        let effectiveDelayMs: Double = isVRDDirect ? 0.0 : Double(p.syncDelayMs)
        let delaySamples = min(delayRing.count - 2, max(0, Int(round(effectiveDelayMs * 0.001 * fs))))
        let ringMask = delayRing.count - 1
        let muteTarget: Double = p.muted ? 0.0 : 1.0
        let muteStep: Double = 1.0 / (0.010 * fs)
        let vrdGain = Double(p.vrdAuxMix)

        var outPeak: Float = 0
        for i in 0..<numFrames {
            var x = Double(monoScratch[i])

            if !p.bypass {
                if p.thumpKiller > 0.01 {
                    let lowBand = thumpLowBP.process(x)
                    let midBand = thumpMidBP.process(x)
                    let aLow = abs(lowBand), aMid = abs(midBand)
                    thumpEnvLow = aLow > thumpEnvLow ? (0.82 * thumpEnvLow + 0.18 * aLow) : (thumpRel * thumpEnvLow)
                    thumpEnvMid = aMid > thumpEnvMid ? (0.85 * thumpEnvMid + 0.15 * aMid) : (thumpRel * thumpEnvMid)
                    let ratio = thumpEnvLow / (thumpEnvMid + 0.004)
                    let targetDip = (ratio > 2.6) ? max(1.0 - 0.85 * Double(p.thumpKiller), 2.6 / ratio) : 1.0
                    thumpDipGain = 0.90 * thumpDipGain + 0.10 * targetDip
                    x = x - lowBand * (1.0 - thumpDipGain)
                }

                if gateActive {
                    let ax = abs(x)
                    gateEnv = ax > gateEnv ? (gateAtt * gateEnv + (1.0 - gateAtt) * ax) : (gateRel * gateEnv + (1.0 - gateRel) * ax)
                    let targetG: Double
                    if gateEnv < gateThreshLin {
                        let ratioDown = max(0.05, gateEnv / max(1e-6, gateThreshLin))
                        targetG = pow(ratioDown, 1.4)
                    } else {
                        targetG = 1.0
                    }
                    gateGain = 0.96 * gateGain + 0.04 * targetG
                    x *= gateGain
                }

                x = mudEQ.process(x)
                x = presenceEQ.process(x)
                x = airShelf.process(x)
                if p.hissGuardEnabled {
                    x = hissLPF.process(x)
                }

                if p.exciterMix > 0.005 {
                    let bp = exciterBP.process(x)
                    let sat = tanh(bp * 2.6) + 0.18 * (bp * bp)
                    let sheen = exciterOutHP.process(sat)
                    x += sheen * Double(p.exciterMix) * 0.55
                }

                if p.deEsserAmount > 0.01 {
                    let sib = deEssBP.process(x)
                    let asib = abs(sib)
                    deEssEnv = asib > deEssEnv ? (0.80 * deEssEnv + 0.20 * asib) : (deEssRel * deEssEnv)
                    let sibThresh = 0.06
                    if deEssEnv > sibThresh {
                        let excess = min(0.75, (deEssEnv - sibThresh) * 3.5 * Double(p.deEsserAmount))
                        x -= sib * excess
                    }
                }

                if p.compAmount > 0.01 {
                    let ax = abs(x)
                    compEnv = ax > compEnv ? (compAtt * compEnv + (1.0 - compAtt) * ax) : (compRel * compEnv + (1.0 - compRel) * ax)
                    let envDb = 20.0 * log10(max(1e-6, compEnv))
                    let overDb = envDb - compThreshDb
                    let targetGrDb = overDb > 0 ? overDb * (1.0 - 1.0 / compRatio) : 0.0
                    let targetLin = pow(10.0, -targetGrDb / 20.0)
                    compGain = 0.92 * compGain + 0.08 * targetLin
                    x *= compGain * compMakeupLin
                    maxGrDb = max(maxGrDb, Float(targetGrDb))
                }
            }

            // Apply Lip-Sync delay to the USB/iPhone voice channel BEFORE blending already-synced VRD-MC3 RCA aux!
            delayRing[delayWriteIdx] = Float(x)
            let readIdx = (delayWriteIdx - delaySamples) & ringMask
            var mixed = Double(delayRing[readIdx])
            delayWriteIdx = (delayWriteIdx + 1) & ringMask

            if mixVRDAux {
                mixed += Double(vrdScratch[i]) * vrdGain
            }

            // Smooth 10ms click-free live MUTE ramp (only mutes voice/aux, NOT clean UI SFX!)
            if muteRamp < muteTarget {
                muteRamp = min(muteTarget, muteRamp + muteStep)
            } else if muteRamp > muteTarget {
                muteRamp = max(muteTarget, muteRamp - muteStep)
            }
            mixed *= muteRamp

            if hasActiveSFX {
                mixed += Double(sfxScratch[i])
            }

            // Master -1.0 dBFS True-Peak Brick-Wall Safety Limiter (protects final combined bus!)
            if !p.bypass || mixVRDAux || hasActiveSFX {
                let ceiling = 0.891
                let axLim = abs(mixed)
                if axLim * limGain > ceiling {
                    limGain = ceiling / max(1e-6, axLim)
                } else {
                    limGain = min(1.0, limGain + (1.0 - limRel) * (1.0 - limGain))
                }
                mixed *= limGain
            }

            let clamped = Float(max(-0.995, min(0.995, mixed)))
            outPeak = max(outPeak, abs(clamped))
            outInt16Scratch[i] = Int16(max(-32767, min(32767, lrintf(clamped * 32767.0))))
        }

        // Pack processed centered-mono 16-bit PCM into a fresh CMSampleBuffer for Recorder & YouTube!
        if let outSB = makeMonoPCMSampleBuffer(
            samples: &outInt16Scratch,
            count: numFrames,
            sampleRate: fs,
            pts: pts
        ) {
            onProcessedSampleBuffer?(outSB)
        }

        // Auto-release temporary "monitor" consumer the exact moment room-noise learning completes!
        let stillLearning = denoiser.isLearning
        if wasLearningNoise && !stillLearning {
            wasLearningNoise = false
            learnSafetyWork?.cancel()
            learnSafetyWork = nil
            releaseConsumer("monitor")
            DispatchQueue.main.async { self.isLearningNoise = false }
        }

        // Publish smooth ~12 Hz isolated UI meters (zero ContentView redraw cascade!)
        meterInMax = max(meterInMax, inPeak)
        meterOutMax = max(meterOutMax, outPeak)
        meterGrMax = max(meterGrMax, maxGrDb)
        let now = CACurrentMediaTime()
        if now - lastMeterPublish >= 0.082 {
            lastMeterPublish = now
            let inDb  = max(-60.0, 20.0 * log10f(max(1e-4, meterInMax)))
            let outDb = max(-60.0, 20.0 * log10f(max(1e-4, meterOutMax)))
            let grDb  = meterGrMax
            let react = max(0.0, min(1.0, (outDb + 42.0) / 38.0))
            paramLock.lock()
            let smoothedReact = self.reactiveLevelLocked * 0.45 + react * 0.55
            self.reactiveLevelLocked = smoothedReact
            paramLock.unlock()
            meterInMax = 0
            meterOutMax = 0
            meterGrMax = 0
            DispatchQueue.main.async {
                if abs(self.meters.inputPeakDb - inDb) > 0.35 { self.meters.inputPeakDb = inDb }
                if abs(self.meters.outputPeakDb - outDb) > 0.35 { self.meters.outputPeakDb = outDb }
                if abs(self.meters.gainReductionDb - grDb) > 0.25 { self.meters.gainReductionDb = grDb }
                if abs(self.meters.reactiveLevel - smoothedReact) > 0.015 { self.meters.reactiveLevel = smoothedReact }
                if self.isLearningNoise != stillLearning {
                    self.isLearningNoise = stillLearning
                }
            }
        }
    }

    private func makeMonoPCMSampleBuffer(
        samples: inout [Int16],
        count: Int,
        sampleRate: Double,
        pts: CMTime
    ) -> CMSampleBuffer? {
        if pcmFormatDesc == nil || abs(pcmFormatRate - sampleRate) > 1.0 {
            var asbd = AudioStreamBasicDescription(
                mSampleRate: sampleRate,
                mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
                mBytesPerPacket: 2,
                mFramesPerPacket: 1,
                mBytesPerFrame: 2,
                mChannelsPerFrame: 1,
                mBitsPerChannel: 16,
                mReserved: 0
            )
            var desc: CMAudioFormatDescription?
            guard CMAudioFormatDescriptionCreate(
                allocator: kCFAllocatorDefault,
                asbd: &asbd,
                layoutSize: 0,
                layout: nil,
                magicCookieSize: 0,
                magicCookie: nil,
                extensions: nil,
                formatDescriptionOut: &desc
            ) == noErr else { return nil }
            pcmFormatDesc = desc
            pcmFormatRate = sampleRate
        }
        guard let desc = pcmFormatDesc else { return nil }

        let byteCount = count * MemoryLayout<Int16>.size
        var blockBuf: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: byteCount,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: byteCount,
            flags: 0,
            blockBufferOut: &blockBuf
        ) == kCMBlockBufferNoErr, let bb = blockBuf else { return nil }

        let copyStatus = samples.withUnsafeBytes { raw -> OSStatus in
            guard let base = raw.baseAddress else { return -1 }
            return CMBlockBufferReplaceDataBytes(with: base, blockBuffer: bb, offsetIntoDestination: 0, dataLength: byteCount)
        }
        guard copyStatus == kCMBlockBufferNoErr else { return nil }

        var sb: CMSampleBuffer?
        guard CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault,
            dataBuffer: bb,
            formatDescription: desc,
            sampleCount: count,
            presentationTimeStamp: pts,
            packetDescriptions: nil,
            sampleBufferOut: &sb
        ) == noErr else { return nil }
        return sb
    }
}
