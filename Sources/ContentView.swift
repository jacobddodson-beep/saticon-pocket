import Combine
import Foundation
import Metal
import SwiftUI
import UniformTypeIdentifiers

/// Isolated 60 Hz animation state for the old-school corner-stretching CRT static reveal.
/// Subscribed ONLY by `CRTRevealHostView` so animating the reveal NEVER rebuilds the full ContentView tree!
final class TubeRevealAnimator: ObservableObject {
    @Published var progress: Double = 0.0
}

/// Micro-observed leaf view for the 4:3 CRT reveal (zero parent ContentView invalidations at 60 Hz!).
private struct CRTRevealHostView<Content: View>: View {
    @ObservedObject var animator: TubeRevealAnimator
    let hasVideoSignal: Bool
    let isTallyActive: Bool
    @ViewBuilder let content: () -> Content

    var body: some View {
        CRTStaticCornerRevealView(
            revealProgress: CGFloat(animator.progress),
            hasVideoSignal: hasVideoSignal,
            isTallyActive: isTallyActive,
            content: content
        )
    }
}

/// Micro-observed leaf view for the Audio-Reactive Astrolabe (subscribes ONLY to `audio.meters`!).
private struct AudioReactiveAstrolabeHost: View {
    @ObservedObject var meters: AudioMeterState
    let reactiveEnabled: Bool
    let isLive: Bool
    let isRecording: Bool
    let accent: Color
    var vortexIntensity: CGFloat = 0.0

    var body: some View {
        SaticonAstrolabeView(
            isLive: isLive,
            isRecording: isRecording,
            accent: accent,
            audioLevel: reactiveEnabled ? CGFloat(meters.reactiveLevel) : 0,
            vortexIntensity: vortexIntensity
        )
    }
}

/// Micro-observed leaf view for live 20-segment Broadcast VU & GR bars (zero ContentView redraws!).
private struct AudioVUMetersPanel: View {
    @ObservedObject var meters: AudioMeterState

    var body: some View {
        VStack(spacing: 4) {
            BroadcastVUMeterBar(label: "IN",  dbValue: meters.inputPeakDb,  minDb: -60, maxDb: 0)
            BroadcastVUMeterBar(label: "OUT", dbValue: meters.outputPeakDb, minDb: -60, maxDb: 0)
            BroadcastVUMeterBar(label: "GR",  dbValue: meters.gainReductionDb, minDb: 0, maxDb: 18, isGainReduction: true)
        }
        .padding(7)
        .background(CyberTheme.voidBg.opacity(0.55))
        .overlay(Rectangle().stroke(CyberTheme.copperDim, lineWidth: 0.75))
    }
}

/// Master App State bridging UDP MPEG-2 Ingest -> Metal + CoreML A19 Pro 59.94p Engine ->
/// Uncluttered Zoomable Viewfinder + Standalone/Simultaneous Recorder + YouTube RTMP.
final class SaticonStudioModel: ObservableObject {
    let engine = MetalSaticonEngine()
    let previewCoordinator: MetalPreviewCoordinator
    var receiver = MPEG2UDPReceiver()
    var hardware = VRDHardwareController()
    var recorder = MasterRecorder()
    var youtube  = YouTubeLiveManager()
    var browser  = InUniverseBrowserModel()
    var audio    = BroadcastAudioEngine()
    var director = BroadcastDirectorEngine()
    var sfx      = SaticonSFXEngine()
    private var cancellables = Set<AnyCancellable>()

    @Published var uniforms = SaticonUniforms() {
        didSet { syncRenderSnapshot() }
    }
    @Published var spanRateMode: SpanRateMode = .auto60p {
        didSet { syncRenderSnapshot() }
    }
    @Published var spanComputeTarget: SpanComputeTarget = .ane {
        didSet { engine?.spanEngine.setComputeTarget(spanComputeTarget) }
    }
    @Published var broadcastMode: OSBroadcastMode = .tubeOnly {
        didSet {
            browser.setLiveCapture(enabled: broadcastMode.isOnAir, engine: engine)
            if !broadcastMode.isOnAir { previewProgramOutput = false }
            syncRenderSnapshot()
        }
    }
    /// When false (default), local viewfinder stays full-size 4:3 Saticon even while broadcasting TUBE+WEB!
    /// Tap PGM to peek at the exact 1920x1080 composited YouTube program output.
    @Published var previewProgramOutput: Bool = false {
        didSet { syncRenderSnapshot() }
    }
    @Published var osCrtScanlines: Float = 0.35 {
        didSet { syncRenderSnapshot() }
    }
    @Published var activePreset: String = "gold"
    @Published var pillarbox16x9: Bool = false {
        didSet {
            uniforms.outWidth = pillarbox16x9 ? 1920 : 1440
            syncRenderSnapshot()
        }
    }
    @Published var recordCodec: RecordCodec = .hevc10
    @Published var loadedLutName: String = "None"
    @Published var youtubeVideoID: String = ""
    @Published var showGuides: Bool = false

    // Pre-Stream Zero-Box Conservatory & Old-School Corner-Stretch CRT Static Entrance!
    @Published var hideFeedUntilLive: Bool = true
    @Published var manualFeedOpen: Bool = false
    @Published var isFeedRevealed: Bool = false
    let revealAnimator = TubeRevealAnimator()
    private var revealTimer: Timer?
    private var revealAnimToken: Int = 0

    // Live output render & A19 Pro telemetry (updated 1 Hz)
    @Published var renderFps: Double = 0.0
    @Published var aneMs: Double = 0.0
    @Published var aneComputeLabel: String = "ANE"
    @Published var aneModeSummary: String = "ANE READY"
    @Published var droppedFrames: Int = 0

    // Atomic thread-safe snapshot read by `renderQueue` (eliminates torn 132-byte SaticonUniforms reads!)
    private struct RenderStateSnapshot {
        var uniforms = SaticonUniforms()
        var spanRateMode: SpanRateMode = .auto60p
        var broadcastMode: OSBroadcastMode = .tubeOnly
        var previewProgramOutput: Bool = false
        var osCrtScanlines: Float = 0.35
        var isRecording: Bool = false
        var isStreaming: Bool = false
        var tubeReveal: Float = 0.0
    }
    private let stateLock = NSLock()
    private var renderState = RenderStateSnapshot()

    private func syncRenderSnapshot() {
        let u = uniforms
        let mode = spanRateMode
        let bMode = broadcastMode
        let showPgm = previewProgramOutput
        let scan = osCrtScanlines
        let rec = recorder.isRecording
        let live = youtube.isStreaming
        let rev = Float(revealAnimator.progress)
        stateLock.lock()
        renderState.uniforms = u
        renderState.spanRateMode = mode
        renderState.broadcastMode = bMode
        renderState.previewProgramOutput = showPgm
        renderState.osCrtScanlines = scan
        renderState.isRecording = rec
        renderState.isStreaming = live
        renderState.tubeReveal = rev
        stateLock.unlock()
    }

    // Decoupled 1-slot "latest frame wins" double-buffer (prevents UDP FIFO lag & slow motion forever!)
    private let renderQueue = DispatchQueue(label: "com.saticon.metalrender", qos: .userInteractive)
    private let frameLock = NSLock()
    private var hasPendingFrame: Bool = false
    private var isRendering: Bool = false
    private var pendingY  = [UInt8](repeating: 16,  count: 720 * 480)
    private var pendingCb = [UInt8](repeating: 128, count: 360 * 240)
    private var pendingCr = [UInt8](repeating: 128, count: 360 * 240)
    private var renderY   = [UInt8](repeating: 16,  count: 720 * 480)
    private var renderCb  = [UInt8](repeating: 128, count: 360 * 240)
    private var renderCr  = [UInt8](repeating: 128, count: 360 * 240)
    private var renderFieldCounter: Int = 0
    private var renderFpsStart: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()
    private var pendingDropCount: Int = 0

    // Live VRD-MC3 Hardware Silicon mirror sliders
    @Published var saaBrightness: Double = 0x80
    @Published var saaContrast: Double   = 0x40
    @Published var saaSaturation: Double = 0x40
    @Published var saaHue: Double        = 0x00
    @Published var saaManualPGA: Bool    = false
    @Published var saaPGAGain: Double    = 0x90
    @Published var saaTVPLL: Bool        = true

    var liveFps: Double {
        guard receiver.isReceivingLive || receiver.demoMode else { return 0.0 }
        return renderFps > 0.1 ? renderFps : receiver.fps
    }

    var isLiveOrRec: Bool {
        recorder.isRecording || youtube.isStreaming
    }

    var opticalModeTag: String {
        if uniforms.bypass != 0 { return "[RAW]" }
        if uniforms.spanEnabled == 0 || uniforms.spanBlend <= 0.001 { return "[CCU]" }
        return "[ANE]"
    }

    var opticalModeColor: Color {
        if uniforms.bypass != 0 { return CyberTheme.copper }
        if uniforms.spanEnabled == 0 || uniforms.spanBlend <= 0.001 { return CyberTheme.jade }
        return CyberTheme.mint
    }

    /// Instant 3-way A/B switch: RAW Tube -> Metal CCU (0% AI, 59.94p) -> Async Neural SPAN (59.94p)!
    func cycleOpticalMode() {
        if uniforms.bypass != 0 {
            uniforms.bypass = 0
            uniforms.spanEnabled = 0
        } else if uniforms.spanEnabled == 0 {
            uniforms.bypass = 0
            uniforms.spanEnabled = 1
        } else {
            uniforms.bypass = 1
            uniforms.spanEnabled = 0
        }
    }

    var activeOutputWidth: Int {
        (broadcastMode.isOnAir || youtube.isStreaming) ? 1920 : Int(uniforms.outWidth)
    }

    deinit {
        revealTimer?.invalidate()
        receiver.stop()
    }

    init() {
        let dev = engine?.device ?? MTLCreateSystemDefaultDevice()!
        self.previewCoordinator = MetalPreviewCoordinator(device: dev)
        previewCoordinator.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        receiver.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        hardware.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        recorder.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        youtube.objectWillChange.sink  { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        // Subscribe to $isRecording / $isStreaming directly (emits the NEW value, unlike willSet objectWillChange!)
        // Ensures renderState Mode 4 (1920x1080 YouTube conservatory) & REC tally update immediately, and
        // auto-releases audio consumers if recorder or RTMP self-stops on error/background/drop!
        recorder.$isRecording.sink { [weak self] newRec in
            guard let self = self else { return }
            self.stateLock.lock()
            self.renderState.isRecording = newRec
            self.stateLock.unlock()
        }.store(in: &cancellables)
        recorder.$isRecording.dropFirst().sink { [weak self] newRec in
            if !newRec { self?.audio.releaseConsumer("rec") }
        }.store(in: &cancellables)

        youtube.$isStreaming.sink { [weak self] newLive in
            guard let self = self else { return }
            self.stateLock.lock()
            self.renderState.isStreaming = newLive
            self.stateLock.unlock()
        }.store(in: &cancellables)
        youtube.$isStreaming.dropFirst().sink { [weak self] newLive in
            if !newLive { self?.audio.releaseConsumer("stream") }
        }.store(in: &cancellables)

        receiver.$isReceivingLive.dropFirst().sink { [weak self] live in
            guard let self = self else { return }
            if !live && !self.receiver.demoMode {
                self.renderFps = 0.0
            }
        }.store(in: &cancellables)

        browser.objectWillChange.sink  { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        audio.objectWillChange.sink    { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        director.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        sfx.objectWillChange.sink      { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        director.metalEngine = engine
        director.currentVoiceEnergy = { [weak self] in self?.audio.reactiveLevel ?? 0 }
        director.onCardPresented = { [weak self] in self?.sfx.play(.directorCue) }
        director.onAuthDenied = { [weak self] in self?.audio.releaseConsumer("director") }
        browser.onTabAdded = { [weak self] in self?.sfx.play(.subBladeOpen) }
        browser.onTabClosed = { [weak self] in self?.sfx.play(.blackHoleCollapse) }
        youtube.onMicAudioToggleWhileStreaming = { [weak self] enabled in
            guard let self = self, self.youtube.isStreaming else { return }
            if enabled {
                self.audio.acquireConsumer("stream")
            } else {
                self.audio.releaseConsumer("stream")
            }
        }
        sfx.onBroadcastSFX = { [weak self] samples, gain in
            self?.audio.enqueueBroadcastSFX(samples, gain: gain)
        }
        sfx.isMicActive = { [weak self] in
            guard let self = self else { return false }
            return self.audio.hasActiveConsumers || self.audio.isRunning || self.youtube.isStreaming || self.recorder.isRecording
        }
        audio.onProcessedSampleBuffer = { [weak self] sb in
            guard let self = self else { return }
            self.recorder.appendAudio(sampleBuffer: sb)
            self.youtube.appendAudio(sampleBuffer: sb)
            if self.director.isListeningThreadSafe {
                self.director.appendAudioSampleBuffer(sb)
            }
        }
        receiver.onVRDAudioPCM = { [weak self] samples, count, sr, _ in
            self?.audio.ingestVRDAudio(samples: samples, count: count, sampleRate: sr)
        }
        syncRenderSnapshot()
        wirePipeline()
        receiver.start(port: 5000)
    }

    private func wirePipeline() {
        receiver.onYUVFrame = { [weak self] y, ys, cb, cbs, cr, crs in
            guard let self = self else { return }
            self.frameLock.lock()
            if self.hasPendingFrame {
                self.pendingDropCount += 1
            }
            Self.copyPlane(src: y,  srcStride: ys,  dst: &self.pendingY,  width: 720, height: 480)
            Self.copyPlane(src: cb, srcStride: cbs, dst: &self.pendingCb, width: 360, height: 240)
            Self.copyPlane(src: cr, srcStride: crs, dst: &self.pendingCr, width: 360, height: 240)
            self.hasPendingFrame = true
            let shouldStart = !self.isRendering
            if shouldStart {
                self.isRendering = true
            }
            self.frameLock.unlock()

            if shouldStart {
                self.renderQueue.async { [weak self] in
                    self?.drainRenderLoop()
                }
            }
        }
    }

    private static func copyPlane(src: UnsafeRawPointer, srcStride: Int, dst: inout [UInt8], width: Int, height: Int) {
        dst.withUnsafeMutableBytes { dstBuf in
            guard let dstBase = dstBuf.baseAddress else { return }
            if srcStride == width {
                memcpy(dstBase, src, width * height)
            } else {
                for row in 0..<height {
                    memcpy(dstBase.advanced(by: row * width), src.advanced(by: row * srcStride), width)
                }
            }
        }
    }

    private func drainRenderLoop() {
        guard let eng = self.engine else {
            frameLock.lock()
            isRendering = false
            frameLock.unlock()
            return
        }

        while true {
            frameLock.lock()
            guard hasPendingFrame else {
                isRendering = false
                frameLock.unlock()
                return
            }
            swap(&pendingY, &renderY)
            swap(&pendingCb, &renderCb)
            swap(&pendingCr, &renderCr)
            hasPendingFrame = false
            frameLock.unlock()

            stateLock.lock()
            let snap = renderState
            stateLock.unlock()

            var u = snap.uniforms
            let mode = snap.spanRateMode
            var comp = OSCompositorUniforms()
            // While live on YouTube, ALWAYS keep a locked 1920x1080 conservatory canvas (mode 4 when PRIVATE)
            // so viewers get the pre-stream zero-box -> corner-stretch CRT static reveal AND seamless mid-stream
            // switching between PRIVATE <-> TUBE+WEB <-> WEB+PIP <-> SPLIT with zero resolution jumps!
            if snap.broadcastMode.isOnAir {
                comp.mode = Int32(snap.broadcastMode.rawValue)
            } else if snap.isStreaming {
                comp.mode = 4
            } else {
                comp.mode = 0
            }
            // If a standalone 1440x1080 offline recording is active, never jump resolution to 1920 mid-clip!
            if !snap.isStreaming, let locked = recorder.activeLockedSize {
                if locked.width == 1440 {
                    comp.mode = 0
                    u.outWidth = 1440
                } else if locked.width == 1920 {
                    u.outWidth = 1920
                    if comp.mode == 0 {
                        // Preserve 1920x1080 width cleanly during 16:9 recording
                        u.outWidth = 1920
                    }
                }
            }
            comp.crtScanlines = snap.osCrtScanlines
            comp.isRecording = snap.isRecording ? 1 : 0
            comp.tubeReveal = snap.tubeReveal

            let outFrames: [MetalSaticonEngine.FieldOutput] = renderY.withUnsafeBytes { yp in
                renderCb.withUnsafeBytes { cbp in
                    renderCr.withUnsafeBytes { crp in
                        eng.processInterlacedFrame(
                            yData: yp.baseAddress!, yStride: 720,
                            cbData: cbp.baseAddress!, cbStride: 360,
                            crData: crp.baseAddress!, crStride: 360,
                            uniforms: u,
                            spanRateMode: mode,
                            compositor: comp
                        )
                    }
                }
            }

            let showPgm = snap.previewProgramOutput && (comp.mode != 0)
            for (fieldIdx, field) in outFrames.enumerated() {
                self.previewCoordinator.submit(showPgm ? field.program : field.localTube)
                self.recorder.append(pixelBuffer: field.program, fieldOffset: fieldIdx)
                self.youtube.append(pixelBuffer: field.program, fieldOffset: fieldIdx)
            }

            renderFieldCounter += outFrames.count
            let now = CFAbsoluteTimeGetCurrent()
            if now - renderFpsStart >= 1.0 {
                let measured = Double(renderFieldCounter) / (now - renderFpsStart)
                renderFieldCounter = 0
                renderFpsStart = now

                frameLock.lock()
                let drops = pendingDropCount
                pendingDropCount = 0
                frameLock.unlock()

                let spanStats = eng.spanEngine.snapshotStats()
                let ms = spanStats.avgInferenceMs
                let hz = eng.asyncNeuralHz
                let label = spanStats.computeLabel
                let summary: String
                if !spanStats.isReady {
                    summary = "LANCZOS ONLY"
                } else if u.spanEnabled == 0 || u.bypass != 0 {
                    summary = "\(label) IDLE"
                } else if mode == .auto60p && ms > 0.01 {
                    summary = String(format: "%@ %.1fms • ASYNC %.0fHz", label, ms, hz)
                } else if ms > 0.01 {
                    summary = String(format: "%@ %.1fms • %@", label, ms, mode == .force60p ? "FORCE 60P" : "SYNC 30P")
                } else {
                    summary = "\(label) READY"
                }

                DispatchQueue.main.async {
                    self.renderFps = measured
                    self.aneMs = ms
                    self.aneComputeLabel = label
                    self.aneModeSummary = summary
                    self.droppedFrames = drops
                }
            }
        }
    }

    func toggleRecording() {
        if recorder.isRecording {
            sfx.play(.recStop)
            recorder.stopRecording()
            audio.releaseConsumer("rec")
            syncRenderSnapshot()
            if !youtube.isStreaming && hideFeedUntilLive && !manualFeedOpen {
                animateTubeReveal(toOpen: false, preDelay: 0.0, playBell: false)
            }
        } else {
            // Acquire audio consumer FIRST so AVAudioSession upgrades to .playAndRecord before SFX plays!
            if recorder.includeMicAudio {
                audio.acquireConsumer("rec")
            }
            recorder.startRecording(
                width: activeOutputWidth,
                height: Int(uniforms.outHeight),
                codec: recordCodec
            )
            syncRenderSnapshot()
            sfx.play(.recStart)
            if !isFeedRevealed {
                animateTubeReveal(toOpen: true, preDelay: 0.18, playBell: false)
            }
        }
    }

    func toggleStreaming(openCastDrawerIfEmpty: () -> Void) {
        if youtube.isStreaming {
            sfx.play(.recStop)
            youtube.stopStream()
            audio.releaseConsumer("stream")
            if recorder.autoRecordWithStream && recorder.isRecording {
                recorder.stopRecording()
                audio.releaseConsumer("rec")
            }
            syncRenderSnapshot()
            if !recorder.isRecording && hideFeedUntilLive && !manualFeedOpen {
                animateTubeReveal(toOpen: false, preDelay: 0.0, playBell: false)
            }
        } else if youtube.streamKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            openCastDrawerIfEmpty()
        } else {
            // Acquire mic consumer FIRST so AVAudioSession never races or downgrades to .playback!
            if youtube.includeMicAudio {
                audio.acquireConsumer("stream")
            }
            // Start stream with ZERO feed box so viewers see pure botanical conservatory first,
            // then erupt out of the top-left corner as old-school CRT static into live Saticon!
            revealTimer?.invalidate()
            revealTimer = nil
            revealAnimator.progress = 0.0
            isFeedRevealed = false
            // Always stream on locked 1920x1080 botanical conservatory canvas so PRIVATE <-> TUBE+WEB never jumps resolution!
            youtube.startStream(
                width: 1920,
                height: Int(uniforms.outHeight)
            )
            if recorder.autoRecordWithStream && !recorder.isRecording {
                if recorder.includeMicAudio {
                    audio.acquireConsumer("rec")
                }
                recorder.startRecording(
                    width: 1920,
                    height: Int(uniforms.outHeight),
                    codec: recordCodec
                )
            }
            syncRenderSnapshot()
            // Latch streaming + reveal=0 immediately under stateLock so not even frame 0 slips out at 1440x1080!
            stateLock.lock()
            renderState.isStreaming = true
            renderState.tubeReveal = 0.0
            stateLock.unlock()
            sfx.play(.recStart)
            animateTubeReveal(toOpen: true, preDelay: 0.45, playBell: true)
        }
    }

    /// Smoothly animates the 4:3 feed window out of / back into the top-left corner as animated CRT static.
    /// Drives BOTH SwiftUI `CRTRevealHostView` AND Metal `pass5_os_compositor` simultaneously with ZERO ContentView redraw churn!
    func animateTubeReveal(toOpen: Bool, preDelay: Double = 0.0, playBell: Bool = true) {
        revealAnimToken += 1
        let token = revealAnimToken
        revealTimer?.invalidate()
        revealTimer = nil

        let target: Double = toOpen ? 1.0 : 0.0
        if isFeedRevealed != toOpen {
            isFeedRevealed = toOpen
        }
        if abs(revealAnimator.progress - target) < 0.005 && preDelay <= 0.001 {
            revealAnimator.progress = target
            syncRenderSnapshot()
            return
        }

        let startRamp: () -> Void = { [weak self] in
            guard let self = self, self.revealAnimToken == token else { return }
            if playBell {
                self.sfx.play(toOpen ? .blackHoleExpand : .blackHoleCollapse)
            }
            let startVal = self.revealAnimator.progress
            let duration = toOpen ? 1.05 : 0.42
            let startTime = CFAbsoluteTimeGetCurrent()
            self.revealTimer?.invalidate()
            self.revealTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] t in
                guard let self = self, self.revealAnimToken == token else {
                    t.invalidate()
                    return
                }
                let elapsed = CFAbsoluteTimeGetCurrent() - startTime
                let u = min(1.0, max(0.0, elapsed / duration))
                let nextVal = startVal + (target - startVal) * u
                self.revealAnimator.progress = nextVal
                self.stateLock.lock()
                self.renderState.tubeReveal = Float(nextVal)
                self.stateLock.unlock()
                if u >= 1.0 {
                    self.revealAnimator.progress = target
                    self.stateLock.lock()
                    self.renderState.tubeReveal = Float(target)
                    self.stateLock.unlock()
                    t.invalidate()
                    self.revealTimer = nil
                }
            }
        }

        if preDelay > 0.005 {
            DispatchQueue.main.asyncAfter(deadline: .now() + preDelay, execute: startRamp)
        } else {
            startRamp()
        }
    }

    func toggleManualFeed() {
        if isFeedRevealed {
            manualFeedOpen = false
            animateTubeReveal(toOpen: false, preDelay: 0.0, playBell: true)
        } else {
            manualFeedOpen = true
            animateTubeReveal(toOpen: true, preDelay: 0.0, playBell: true)
        }
    }

    func replayFeedCornerIntro() {
        revealAnimToken += 1
        revealTimer?.invalidate()
        revealTimer = nil
        manualFeedOpen = true
        revealAnimator.progress = 0.0
        isFeedRevealed = true
        syncRenderSnapshot()
        animateTubeReveal(toOpen: true, preDelay: 0.36, playBell: true)
    }

    func toggleDirectorListening() {
        if director.isListening {
            director.stopListening()
            audio.releaseConsumer("director")
        } else {
            audio.acquireConsumer("director")
            director.startListening()
        }
    }

    func toggleDemo() {
        let next = !receiver.demoMode
        receiver.setDemoMode(next)
        if next {
            manualFeedOpen = true
            if !isFeedRevealed {
                animateTubeReveal(toOpen: true, preDelay: 0.0, playBell: true)
            }
        } else if !receiver.isReceivingLive {
            renderFps = 0.0
            previewCoordinator.clear()
            if !isLiveOrRec {
                manualFeedOpen = false
                animateTubeReveal(toOpen: false, preDelay: 0.0, playBell: false)
            }
        }
    }

    func applyGoldMaster() {
        var u = SaticonUniforms()
        u.outWidth = pillarbox16x9 ? 1920 : 1440
        uniforms = u
        activePreset = "gold"
        engine?.clearLUT()
        loadedLutName = "None"
        saaBrightness = 0x80; saaContrast = 0x40; saaSaturation = 0x40; saaHue = 0x00
        saaManualPGA = false; saaPGAGain = 0x90; saaTVPLL = true
        hardware.applyGoldMasterSilicon()
    }

    func applySpanPreset(_ preset: String) {
        activePreset = preset
        uniforms.bypass = 0
        switch preset {
        case "bypass":
            uniforms.spanEnabled = 0
        case "panel2":
            uniforms.spanEnabled = 1
            uniforms.spanBlend = 0.65
            uniforms.realGrain = 1.20
            uniforms.microGrain = 0.45
        case "panel3":
            uniforms.spanEnabled = 1
            uniforms.spanBlend = 0.65
            uniforms.realGrain = 1.20
            uniforms.microGrain = 0.65
        case "panel4":
            uniforms.spanEnabled = 1
            uniforms.spanBlend = 0.68
            uniforms.realGrain = 1.20
            uniforms.microGrain = 0.55
            uniforms.ikegamiMatrix = 0.50
            uniforms.wbTint = 0.16
        default:
            break
        }
    }

    func killSaticonGreenCast() {
        uniforms.wbTint = 0.28
    }

    func resetColorGrade() {
        uniforms.wbTemp = 0.0
        uniforms.wbTint = 0.0
        uniforms.gradeExp = 0.0
        uniforms.gradeBlacks = 0.0
        uniforms.gradeContrast = 1.0
        uniforms.gradeSat = 1.0
        uniforms.lutStrength = 0.0
    }

    func importCubeLUT(url: URL) {
        guard let eng = engine else { return }
        do {
            loadedLutName = try eng.loadCubeLUT(url: url)
            uniforms.lutStrength = 1.0
        } catch {
            loadedLutName = "LUT Err: \(error.localizedDescription)"
        }
    }
}

// ============================================================================
// SATICON // 83 — 2002 Tokyo Viridian-Botanical Optical OS Main View
// ============================================================================
struct ContentView: View {
    @StateObject private var studio = SaticonStudioModel()
    @Namespace private var opticalSpace

    @State private var spineMode: SpineMode = .live
    @State private var openModule: RigModule? = nil
    @State private var liveTab: LiveDeskTab = .tube
    @State private var camSubOpen: Bool = false
    @State private var landscapeBladeRatio: CGFloat = 0.46  // Generous big tab workspace! Cycles 0.46 <-> 0.58 <-> 0.80
    @State private var portraitFeedRatio: CGFloat = 0.36    // Almost edge-to-edge 4:3! Draggable 0.22..0.44
    @State private var dragStartPortraitRatio: CGFloat? = nil
    @State private var isDraggingSplit: Bool = false
    @State private var rotationSweepPhase: CGFloat = -1.0
    @State private var lastIsLandscape: Bool? = nil
    @State private var showFieldGuide: Bool = false
    @State private var activeFieldNote: FieldNote = SaticonFieldGuide.overview
    @State private var zoomScale: CGFloat = 1.0
    @State private var isFullScreen: Bool = false
    @State private var showFullScreenControls: Bool = true
    @State private var showAdvancedComb: Bool = false
    @State private var showChatSubpanel: Bool = false
    @State private var showLutPicker: Bool = false
    @State private var showGeminiKeyField: Bool = false

    // Black-Hole Astrolabe Portal Tab Transition Physics!
    @State private var portalScaleX: CGFloat = 1.0
    @State private var portalScaleY: CGFloat = 1.0
    @State private var portalTwist: Double = 0.0
    @State private var portalOpacity: Double = 1.0
    @State private var vortexBoost: CGFloat = 0.0
    @State private var portalToken: Int = 0

    private var feedAspect: CGFloat {
        (studio.pillarbox16x9 || (studio.broadcastMode.isOnAir && studio.previewProgramOutput))
            ? (16.0 / 9.0)
            : (4.0 / 3.0)
    }

    /// True whenever a wide content/browsing blade (DIR, NET, CHAT, LOG, or RIG->NET) is currently open.
    private var isContentBladeOpen: Bool {
        if spineMode == .live {
            return liveTab == .dir || liveTab == .net || liveTab == .chat || liveTab == .log
        }
        return openModule == .net
    }

    private var hasAnyBladeOpen: Bool {
        if spineMode == .live {
            if liveTab == .cam { return openModule != nil }
            return liveTab != .tube
        }
        return openModule != nil
    }

    var body: some View {
        GeometryReader { geo in
            let isLandscape = geo.size.width > geo.size.height

            ZStack {
                if isFullScreen {
                    fullScreenMonitorLayout(size: geo.size)
                } else {
                    BotanicalAtmosphereView(isLive: studio.previewCoordinator.hasFrame)

                    Group {
                        if isLandscape {
                            landscapeOpticalLayout(size: geo.size, trailingSafe: geo.safeAreaInsets.trailing)
                                .transition(.opacity.combined(with: .scale(scale: 0.985)))
                        } else {
                            portraitOpticalLayout(size: geo.size)
                                .transition(.opacity.combined(with: .scale(scale: 0.985)))
                        }
                    }
                    .animation(.spring(response: 0.42, dampingFraction: 0.86), value: isLandscape)

                    // Seamless 2002 diagonal celadon optical prism sweep on screen rotation!
                    if rotationSweepPhase > -0.9 && rotationSweepPhase < 1.9 {
                        LinearGradient(
                            colors: [.clear, CyberTheme.celadon.opacity(0.22), CyberTheme.pearl.opacity(0.18), .clear],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                        .frame(width: max(geo.size.width, geo.size.height) * 0.45)
                        .rotationEffect(.degrees(18))
                        .offset(x: (rotationSweepPhase - 0.5) * max(geo.size.width, geo.size.height) * 1.4)
                        .allowsHitTesting(false)
                    }
                }
            }
            .statusBarHidden(isLandscape || isFullScreen)
            .onChange(of: isLandscape) { _, nowLandscape in
                if lastIsLandscape != nil && lastIsLandscape != nowLandscape {
                    studio.sfx.play(.rotatePrism)
                    rotationSweepPhase = -0.8
                    withAnimation(.easeInOut(duration: 0.48)) {
                        rotationSweepPhase = 1.85
                    }
                }
                lastIsLandscape = nowLandscape
            }
            .onAppear {
                lastIsLandscape = isLandscape
                studio.director.onTransitionPresentCard = { commitVisual in
                    let isDirVisible = (self.spineMode == .live && self.liveTab == .dir && !self.showFieldGuide)
                    if isDirVisible {
                        self.performBlackHoleTabSwitch(expandSFX: .directorCue, holdAtSingularity: 0.16) {
                            commitVisual()
                        }
                    } else {
                        commitVisual()
                        if self.studio.director.isListening {
                            self.studio.sfx.play(.directorCue, gainScale: 0.72)
                        }
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
        .onChange(of: studio.youtube.isStreaming) { _, streaming in
            // Auto-transition into LIVE OS mode when going live so camera knobs stay privately tucked under ◇ CAM!
            if streaming {
                withAnimation(.spring(response: 0.30, dampingFraction: 0.85)) {
                    spineMode = .live
                    liveTab = .tube
                    camSubOpen = false
                    openModule = nil
                }
            }
        }
        .onChange(of: spineMode) { _, _ in
            syncFeedVisibilityForCurrentMode()
        }
        .onChange(of: studio.previewCoordinator.hasFrame) { _, _ in
            syncFeedVisibilityForCurrentMode()
        }
        .onChange(of: studio.hideFeedUntilLive) { _, _ in
            syncFeedVisibilityForCurrentMode()
        }
        .fileImporter(isPresented: $showLutPicker, allowedContentTypes: [.data, .plainText]) { res in
            if case .success(let url) = res {
                studio.importCubeLUT(url: url)
            }
        }
    }

    // ========================================================================
    // FULL-SCREEN CINEMA MODE (Pure Black OLED + Max-Size Uncluttered 4:3 Feed!)
    // ========================================================================
    private func fullScreenMonitorLayout(size: CGSize) -> some View {
        ZStack {
            Color.black.ignoresSafeArea()

            unclutteredViewfinder(isLandscape: size.width > size.height)
                .aspectRatio(feedAspect, contentMode: .fit)
                .frame(maxWidth: size.width, maxHeight: size.height)
                .simultaneousGesture(
                    TapGesture(count: 1).onEnded {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            showFullScreenControls.toggle()
                        }
                    }
                )

            if showFullScreenControls {
                VStack {
                    HStack(spacing: 10) {
                        Button(action: {
                            withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
                                isFullScreen = false
                            }
                        }) {
                            HStack(spacing: 5) {
                                Image(systemName: "arrow.down.right.and.arrow.up.left")
                                    .font(.system(size: 10, weight: .bold))
                                Text("EXIT FULL")
                                    .font(.system(size: 9.5, weight: .heavy, design: .monospaced))
                            }
                            .foregroundColor(CyberTheme.celadon)
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(CyberTheme.voidBg.opacity(0.75))
                            .overlay(Rectangle().stroke(CyberTheme.copperDim, lineWidth: 0.9))
                        }

                        if zoomScale > 1.05 {
                            Button(action: {
                                withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) { zoomScale = 1.0 }
                            }) {
                                Text(String(format: "%.1f× ↺", zoomScale))
                                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                                    .foregroundColor(CyberTheme.copperGlow)
                                    .padding(.horizontal, 8).padding(.vertical, 6)
                                    .background(CyberTheme.voidBg.opacity(0.75))
                                    .overlay(Rectangle().stroke(CyberTheme.copperDim, lineWidth: 0.8))
                            }
                        }

                        Spacer()

                        Button(action: { studio.toggleRecording() }) {
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(CyberTheme.tally)
                                    .frame(width: 8, height: 8)
                                Text(studio.recorder.isRecording ? formatTime(studio.recorder.elapsedSeconds) : "REC")
                                    .font(.system(size: 9.5, weight: .heavy, design: .monospaced))
                                    .foregroundColor(studio.recorder.isRecording ? CyberTheme.tally : CyberTheme.ink)
                            }
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(CyberTheme.voidBg.opacity(0.75))
                            .overlay(Rectangle().stroke(CyberTheme.tally.opacity(0.75), lineWidth: 0.9))
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 14)

                    Spacer()
                }
                .transition(.opacity)
            }
        }
    }

    // MARK: - 2-Mode Spine Selection & Swipe Cycling (RIG <-> VERDANT)
    private func toggleSpineMode() {
        studio.sfx.play(.diamondTap)
        withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
            if spineMode == .rig {
                spineMode = .live
                liveTab = (openModule == .net) ? .net : .tube
                camSubOpen = false
                if liveTab != .cam { openModule = nil }
            } else {
                spineMode = .rig
                camSubOpen = false
                if liveTab == .net { openModule = .net }
            }
        }
    }

    /// Collapses the outgoing tab window into the spinning right-hand Astrolabe wheel like a stretching
    /// gravitational black hole, swaps tab or Director content at the singularity (optionally pausing a
    /// brief beat so the spinning Astrolabe & drifting foliage shine through!), and pumps smoothly back out!
    private func performBlackHoleTabSwitch(
        expandSFX: SaticonSFX = .blackHoleExpand,
        holdAtSingularity: Double = 0.0,
        _ applyChange: @escaping () -> Void
    ) {
        portalToken += 1
        let myToken = portalToken
        let hadOpen = hasAnyBladeOpen

        // Rapid-tap safeguard: if a previous collapse is already mid-flight (portalOpacity <= 0.25),
        // swap immediately without stacking collapse timers or ever sticking invisible!
        if hadOpen && portalOpacity > 0.25 {
            // Phase 1: Stretch & spaghettify into the spinning Astrolabe singularity!
            studio.sfx.play(.blackHoleCollapse)
            withAnimation(.easeIn(duration: 0.19)) {
                portalScaleX = 1.26
                portalScaleY = 0.03
                portalTwist = -16.0
                portalOpacity = 0.0
                vortexBoost = 1.0
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.19) {
                guard self.portalToken == myToken else { return }
                applyChange()
                let nowOpen = self.hasAnyBladeOpen
                if nowOpen {
                    // Optional brief open-background breath right at the singularity before pumping back out!
                    DispatchQueue.main.asyncAfter(deadline: .now() + holdAtSingularity) {
                        guard self.portalToken == myToken else { return }
                        // Phase 2: Pre-position inside singularity & erupt outward!
                        self.studio.sfx.play(expandSFX)
                        self.portalScaleX = 0.05
                        self.portalScaleY = 0.03
                        self.portalTwist = 14.0
                        self.portalOpacity = 0.0
                        withAnimation(.spring(response: 0.36, dampingFraction: 0.78)) {
                            self.portalScaleX = 1.0
                            self.portalScaleY = 1.0
                            self.portalTwist = 0.0
                            self.portalOpacity = 1.0
                            self.vortexBoost = 0.0
                        }
                    }
                } else {
                    self.portalScaleX = 1.0
                    self.portalScaleY = 1.0
                    self.portalTwist = 0.0
                    self.portalOpacity = 1.0
                    withAnimation(.easeOut(duration: 0.30)) {
                        self.vortexBoost = 0.0
                    }
                }
            }
        } else {
            // Expanding fresh out of the spinning Astrolabe wheel!
            studio.sfx.play(expandSFX)
            portalScaleX = 0.05
            portalScaleY = 0.03
            portalTwist = 14.0
            portalOpacity = 0.0
            vortexBoost = 1.0
            applyChange()
            DispatchQueue.main.async {
                guard self.portalToken == myToken else { return }
                withAnimation(.spring(response: 0.38, dampingFraction: 0.78)) {
                    self.portalScaleX = 1.0
                    self.portalScaleY = 1.0
                    self.portalTwist = 0.0
                    self.portalOpacity = 1.0
                    self.vortexBoost = 0.0
                }
            }
        }
    }

    private func selectModule(_ mod: RigModule) {
        if mod == .net {
            studio.browser.activeTab.ensureInitialLoad()
        }
        performBlackHoleTabSwitch {
            if self.openModule == mod {
                self.openModule = nil
            } else {
                self.openModule = mod
                self.activeFieldNote = mod.defaultNote
                self.showChatSubpanel = false
            }
        }
    }

    private func syncFeedVisibilityForCurrentMode() {
        let shouldShow: Bool
        if studio.isLiveOrRec || studio.manualFeedOpen {
            shouldShow = true
        } else if spineMode == .rig {
            // In private RIG 83 setup mode, show feed once VRD-MC3 signal arrives so you can focus & grade!
            shouldShow = studio.previewCoordinator.hasFrame
        } else {
            // In viewer-facing LIVE OS mode: NO empty screen or box at all until streaming begins!
            shouldShow = (!studio.hideFeedUntilLive && studio.previewCoordinator.hasFrame)
        }
        if shouldShow != studio.isFeedRevealed {
            studio.animateTubeReveal(toOpen: shouldShow, preDelay: 0.0, playBell: shouldShow)
        }
    }

    private func selectLiveTab(_ tab: LiveDeskTab) {
        // Tapping TUBE while already viewing TUBE toggles the feed window ON/OFF with the corner-stretch static reveal!
        if tab == .tube && liveTab == .tube && !hasAnyBladeOpen {
            studio.toggleManualFeed()
            return
        }
        let useSubBell = (tab == .cam && !camSubOpen)
        performBlackHoleTabSwitch(expandSFX: useSubBell ? .subBladeOpen : .blackHoleExpand) {
            switch tab {
            case .tube:
                self.liveTab = .tube
                self.camSubOpen = false
                self.openModule = nil
                self.studio.browser.overrideCaptureWebView = nil
            case .dir:
                if self.liveTab == .dir {
                    self.liveTab = .tube
                    self.studio.browser.overrideCaptureWebView = nil
                } else {
                    self.liveTab = .dir
                    self.activeFieldNote = SaticonFieldGuide.catDirector
                    self.camSubOpen = false
                    self.openModule = nil
                    self.studio.browser.overrideCaptureWebView = self.studio.director.stageWebView
                }
            case .net:
                if self.liveTab == .net {
                    self.liveTab = .tube
                } else {
                    self.liveTab = .net
                    self.studio.browser.activeTab.ensureInitialLoad()
                    self.studio.browser.overrideCaptureWebView = nil
                    self.activeFieldNote = SaticonFieldGuide.catNet
                    self.camSubOpen = false
                    self.openModule = nil
                }
            case .chat:
                if self.liveTab == .chat {
                    self.liveTab = .tube
                } else {
                    self.liveTab = .chat
                    self.activeFieldNote = SaticonFieldGuide.catCast
                    self.camSubOpen = false
                    self.openModule = nil
                }
            case .log:
                if self.liveTab == .log {
                    self.liveTab = .tube
                } else {
                    self.liveTab = .log
                    self.activeFieldNote = SaticonFieldGuide.catNet
                    self.camSubOpen = false
                    self.openModule = nil
                }
            case .cam:
                if self.camSubOpen {
                    self.camSubOpen = false
                    self.openModule = nil
                    self.liveTab = .tube
                } else {
                    self.liveTab = .cam
                    self.camSubOpen = true
                    if self.openModule == nil || self.openModule == .net {
                        self.openModule = .signal
                    }
                    self.activeFieldNote = self.openModule?.defaultNote ?? SaticonFieldGuide.catSignal
                }
            }
        }
    }

    private func stepSpine(delta: Int) {
        if spineMode == .live {
            let all = LiveDeskTab.allCases
            let cur = all.firstIndex(of: liveTab) ?? 0
            let next = all[(cur + delta + all.count) % all.count]
            selectLiveTab(next)
        } else {
            let all = RigModule.allCases
            let currentIdx = openModule.flatMap { all.firstIndex(of: $0) } ?? (delta > 0 ? -1 : all.count)
            let nextIdx = (currentIdx + delta + all.count) % all.count
            selectModule(all[nextIdx])
        }
    }

    private func closeActiveBlade() {
        performBlackHoleTabSwitch {
            self.openModule = nil
            self.camSubOpen = false
            self.liveTab = .tube
            self.studio.browser.overrideCaptureWebView = nil
        }
    }

    private func inspectNote(_ note: FieldNote) {
        studio.sfx.play(.diamondTap)
        withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
            if showFieldGuide && activeFieldNote == note {
                showFieldGuide = false
            } else {
                activeFieldNote = note
                showFieldGuide = true
            }
        }
    }

    // ========================================================================
    // PEAK LANDSCAPE LAYOUT — Locked Peak 4:3 Saticon Size + Spinning Astrolabe
    // Black-Hole Portal! Left diamonds act as audience streaming tabs; switching
    // tabs collapses the right portal blade into the spinning Astrolabe wheel
    // and re-expands the new tab right back out of it while the feed NEVER shrinks!
    // ========================================================================
    private func landscapeOpticalLayout(size: CGSize, trailingSafe: CGFloat) -> some View {
        let hasBlade = hasAnyBladeOpen
        let fullW = size.width + max(0, trailingSafe - 12)
        let rightPortalW: CGFloat = {
            if hasBlade || showFieldGuide {
                if isContentBladeOpen && !showFieldGuide {
                    let maxW = studio.isFeedRevealed ? (fullW * 0.64) : (fullW * 0.86)
                    return min(max(fullW * landscapeBladeRatio, 350), maxW)
                }
                return min(max(fullW * 0.45, 325), fullW * 0.54)
            }
            return min(max(fullW * 0.25, 210), 240)
        }()

        return HStack(spacing: 0) {
            // LEFT WING: Peak Floating Vertical Diamond Spine (+ Private ◇ CAM Sub-Strip)
            HStack(spacing: 4) {
                landscapeVerticalSpine
                    .frame(width: 64)
                    .padding(.vertical, 12)
                    .padding(.leading, 8)

                if spineMode == .live && camSubOpen {
                    landscapeCamSubSpine
                        .frame(width: 42)
                        .padding(.vertical, 14)
                        .transition(.move(edge: .leading).combined(with: .opacity))
                }
            }

            // CENTER: LOCKED 4:3 SATICON FEED (sits cleanly left-of-center when a wide tab blade is open!)
            Spacer(minLength: hasBlade ? 4 : 8)
            unclutteredViewfinder(isLandscape: true)
                .aspectRatio(feedAspect, contentMode: .fit)
                .frame(maxHeight: size.height * 0.80)
                .matchedGeometryEffect(id: "saticon_viewfinder", in: opticalSpace)
                .padding(.vertical, 12)
            Spacer(minLength: hasBlade ? 6 : 8)

            // RIGHT WING: FIXED-SIZE SPINNING ASTROLABE PORTAL + GENEROUS FULL-REACH TAB BLADE!
            ZStack(alignment: .trailing) {
                // Resting Spinning Astrolabe & Telemetry — pinned at constant width & constant 134pt wheel size (NEVER shrinks!)
                landscapeRightAstrolabeWing(compact: false)
                    .frame(width: 210)
                    .opacity((hasBlade || showFieldGuide) ? (0.14 + 0.86 * Double(vortexBoost)) : 1.0)
                    .padding(.vertical, 12)
                    .padding(.trailing, 14)

                // Active Audience Tab Blade (DIR / NET / CHAT / LOG) OR Backstage ◇ CAM Blade
                if hasBlade && !showFieldGuide {
                    activeBladeView
                        .scaleEffect(x: portalScaleX, y: portalScaleY, anchor: .center)
                        .rotationEffect(.degrees(portalTwist))
                        .opacity(portalOpacity)
                        .padding(.vertical, 8)
                        .padding(.trailing, 12)
                }

                // Opposite-Side Editorial Spec Plate when '?' is tapped
                if showFieldGuide {
                    EditorialSpecPlate(note: activeFieldNote) {
                        withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
                            showFieldGuide = false
                        }
                    }
                    .padding(.vertical, 8)
                    .padding(.trailing, 12)
                    .transition(.opacity.combined(with: .scale(scale: 0.92)))
                }
            }
            .frame(width: rightPortalW)
            .animation(.spring(response: 0.36, dampingFraction: 0.84), value: hasBlade)
        }
        .ignoresSafeArea(.container, edges: .trailing)
    }

    /// Private backstage copper sub-diamond strip revealed when ◇ CAM is tapped in LIVE OS mode!
    private var landscapeCamSubSpine: some View {
        VStack(spacing: 10) {
            Text("CAM")
                .font(.system(size: 7.5, weight: .black, design: .monospaced))
                .foregroundColor(CyberTheme.copperGlow)
            Rectangle().fill(CyberTheme.copperDim).frame(width: 24, height: 0.75)

            ForEach(RigModule.cameraOnlyCases) { mod in
                let sel = (openModule == mod)
                Button(action: { selectModule(mod) }) {
                    VStack(spacing: 2) {
                        DiamondShape()
                            .fill(sel ? CyberTheme.copperGlow : CyberTheme.deepInk)
                            .frame(width: sel ? 9 : 6, height: sel ? 9 : 6)
                            .overlay(DiamondShape().stroke(CyberTheme.copper, lineWidth: 0.9))
                        Text(mod.rawValue)
                            .font(.system(size: 7.5, weight: sel ? .heavy : .semibold, design: .monospaced))
                            .foregroundColor(sel ? CyberTheme.copperGlow : CyberTheme.inkDim)
                    }
                    .frame(width: 38, height: 34)
                    .background(sel ? CyberTheme.copper.opacity(0.16) : Color.clear)
                }
            }
            Spacer()
        }
        .padding(.vertical, 8)
        .background(CyberTheme.voidBg.opacity(0.65))
        .overlay(Rectangle().stroke(CyberTheme.copperDim, lineWidth: 0.8))
    }

    /// Floating Vertical Luminous Spine with Living Carrier Wave + Breathing Diamonds + 1-tap RIG/OS switch!
    private var landscapeVerticalSpine: some View {
        ZStack(alignment: .leading) {
            SpineCarrierThread(isVertical: true)
                .frame(width: 4)
                .padding(.vertical, 26)
                .padding(.leading, 18)

            VStack(alignment: .leading, spacing: 0) {
                // 1-Tap RIG <-> LIVE OS Mode Switcher at Spine Crown!
                Button(action: { toggleSpineMode() }) {
                    HStack(spacing: 3) {
                        Circle()
                            .fill(spineMode == .live ? CyberTheme.mint : CyberTheme.copper)
                            .frame(width: 5, height: 5)
                        Text(spineMode == .live ? "SATICON" : "RIG")
                            .font(.system(size: 8, weight: .black, design: .monospaced))
                            .foregroundColor(spineMode == .live ? CyberTheme.mint : CyberTheme.copperGlow)
                    }
                    .padding(.horizontal, 5).padding(.vertical, 3)
                    .background(CyberTheme.voidBg.opacity(0.6))
                    .overlay(Rectangle().stroke(spineMode == .live ? CyberTheme.mint.opacity(0.7) : CyberTheme.copperDim, lineWidth: 0.75))
                }
                .padding(.bottom, 6)

                Spacer(minLength: 2)

                if spineMode == .live {
                    // LIVE OS CONTENT & BROWSING DIAMONDS!
                    VStack(alignment: .leading, spacing: 11) {
                        ForEach(Array(LiveDeskTab.allCases.enumerated()), id: \.element.id) { idx, tab in
                            let sel = (liveTab == tab) || (tab == .cam && camSubOpen)
                            let accent: Color = (tab == .cam) ? CyberTheme.copperGlow : CyberTheme.mint
                            Button(action: { selectLiveTab(tab) }) {
                                ZStack(alignment: .leading) {
                                    if sel {
                                        Rectangle()
                                            .fill(accent.opacity(0.80))
                                            .frame(width: 62, height: 1)
                                            .offset(x: 4)
                                    }
                                    HStack(spacing: 4) {
                                        LivingDiamondNode(selected: sel, accent: accent, phaseOffset: Double(idx) * 0.9)
                                            .padding(.leading, 7)
                                        Text(tab.rawValue)
                                            .font(.system(size: sel ? 9.5 : 8.5, weight: sel ? .heavy : .semibold, design: .monospaced))
                                            .foregroundColor(sel ? accent : CyberTheme.ink.opacity(0.76))
                                    }
                                }
                                .frame(height: 24)
                                .contentShape(Rectangle())
                            }
                        }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 20)
                            .onEnded { val in
                                if val.translation.height < -20 { stepSpine(delta: 1) }
                                else if val.translation.height > 20 { stepSpine(delta: -1) }
                            }
                    )
                } else {
                    // RIG ENGINEERING DIAMONDS!
                    VStack(alignment: .leading, spacing: 11) {
                        ForEach(Array(RigModule.allCases.enumerated()), id: \.element.id) { idx, mod in
                            let sel = (openModule == mod)
                            Button(action: { selectModule(mod) }) {
                                ZStack(alignment: .leading) {
                                    if sel {
                                        Rectangle()
                                            .fill(CyberTheme.mint.opacity(0.82))
                                            .frame(width: 62, height: 1)
                                            .offset(x: 4)
                                    }
                                    HStack(spacing: 4) {
                                        LivingDiamondNode(selected: sel, accent: CyberTheme.mint, phaseOffset: Double(idx) * 0.9)
                                            .padding(.leading, 7)
                                        Text(mod.rawValue)
                                            .font(.system(size: sel ? 9.5 : 8.5, weight: sel ? .heavy : .semibold, design: .monospaced))
                                            .foregroundColor(sel ? CyberTheme.mint : CyberTheme.ink.opacity(0.76))
                                    }
                                }
                                .frame(height: 24)
                                .contentShape(Rectangle())
                            }
                        }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 20)
                            .onEnded { val in
                                if val.translation.height < -20 { stepSpine(delta: 1) }
                                else if val.translation.height > 20 { stepSpine(delta: -1) }
                            }
                    )
                }

                Spacer(minLength: 4)

                // Tactile Glowing REC Jewel right on the spine!
                Button(action: { studio.toggleRecording() }) {
                    HStack(spacing: 7) {
                        ZStack {
                            Circle()
                                .stroke(studio.recorder.isRecording ? CyberTheme.pearl : CyberTheme.tally, lineWidth: 1)
                                .frame(width: 16, height: 16)
                            Circle()
                                .fill(CyberTheme.tally)
                                .frame(width: studio.recorder.isRecording ? 13 : 8, height: studio.recorder.isRecording ? 13 : 8)
                        }
                        .padding(.leading, 11)

                        Text(studio.recorder.isRecording ? formatTime(studio.recorder.elapsedSeconds) : "REC")
                            .font(.system(size: 9, weight: .heavy, design: .monospaced))
                            .foregroundColor(studio.recorder.isRecording ? CyberTheme.tally : CyberTheme.ink)
                    }
                    .frame(height: 24)
                    .contentShape(Rectangle())
                }
            }
        }
    }

    /// Serene Right Dark Wing: Constant-size Kinetic 360° Saticon Astrolabe + minimal floating type!
    private func landscapeRightAstrolabeWing(compact: Bool) -> some View {
        ZStack {
            VStack(alignment: .leading, spacing: 6) {
                // Whisper-clean top typography (NO heavy pill boxes!)
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(String(format: "%.1fp", studio.liveFps))
                        .font(.system(size: compact ? 15 : 21, weight: .light))
                        .foregroundColor(studio.liveFps >= 48 ? CyberTheme.mint : CyberTheme.copper)
                    if !compact {
                        Text("NTSC-M")
                            .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                            .foregroundColor(CyberTheme.inkDim)
                    }
                }

                Text(studio.aneMs > 0.01 && studio.uniforms.spanEnabled != 0
                     ? String(format: "%@ %.1fms • %@", studio.aneComputeLabel, studio.aneMs, studio.hardware.usbEthernetConnected ? studio.hardware.usbLocalIP : "WAIT")
                     : (studio.hardware.usbEthernetConnected ? "LINK • \(studio.hardware.usbLocalIP)" : "VRD STANDBY"))
                    .font(.system(size: 8.5, design: .monospaced))
                    .foregroundColor(CyberTheme.celadon.opacity(0.9))
                    .lineLimit(1)

                if zoomScale > 1.05 {
                    Button(action: {
                        withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) { zoomScale = 1.0 }
                    }) {
                        Text(String(format: "ZOOM %.1f× ↺", zoomScale))
                            .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                            .foregroundColor(CyberTheme.copperGlow)
                    }
                }

                Spacer(minLength: 2)

                // Kinetic 360° Saticon Astrolabe (Fixed 134pt size — NEVER shrinks when returning to feed!)
                AudioReactiveAstrolabeHost(
                    meters: studio.audio.meters,
                    reactiveEnabled: studio.audio.params.reactiveAstrolabe,
                    isLive: studio.previewCoordinator.hasFrame,
                    isRecording: studio.recorder.isRecording,
                    accent: studio.uniforms.spanEnabled != 0 ? CyberTheme.jade : CyberTheme.copper,
                    vortexIntensity: vortexBoost
                )
                .frame(width: 134, height: 134)
                .frame(maxWidth: .infinity)

                if studio.recorder.isRecording {
                    HStack(spacing: 5) {
                        Circle().fill(CyberTheme.tally).frame(width: 6, height: 6)
                        Text("REC " + formatTime(studio.recorder.elapsedSeconds))
                            .font(.system(size: 9.5, weight: .heavy, design: .monospaced))
                            .foregroundColor(CyberTheme.tally)
                    }
                } else if !studio.recorder.lastSavedSummary.isEmpty {
                    Text("SAVED TO PHOTOS ✓")
                        .font(.system(size: 8, weight: .bold, design: .monospaced))
                        .foregroundColor(CyberTheme.mint)
                        .lineLimit(1)
                }

                Spacer(minLength: 2)

                if !compact {
                    Text("SATICON // OS")
                        .font(.system(size: 7.5, design: .monospaced))
                        .foregroundColor(CyberTheme.pearl.opacity(0.48))
                }

                Rectangle().fill(CyberTheme.copper.opacity(0.55)).frame(height: 0.8)

                // Clean hairline utility footer: ? SPEC  |  [FULL]  |  [GPU]
                HStack(spacing: 4) {
                    Button(action: {
                        withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
                            showFieldGuide = true
                            if openModule == nil { activeFieldNote = SaticonFieldGuide.overview }
                        }
                    }) {
                        Text(compact ? "?" : "? SPEC")
                            .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                            .foregroundColor(CyberTheme.jade)
                    }

                    Spacer(minLength: 2)

                    Button(action: {
                        withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
                            isFullScreen = true
                            showFullScreenControls = true
                        }
                    }) {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundColor(CyberTheme.copperGlow)
                    }

                    Spacer(minLength: 2)

                    Button(action: { studio.toggleManualFeed() }) {
                        Text(studio.isFeedRevealed ? "FEED" : "SHOW")
                            .font(.system(size: 8.5, weight: .heavy, design: .monospaced))
                            .foregroundColor(studio.isFeedRevealed ? CyberTheme.mint : CyberTheme.copperGlow)
                    }

                    Spacer(minLength: 2)

                    Button(action: {
                        studio.sfx.play(.muteToggle)
                        studio.audio.toggleMute()
                    }) {
                        Text(studio.audio.params.muted ? "MUTE" : "MIC")
                            .font(.system(size: 8.5, weight: .heavy, design: .monospaced))
                            .foregroundColor(studio.audio.params.muted ? CyberTheme.tally : CyberTheme.celadon)
                    }

                    Spacer(minLength: 2)

                    Button(action: {
                        studio.sfx.play(.diamondTap)
                        studio.cycleOpticalMode()
                    }) {
                        Text(studio.opticalModeTag)
                            .font(.system(size: 8.5, weight: .heavy, design: .monospaced))
                            .foregroundColor(studio.opticalModeColor)
                    }
                }
                .padding(.top, 2)
            }
        }
    }

    // ========================================================================
    // PORTRAIT LAYOUT — Whisper-Clean Top Margin, Pure 4:3 Feed Inside Brackets,
    //                   Horizontal Diamond Spine + Chamfered Botanical Blade!
    // ========================================================================
    private func portraitOpticalLayout(size: CGSize) -> some View {
        VStack(spacing: 0) {
            // 1. Whisper-Clean Top Margin (zero chunky pill clutter!)
            portraitTopBar
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 10)

            // 2. Almost-Edge-to-Edge 4:3 Saticon Feed (nice 12pt green conservatory edge showing!)
            unclutteredViewfinder(isLandscape: false)
                .aspectRatio(feedAspect, contentMode: .fit)
                .frame(maxWidth: .infinity, maxHeight: isContentBladeOpen ? max(195, size.height * portraitFeedRatio) : .infinity)
                .matchedGeometryEffect(id: "saticon_viewfinder", in: opticalSpace)
                .padding(.horizontal, 12)

            // Draggable horizontal copper split handle when browsing in Portrait (double-tap to snap!)
            if isContentBladeOpen {
                CopperSplitHandle(isVertical: false, isDragging: isDraggingSplit)
                    .padding(.top, 2)
                    .gesture(
                        DragGesture(minimumDistance: 2)
                            .onChanged { g in
                                if dragStartPortraitRatio == nil {
                                    dragStartPortraitRatio = portraitFeedRatio
                                }
                                isDraggingSplit = true
                                let base = dragStartPortraitRatio ?? portraitFeedRatio
                                let deltaRatio = g.translation.height / max(1, size.height)
                                portraitFeedRatio = min(max(base + deltaRatio, 0.22), 0.44)
                            }
                            .onEnded { _ in
                                dragStartPortraitRatio = nil
                                isDraggingSplit = false
                            }
                    )
                    .onTapGesture(count: 2) {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                            portraitFeedRatio = 0.36
                        }
                    }
            }

            // 3. Horizontal Living Swipeable Diamond Spine
            portraitHorizontalSpine
                .padding(.horizontal, 16)
                .padding(.top, isContentBladeOpen ? 4 : 10)
                .padding(.bottom, 6)

            // 3b. Private ◇ CAM Sub-Diamond Row (only when ◇ CAM expanded in LIVE OS mode!)
            if spineMode == .live && camSubOpen {
                HStack(spacing: 6) {
                    Text("CAM //")
                        .font(.system(size: 8, weight: .black, design: .monospaced))
                        .foregroundColor(CyberTheme.copperGlow)
                    ForEach(RigModule.cameraOnlyCases) { mod in
                        let sel = (openModule == mod)
                        Button(action: { selectModule(mod) }) {
                            Text(mod.rawValue)
                                .font(.system(size: 8.5, weight: sel ? .heavy : .semibold, design: .monospaced))
                                .foregroundColor(sel ? CyberTheme.deepInk : CyberTheme.copperGlow)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 4)
                                .background(sel ? CyberTheme.copperGlow : CyberTheme.voidBg.opacity(0.6))
                                .overlay(Rectangle().stroke(CyberTheme.copperDim, lineWidth: 0.75))
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 6)
                .transition(.move(edge: .top).combined(with: .opacity))
            }

            // 4. Optional Opposite-Side Editorial Spec Plate
            if showFieldGuide {
                EditorialSpecPlate(note: activeFieldNote) {
                    withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
                        showFieldGuide = false
                    }
                }
                .frame(maxHeight: 175)
                .padding(.horizontal, 14)
                .padding(.bottom, 8)
                .transition(.move(edge: .top).combined(with: .opacity))
            }

            // 5. Active Chamfered Frosted Blade OR Serene Botanical Resting Deck (Black-Hole Portal!)
            ZStack {
                portraitRestingConservatoryDeck
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 16)
                    .opacity(hasAnyBladeOpen ? (0.12 + 0.88 * Double(vortexBoost)) : 1.0)
                    .scaleEffect(1.0 + vortexBoost * 0.05)

                if hasAnyBladeOpen {
                    activeBladeView
                        .scaleEffect(x: portalScaleX, y: portalScaleY, anchor: .center)
                        .rotationEffect(.degrees(portalTwist))
                        .opacity(portalOpacity)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(.horizontal, 14)
                        .padding(.bottom, 16)
                        .gesture(
                            DragGesture(minimumDistance: 36)
                                .onEnded { val in
                                    if abs(val.translation.width) > abs(val.translation.height) * 1.4 {
                                        if val.translation.width < -36 { stepSpine(delta: 1) }
                                        else if val.translation.width > 36 { stepSpine(delta: -1) }
                                    }
                                }
                        )
                }
            }
        }
    }

    private var portraitTopBar: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("SATICON")
                        .font(.system(size: 10.5, weight: .heavy, design: .monospaced))
                        .tracking(1.6)
                        .foregroundColor(CyberTheme.copperGlow)

                    // 1-Tap RIG <-> SATICON Mode Toggle
                    Button(action: { toggleSpineMode() }) {
                        Text(spineMode == .live ? "OS" : "RIG")
                            .font(.system(size: 7.5, weight: .black, design: .monospaced))
                            .foregroundColor(spineMode == .live ? CyberTheme.deepInk : CyberTheme.copperGlow)
                            .padding(.horizontal, 5).padding(.vertical, 2)
                            .background(spineMode == .live ? CyberTheme.mint : CyberTheme.voidBg.opacity(0.6))
                            .overlay(Rectangle().stroke(spineMode == .live ? CyberTheme.mint : CyberTheme.copperDim, lineWidth: 0.75))
                    }
                }
                HStack(spacing: 5) {
                    Text(String(format: "%.1fp", studio.liveFps))
                        .foregroundColor(studio.liveFps >= 48 ? CyberTheme.mint : CyberTheme.copper)
                    if studio.aneMs > 0.01 && studio.uniforms.spanEnabled != 0 {
                        Text(String(format: "• %.1fms", studio.aneMs))
                            .foregroundColor(CyberTheme.celadon)
                    }
                    Text("• " + (studio.hardware.usbEthernetConnected ? studio.hardware.usbLocalIP : "WAIT"))
                        .foregroundColor(CyberTheme.inkDim)
                    if zoomScale > 1.05 {
                        Text(String(format: "• %.1f×", zoomScale))
                            .foregroundColor(CyberTheme.copper)
                    }
                }
                .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
            }

            Spacer()

            Button(action: {
                withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
                    isFullScreen = true
                    showFullScreenControls = true
                }
            }) {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(CyberTheme.copperGlow)
                    .frame(width: 22, height: 22)
            }

            Button(action: { studio.toggleManualFeed() }) {
                Text(studio.isFeedRevealed ? "FEED" : "SHOW")
                    .font(.system(size: 9, weight: .heavy, design: .monospaced))
                    .foregroundColor(studio.isFeedRevealed ? CyberTheme.mint : CyberTheme.copperGlow)
                    .padding(.horizontal, 4).padding(.vertical, 2)
                    .overlay(Rectangle().stroke(studio.isFeedRevealed ? CyberTheme.mint.opacity(0.45) : CyberTheme.copperDim, lineWidth: 0.7))
            }

            Button(action: {
                studio.sfx.play(.muteToggle)
                studio.audio.toggleMute()
            }) {
                Text(studio.audio.params.muted ? "MUTE" : "MIC")
                    .font(.system(size: 9, weight: .heavy, design: .monospaced))
                    .foregroundColor(studio.audio.params.muted ? CyberTheme.tally : CyberTheme.celadon)
                    .padding(.horizontal, 4).padding(.vertical, 2)
                    .background(studio.audio.params.muted ? CyberTheme.tally.opacity(0.22) : Color.clear)
                    .overlay(Rectangle().stroke(studio.audio.params.muted ? CyberTheme.tally : CyberTheme.celadon.opacity(0.30), lineWidth: 0.7))
            }

            Button(action: {
                studio.sfx.play(.diamondTap)
                studio.cycleOpticalMode()
            }) {
                Text(studio.opticalModeTag)
                    .font(.system(size: 9.5, weight: .heavy, design: .monospaced))
                    .foregroundColor(studio.opticalModeColor)
            }

            Button(action: { studio.toggleRecording() }) {
                HStack(spacing: 5) {
                    ZStack {
                        Circle()
                            .stroke(studio.recorder.isRecording ? CyberTheme.pearl : CyberTheme.tally, lineWidth: 1)
                            .frame(width: 13, height: 13)
                        Circle()
                            .fill(CyberTheme.tally)
                            .frame(width: studio.recorder.isRecording ? 10 : 7, height: studio.recorder.isRecording ? 10 : 7)
                    }
                    Text(studio.recorder.isRecording ? formatTime(studio.recorder.elapsedSeconds) : "REC")
                        .font(.system(size: 9.5, weight: .heavy, design: .monospaced))
                        .foregroundColor(studio.recorder.isRecording ? CyberTheme.tally : CyberTheme.ink)
                }
            }

            Button(action: {
                withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
                    showFieldGuide.toggle()
                    if showFieldGuide && !hasAnyBladeOpen {
                        activeFieldNote = SaticonFieldGuide.overview
                    }
                }
            }) {
                Text("?")
                    .font(.system(size: 13, weight: .black, design: .monospaced))
                    .foregroundColor(showFieldGuide ? CyberTheme.mint : CyberTheme.jade)
                    .frame(width: 24, height: 24)
            }
        }
    }

    private var portraitHorizontalSpine: some View {
        ZStack {
            SpineCarrierThread(isVertical: false)
                .frame(height: 4)
                .offset(y: -8)

            if spineMode == .live {
                HStack(spacing: 0) {
                    ForEach(Array(LiveDeskTab.allCases.enumerated()), id: \.element.id) { idx, tab in
                        let sel = (liveTab == tab) || (tab == .cam && camSubOpen)
                        let accent: Color = (tab == .cam) ? CyberTheme.copperGlow : CyberTheme.mint
                        Button(action: { selectLiveTab(tab) }) {
                            VStack(spacing: 2) {
                                LivingDiamondNode(selected: sel, accent: accent, phaseOffset: Double(idx) * 0.9)
                                Text(tab.rawValue)
                                    .font(.system(size: 9, weight: sel ? .heavy : .semibold, design: .monospaced))
                                    .foregroundColor(sel ? accent : CyberTheme.inkDim)
                            }
                            .frame(maxWidth: .infinity)
                            .contentShape(Rectangle())
                        }
                    }
                }
            } else {
                HStack(spacing: 0) {
                    ForEach(Array(RigModule.allCases.enumerated()), id: \.element.id) { idx, mod in
                        let sel = (openModule == mod)
                        Button(action: { selectModule(mod) }) {
                            VStack(spacing: 2) {
                                LivingDiamondNode(selected: sel, accent: CyberTheme.mint, phaseOffset: Double(idx) * 0.9)
                                Text(mod.rawValue)
                                    .font(.system(size: 9, weight: sel ? .heavy : .semibold, design: .monospaced))
                                    .foregroundColor(sel ? CyberTheme.mint : CyberTheme.inkDim)
                            }
                            .frame(maxWidth: .infinity)
                            .contentShape(Rectangle())
                        }
                    }
                }
            }
        }
        .gesture(
            DragGesture(minimumDistance: 20)
                .onEnded { val in
                    if val.translation.width < -20 { stepSpine(delta: 1) }
                    else if val.translation.width > 20 { stepSpine(delta: -1) }
                }
        )
    }

    private var portraitRestingConservatoryDeck: some View {
        VStack(spacing: 14) {
            Spacer(minLength: 4)

            HStack(spacing: 16) {
                AudioReactiveAstrolabeHost(
                    meters: studio.audio.meters,
                    reactiveEnabled: studio.audio.params.reactiveAstrolabe,
                    isLive: studio.previewCoordinator.hasFrame,
                    isRecording: studio.recorder.isRecording,
                    accent: studio.uniforms.spanEnabled != 0 ? CyberTheme.jade : CyberTheme.copper
                )
                .frame(width: 96, height: 96)

                VStack(alignment: .leading, spacing: 6) {
                    Text("SATICON // READY")
                        .font(.system(size: 9.5, weight: .heavy, design: .monospaced))
                        .tracking(0.8)
                        .foregroundColor(CyberTheme.copperGlow)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    telemetryRow("LINK", studio.hardware.usbEthernetConnected ? studio.hardware.usbLocalIP : "VRD STANDBY",
                                 color: studio.hardware.usbEthernetConnected ? CyberTheme.mint : CyberTheme.inkDim)
                    telemetryRow("A19", studio.aneModeSummary, color: CyberTheme.celadon)
                    telemetryRow("DISK", studio.recorder.statusMessage,
                                 color: studio.recorder.isRecording ? CyberTheme.tally : CyberTheme.inkDim)
                    telemetryRow("CAST", studio.youtube.isStreaming ? "YOUTUBE LIVE" : (studio.hardware.internetAvailable ? "5G/WI-FI READY" : "OFFLINE"),
                                 color: studio.youtube.isStreaming ? CyberTheme.tally : CyberTheme.mint)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(14)
            .background(
                ChamferedBladeShape(notch: 12).fill(CyberTheme.glassDeep)
            )
            .overlay(ChamferedBladeShape(notch: 12).stroke(CyberTheme.copperDim, lineWidth: 0.9))

            HStack(spacing: 10) {
                Button(action: { studio.toggleRecording() }) {
                    HStack(spacing: 7) {
                        Circle()
                            .fill(studio.recorder.isRecording ? Color.white : CyberTheme.tally)
                            .frame(width: 9, height: 9)
                        Text(studio.recorder.isRecording
                             ? "STOP REC  " + formatTime(studio.recorder.elapsedSeconds)
                             : "RECORD MASTER CLIP")
                            .font(.system(size: 10.5, weight: .heavy, design: .monospaced))
                    }
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(studio.recorder.isRecording ? CyberTheme.tally : CyberTheme.tally.opacity(0.32))
                    .overlay(Rectangle().stroke(CyberTheme.tally, lineWidth: 1))
                }

                Button(action: {
                    studio.toggleStreaming {
                        performBlackHoleTabSwitch(expandSFX: .subBladeOpen) {
                            if self.spineMode == .live {
                                self.liveTab = .cam
                                self.camSubOpen = true
                            }
                            self.openModule = .cast
                            self.activeFieldNote = RigModule.cast.defaultNote
                            self.showChatSubpanel = false
                        }
                    }
                }) {
                    HStack(spacing: 6) {
                        DiamondShape()
                            .fill(studio.youtube.isStreaming ? Color.white : CyberTheme.jade)
                            .frame(width: 6, height: 6)
                        Text(studio.youtube.isStreaming ? "END LIVE" : "GO LIVE")
                            .font(.system(size: 10.5, weight: .heavy, design: .monospaced))
                    }
                    .foregroundColor(studio.youtube.isStreaming ? .white : CyberTheme.jade)
                    .frame(width: 112)
                    .padding(.vertical, 12)
                    .background(studio.youtube.isStreaming ? CyberTheme.tally : CyberTheme.jade.opacity(0.14))
                    .overlay(Rectangle().stroke(studio.youtube.isStreaming ? CyberTheme.tally : CyberTheme.jade, lineWidth: 1))
                }
            }

            Text("SWIPE SPINE TO OPEN MODULES  •  PINCH 4:3 FEED TO FOCUS-ZOOM")
                .font(.system(size: 8.5, design: .monospaced))
                .foregroundColor(CyberTheme.inkDim.opacity(0.75))

            Spacer(minLength: 4)
        }
    }

    // ========================================================================
    // UNCLUTTERED 4:3 VIEWFINDER (Zero Empty Box Before Stream -> Corner-Stretch
    // Old-School CRT Static Grow-Out -> Locked 1983 Saticon Tube!)
    // ========================================================================
    private func unclutteredViewfinder(isLandscape: Bool) -> some View {
        CRTRevealHostView(
            animator: studio.revealAnimator,
            hasVideoSignal: studio.previewCoordinator.hasFrame,
            isTallyActive: studio.isLiveOrRec
        ) {
            ZStack {
                ZoomableMetalPreview(coordinator: studio.previewCoordinator, zoomScale: $zoomScale)

                if studio.showGuides && studio.previewCoordinator.hasFrame {
                    GeometryReader { g in
                        ZStack {
                            Rectangle()
                                .stroke(CyberTheme.copper.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                                .frame(width: g.size.width * 0.90, height: g.size.height * 0.90)
                            Path { p in
                                let cx = g.size.width * 0.5
                                let cy = g.size.height * 0.5
                                p.move(to: CGPoint(x: cx - 9, y: cy)); p.addLine(to: CGPoint(x: cx + 9, y: cy))
                                p.move(to: CGPoint(x: cx, y: cy - 9)); p.addLine(to: CGPoint(x: cx, y: cy + 9))
                            }
                            .stroke(CyberTheme.copper.opacity(0.65), lineWidth: 1)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .allowsHitTesting(false)
                }
            }
        }
    }

    // ========================================================================
    // CHAMFERED FROSTED MODULE BLADES
    // ========================================================================
    private func moduleBlade(for mod: RigModule) -> some View {
        let accent: Color = {
            switch mod {
            case .signal:  return CyberTheme.celadon
            case .neural:  return CyberTheme.jade
            case .color:   return CyberTheme.mint
            case .audio:   return studio.audio.params.muted ? CyberTheme.tally : CyberTheme.mint
            case .silicon: return CyberTheme.copper
            case .cast:    return studio.isLiveOrRec ? CyberTheme.tally : CyberTheme.copper
            case .net:     return studio.broadcastMode.isOnAir ? CyberTheme.tally : CyberTheme.jade
            }
        }()

        return ChamferedGlassBlade(
            code: mod.windowCode,
            title: mod.windowTitle,
            accent: accent,
            onClose: { closeActiveBlade() }
        ) {
            if mod == .net {
                netTerminalBladeBody
            } else if mod == .cast && showChatSubpanel {
                chatSubpanelView(showBackButton: true)
            } else {
                BotanicalScrollView {
                    VStack(alignment: .leading, spacing: 11) {
                        switch mod {
                        case .signal:  signalBladeBody
                        case .neural:  neuralBladeBody
                        case .color:   colorBladeBody
                        case .audio:   audioBladeBody
                        case .silicon: siliconBladeBody
                        case .cast:    castBladeBody
                        case .net:     EmptyView()
                        }
                    }
                    .padding(11)
                }
            }
        }
    }

    // MARK: 01 — SIGNAL & OPTICS BLADE
    private var signalBladeBody: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 5) {
                hairlineActionChip(studio.uniforms.bypass == 0 ? "GPU ON" : "RAW A/B",
                                   active: studio.uniforms.bypass == 0, accent: CyberTheme.mint) {
                    studio.uniforms.bypass = (studio.uniforms.bypass == 0) ? 1 : 0
                }
                hairlineActionChip(studio.receiver.demoMode ? "BARS ON" : "BARS",
                                   active: studio.receiver.demoMode, accent: CyberTheme.jade) {
                    studio.toggleDemo()
                }
                hairlineActionChip("GUIDES", active: studio.showGuides, accent: CyberTheme.copper) {
                    studio.showGuides.toggle()
                }
            }

            archSwitch("Broadcast Overscan Crop (2%)", isOn: Binding(
                get: { studio.uniforms.overscanCrop != 0 },
                set: { studio.uniforms.overscanCrop = $0 ? 1 : 0 }
            ), note: SaticonFieldGuide.overscan)

            sectionHeader("IKEGAMI ITC-730A CCU")
            plasmaMeter("Contour Detail (DTL)", value: $studio.uniforms.ikegamiDtl, range: 0...1.2, pct: true, accent: CyberTheme.jade, note: SaticonFieldGuide.ikegamiDtl)
            plasmaMeter("2D Chroma Deblock", value: $studio.uniforms.chromaDeblock, range: 0...1, pct: true, accent: CyberTheme.jade, note: SaticonFieldGuide.chromaDeblock)
            plasmaMeter("3×3 Broadcast Matrix", value: $studio.uniforms.ikegamiMatrix, range: 0...1, pct: true, accent: CyberTheme.copper, note: SaticonFieldGuide.ikegamiMatrix)

            // Clean expandable Signal Matrix accordion keeps the primary blade calm & uncluttered!
            Button(action: { withAnimation(.easeInOut(duration: 0.2)) { showAdvancedComb.toggle() } }) {
                HStack(spacing: 6) {
                    DiamondShape().fill(CyberTheme.copper).frame(width: 5, height: 5)
                    Text(showAdvancedComb ? "HIDE 3D COMB & MCTF MATRIX" : "EXPAND 3D COMB & MCTF MATRIX")
                        .font(.system(size: 8.5, weight: .heavy, design: .monospaced))
                        .foregroundColor(CyberTheme.copperGlow)
                    Spacer()
                    Text(showAdvancedComb ? "−" : "+")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundColor(CyberTheme.copper)
                }
                .padding(.vertical, 5)
                .padding(.horizontal, 7)
                .background(CyberTheme.voidBg.opacity(0.45))
                .overlay(Rectangle().stroke(CyberTheme.copperDim, lineWidth: 0.75))
            }

            if showAdvancedComb {
                VStack(alignment: .leading, spacing: 10) {
                    plasmaMeter("Optical-Flow MCTF", value: $studio.uniforms.mctf, range: 0...1, pct: true, accent: CyberTheme.mint, note: SaticonFieldGuide.mctf)
                    plasmaMeter("3D Temporal Comb", value: $studio.uniforms.comb3d, range: 0...1, pct: true, accent: CyberTheme.mint, note: SaticonFieldGuide.comb3d)
                    plasmaMeter("15-Tap 3.58 MHz Notch", value: $studio.uniforms.edgeNotch, range: 0...1, pct: true, accent: CyberTheme.mint, note: SaticonFieldGuide.comb3d)
                    plasmaMeter("Double-Zero Edge Trap", value: $studio.uniforms.edgeTrap, range: 0...1, pct: true, accent: CyberTheme.mint, note: SaticonFieldGuide.comb3d)
                    plasmaMeter("3D Chroma Comb", value: $studio.uniforms.chroma3d, range: 0...1, pct: true, accent: CyberTheme.mint, note: SaticonFieldGuide.comb3d)
                    plasmaMeter("Anti-Nyquist 6.75 MHz", value: $studio.uniforms.nyquistClean, range: 0...1, pct: true, accent: CyberTheme.mint, note: SaticonFieldGuide.comb3d)
                    plasmaMeter("Luma-Guided 4:4:4", value: $studio.uniforms.guidedChroma, range: 0...1, pct: true, accent: CyberTheme.mint, note: SaticonFieldGuide.chromaDeblock)
                    plasmaMeter("Chroma Shift X", value: $studio.uniforms.chromaDx, range: -4...4, pct: false, signed: true, suffix: " px", accent: CyberTheme.copper, note: SaticonFieldGuide.chromaAlign)
                    plasmaMeter("Chroma Shift Y", value: $studio.uniforms.chromaDy, range: -4...4, pct: false, signed: true, suffix: " px", accent: CyberTheme.copper, note: SaticonFieldGuide.chromaAlign)
                }
            }
        }
    }

    // MARK: 02 — NEURAL OPTICS BLADE (480x360 W8A16 + Live ANE/GPU Switcher!)
    private var neuralBladeBody: some View {
        VStack(alignment: .leading, spacing: 11) {
            // Engine Status & Master Architectural Switch
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("2xLiveActionV1_SPAN")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(CyberTheme.ink)
                    HStack(spacing: 5) {
                        DiamondShape()
                            .fill(studio.liveFps >= 48 ? CyberTheme.mint : CyberTheme.copper)
                            .frame(width: 5, height: 5)
                        Text(studio.aneModeSummary)
                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                            .foregroundColor(studio.liveFps >= 48 ? CyberTheme.mint : CyberTheme.copper)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                Button(action: {
                    studio.uniforms.spanEnabled = (studio.uniforms.spanEnabled == 0) ? 1 : 0
                }) {
                    let on = (studio.uniforms.spanEnabled != 0)
                    Text(on ? "[ ON ]" : "[ — ]")
                        .font(.system(size: 10, weight: .heavy, design: .monospaced))
                        .foregroundColor(on ? CyberTheme.mint : CyberTheme.inkDim)
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background(on ? CyberTheme.mint.opacity(0.14) : Color.clear)
                        .overlay(Rectangle().stroke(on ? CyberTheme.mint : CyberTheme.celadon.opacity(0.25), lineWidth: 0.8))
                }
            }

            Rectangle().fill(CyberTheme.celadon.opacity(0.20)).frame(height: 0.75)

            // Sculptural Underline Tab Rows: PACING & SILICON
            HStack(spacing: 6) {
                Text("PACING")
                    .font(.system(size: 8, weight: .heavy, design: .monospaced))
                    .foregroundColor(CyberTheme.inkDim)
                    .frame(width: 44, alignment: .leading)
                ForEach(SpanRateMode.allCases) { m in
                    let sel = (studio.spanRateMode == m)
                    Button(action: { studio.spanRateMode = m }) {
                        VStack(spacing: 2) {
                            HStack(spacing: 3) {
                                if sel { DiamondShape().fill(CyberTheme.jade).frame(width: 5, height: 5) }
                                Text(m == .auto60p ? "ASYNC" : (m == .smart30p ? "SYNC" : "FORCE"))
                                    .font(.system(size: 9, weight: sel ? .heavy : .semibold, design: .monospaced))
                                    .foregroundColor(sel ? CyberTheme.jade : CyberTheme.inkDim)
                            }
                            Rectangle().fill(sel ? CyberTheme.jade : Color.clear).frame(height: 1)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                SpecQuestionBadge(active: showFieldGuide && activeFieldNote == SaticonFieldGuide.spanPacing) {
                    inspectNote(SaticonFieldGuide.spanPacing)
                }
            }

            HStack(spacing: 6) {
                Text("SILICON")
                    .font(.system(size: 8, weight: .heavy, design: .monospaced))
                    .foregroundColor(CyberTheme.inkDim)
                    .frame(width: 44, alignment: .leading)
                ForEach(SpanComputeTarget.allCases) { t in
                    let sel = (studio.spanComputeTarget == t)
                    Button(action: { studio.spanComputeTarget = t }) {
                        VStack(spacing: 2) {
                            HStack(spacing: 3) {
                                if sel { DiamondShape().fill(CyberTheme.mint).frame(width: 5, height: 5) }
                                Text(t.shortLabel)
                                    .font(.system(size: 9, weight: sel ? .heavy : .semibold, design: .monospaced))
                                    .foregroundColor(sel ? CyberTheme.mint : CyberTheme.inkDim)
                            }
                            Rectangle().fill(sel ? CyberTheme.mint : Color.clear).frame(height: 1)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                Spacer().frame(width: 15)
            }

            // 4 Look Presets (crisp dark ink on active fill — 100% legible!)
            sectionHeader("OPTICAL CHARACTER")
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
                presetChip("RAW 0%", id: "bypass", accent: CyberTheme.inkDim) { studio.applySpanPreset("bypass") }
                presetChip("SUBTLE", id: "panel2", accent: CyberTheme.jade) { studio.applySpanPreset("panel2") }
                presetChip("RICH", id: "panel3", accent: CyberTheme.copper) { studio.applySpanPreset("panel3") }
                presetChip("IKEGAMI", id: "panel4", accent: CyberTheme.mint) { studio.applySpanPreset("panel4") }
            }

            // 3 Custom 20-Segment Optical Plasma Meters!
            plasmaMeter("SPAN Optical Blend", value: $studio.uniforms.spanBlend, range: 0...1, pct: true, accent: CyberTheme.jade, note: SaticonFieldGuide.spanBlend)
            plasmaMeter("Real Tube Grain", value: $studio.uniforms.realGrain, range: 0...1.5, pct: true, accent: CyberTheme.copper, note: SaticonFieldGuide.realGrain)
            plasmaMeter("Preamp Micro-Grain", value: $studio.uniforms.microGrain, range: 0...1, pct: true, accent: CyberTheme.copper, note: SaticonFieldGuide.microGrain)
        }
    }

    // MARK: 03 — COLOR & .CUBE 3D LUT BLADE
    private var colorBladeBody: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 6) {
                hairlineActionChip("KILL GREEN (+28%)", active: studio.uniforms.wbTint > 0.2, accent: CyberTheme.mint) {
                    studio.killSaticonGreenCast()
                }
                hairlineActionChip("RESET", active: false, accent: CyberTheme.copper) {
                    studio.resetColorGrade()
                }
            }

            plasmaMeter("Tint (Green ↔ Mag)", value: $studio.uniforms.wbTint, range: -1...1, pct: true, signed: true, accent: CyberTheme.mint, note: SaticonFieldGuide.tint)
            plasmaMeter("Temp (Cool ↔ Warm)", value: $studio.uniforms.wbTemp, range: -1...1, pct: true, signed: true, accent: CyberTheme.copper, note: SaticonFieldGuide.catColor)
            plasmaMeter("Exposure (EV)", value: $studio.uniforms.gradeExp, range: -1...1, pct: false, signed: true, suffix: " EV", accent: CyberTheme.copper, note: SaticonFieldGuide.catColor)
            plasmaMeter("Blacks / Lift", value: $studio.uniforms.gradeBlacks, range: -0.25...0.25, pct: true, signed: true, accent: CyberTheme.copper, note: SaticonFieldGuide.catColor)
            plasmaMeter("Contrast", value: $studio.uniforms.gradeContrast, range: 0.5...1.5, pct: true, accent: CyberTheme.jade, note: SaticonFieldGuide.catColor)
            plasmaMeter("Saturation", value: $studio.uniforms.gradeSat, range: 0...2, pct: true, accent: CyberTheme.jade, note: SaticonFieldGuide.catColor)

            sectionHeader("HARDWARE .CUBE 3D LUT")
            HStack(spacing: 6) {
                Text(studio.loadedLutName)
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .foregroundColor(CyberTheme.celadon)
                    .lineLimit(1)
                Spacer()
                Button("LOAD") { showLutPicker = true }
                    .font(.system(size: 9, weight: .heavy, design: .monospaced))
                    .foregroundColor(CyberTheme.deepInk)
                    .padding(.horizontal, 9).padding(.vertical, 5)
                    .background(CyberTheme.jade)
                Button("CLR") {
                    studio.engine?.clearLUT()
                    studio.loadedLutName = "None"
                    studio.uniforms.lutStrength = 0
                }
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .foregroundColor(CyberTheme.inkDim)
                .padding(.horizontal, 7).padding(.vertical, 5)
                .overlay(Rectangle().stroke(CyberTheme.copperDim, lineWidth: 0.8))
            }
            plasmaMeter("3D LUT Strength", value: $studio.uniforms.lutStrength, range: 0...1, pct: true, accent: CyberTheme.jade, note: SaticonFieldGuide.lut)
        }
    }

    // MARK: 04 — BROADCAST AUDIO DSP BLADE (Shure Prologue 24L -> SM58 + 48 kHz Denoise + Lip-Sync!)
    private var audioBladeBody: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Connected USB-C / VRD-MC3 Audio Source Header + Apple A19 Neural Voice Isolation Button
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(studio.audio.params.inputSource == .vrdRCA
                         ? "VRD-MC3 RCA (\(studio.receiver.vrdAudioFormat))"
                         : (studio.audio.params.inputSource == .bothMix
                            ? "\(studio.audio.activeInputName.uppercased()) + VRD RCA"
                            : studio.audio.activeInputName.uppercased()))
                        .font(.system(size: 10, weight: .heavy, design: .monospaced))
                        .foregroundColor(CyberTheme.celadon)
                        .lineLimit(1)
                    Text(studio.audio.params.inputSource == .vrdRCA
                         ? "UDP:5000 EMBEDDED AUDIO  •  NATIVE SYNC (0ms)"
                         : "48 kHz CENTERED MONO  •  \(studio.audio.micModeLabel)")
                        .font(.system(size: 8, weight: .semibold, design: .monospaced))
                        .foregroundColor(CyberTheme.inkDim)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Button(action: { studio.audio.openAppleVoiceIsolationPicker() }) {
                    Text("A19 ISO")
                        .font(.system(size: 8, weight: .heavy, design: .monospaced))
                        .foregroundColor(CyberTheme.jade)
                        .padding(.horizontal, 6).padding(.vertical, 4)
                        .background(CyberTheme.voidBg.opacity(0.6))
                        .overlay(Rectangle().stroke(CyberTheme.jade.opacity(0.7), lineWidth: 0.75))
                }
            }

            // 3-Way Live Audio Ingress Switcher: USB / MIC  |  VRD-MC3 RCA  |  BOTH MIX!
            HStack(spacing: 5) {
                ForEach(AudioInputSource.allCases) { src in
                    let sel = (studio.audio.params.inputSource == src)
                    let acc: Color = (src == .vrdRCA) ? CyberTheme.copperGlow : (src == .bothMix ? CyberTheme.jade : CyberTheme.mint)
                    Button(action: { studio.audio.params.inputSource = src }) {
                        VStack(spacing: 2) {
                            Text(src.rawValue)
                                .font(.system(size: 8.5, weight: sel ? .heavy : .semibold, design: .monospaced))
                                .foregroundColor(sel ? CyberTheme.deepInk : CyberTheme.ink)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(sel ? acc : CyberTheme.voidBg.opacity(0.5))
                        .overlay(Rectangle().stroke(sel ? acc : CyberTheme.celadon.opacity(0.28), lineWidth: 0.85))
                    }
                }
            }

            if studio.audio.params.inputSource == .bothMix {
                plasmaMeter("VRD-MC3 RCA Aux Mix", value: $studio.audio.params.vrdAuxMix, range: 0...1, pct: true, accent: CyberTheme.copperGlow, note: SaticonFieldGuide.catAudio)
            } else if studio.audio.params.inputSource == .vrdRCA && !studio.receiver.vrdAudioDetected {
                Text("WAITING FOR VRD-MC3 AUDIO PID ON UDP:5000 (CHECK RCA INPUT)")
                    .font(.system(size: 8, weight: .bold, design: .monospaced))
                    .foregroundColor(CyberTheme.copper)
            }

            // Live 20-Segment Botanical Plasma VU & Gain-Reduction Meters (isolated observation — zero ContentView redraws!)
            AudioVUMetersPanel(meters: studio.audio.meters)

            // Instant Broadcast Action Row: MUTE | DSP ON/RAW | LEARN ROOM
            HStack(spacing: 5) {
                hairlineActionChip(studio.audio.params.muted ? "● MUTED" : "MUTE MIC",
                                   active: studio.audio.params.muted, accent: CyberTheme.tally) {
                    studio.audio.toggleMute()
                }
                hairlineActionChip(studio.audio.params.bypass ? "RAW A/B" : "DSP ON",
                                   active: !studio.audio.params.bypass, accent: CyberTheme.mint) {
                    studio.audio.params.bypass.toggle()
                }
                hairlineActionChip(studio.audio.isLearningNoise ? "LEARNING…" : "LEARN ROOM",
                                   active: studio.audio.isLearningNoise, accent: CyberTheme.copperGlow) {
                    studio.audio.learnRoomNoise()
                }
            }

            // 1-Tap Microphone Profiles (Shure Prologue 24L -> SM58 default!)
            sectionHeader("MIC PROFILES")
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 5), GridItem(.flexible(), spacing: 5)], spacing: 5) {
                ForEach(AudioPreset.allCases) { preset in
                    let sel = (studio.audio.activePreset == preset)
                    Button(action: { studio.audio.applyPreset(preset) }) {
                        HStack(spacing: 4) {
                            if sel { DiamondShape().fill(CyberTheme.deepInk).frame(width: 5, height: 5) }
                            Text(preset.rawValue)
                                .font(.system(size: 8.5, weight: .heavy, design: .monospaced))
                                .lineLimit(1)
                        }
                        .foregroundColor(sel ? CyberTheme.deepInk : CyberTheme.ink)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(sel ? (preset == .rawBypass ? CyberTheme.copper : CyberTheme.mint) : CyberTheme.voidBg.opacity(0.45))
                        .overlay(Rectangle().stroke(sel ? CyberTheme.mint : CyberTheme.celadon.opacity(0.26), lineWidth: 0.8))
                    }
                }
            }

            // STAGE 1: PREAMP & 24 dB/OCT RUMBLE HIGH-PASS FILTER
            sectionHeader("1 // INPUT & 24 dB/OCT HPF")
            plasmaMeter("Preamp Input Trim", value: $studio.audio.params.inputGainDb, range: -12...24, pct: false, signed: true, suffix: " dB", accent: CyberTheme.celadon, note: SaticonFieldGuide.catAudio)
            archSwitch("Steep 24 dB/oct Rumble HPF", isOn: $studio.audio.params.hpfEnabled, note: SaticonFieldGuide.audioHPF)
            if studio.audio.params.hpfEnabled {
                plasmaMeter("HPF Cutoff (Handling)", value: $studio.audio.params.hpfHz, range: 60...160, pct: false, signed: false, suffix: " Hz", accent: CyberTheme.mint, note: SaticonFieldGuide.audioHPF)
            }

            // STAGE 2: 48 kHz SPECTRAL DENOISER & HANDLING-THUMP KILLER
            sectionHeader("2 // DENOISE & THUMP KILLER")
            plasmaMeter("48 kHz Spectral Denoise", value: $studio.audio.params.denoiseAmount, range: 0...1, pct: true, accent: CyberTheme.jade, note: SaticonFieldGuide.audioDenoise)
            plasmaMeter("Handling-Thump Killer", value: $studio.audio.params.thumpKiller, range: 0...1, pct: true, accent: CyberTheme.copperGlow, note: SaticonFieldGuide.audioDenoise)
            plasmaMeter("Soft Expander Gate", value: $studio.audio.params.gateThresholdDb, range: -65...(-20), pct: false, signed: false, suffix: " dB", accent: CyberTheme.celadon, note: SaticonFieldGuide.audioDenoise)

            // STAGE 3: SM58 SCULPTING EQ + 13.5 kHz PROLOGUE HISS GUARD
            sectionHeader("3 // SM58 PARAMETRIC EQ")
            plasmaMeter("Mud Cut (260 Hz)", value: $studio.audio.params.mudCutDb, range: -8...4, pct: false, signed: true, suffix: " dB", accent: CyberTheme.copper, note: SaticonFieldGuide.audioSM58EQ)
            plasmaMeter("SM58 Presence (4.5 kHz)", value: $studio.audio.params.presenceDb, range: -3...8, pct: false, signed: true, suffix: " dB", accent: CyberTheme.mint, note: SaticonFieldGuide.audioSM58EQ)
            plasmaMeter("Air High-Shelf (9 kHz)", value: $studio.audio.params.airShelfDb, range: 0...6, pct: false, signed: true, suffix: " dB", accent: CyberTheme.jade, note: SaticonFieldGuide.audioSM58EQ)
            archSwitch("13.5 kHz Prologue Hiss Guard", isOn: $studio.audio.params.hissGuardEnabled, note: SaticonFieldGuide.audioSM58EQ)

            // STAGE 4: HARMONIC EXCITER + BROADCAST DYNAMICS + LIP-SYNC
            sectionHeader("4 // EXCITER, DYNAMICS & SYNC")
            plasmaMeter("Harmonic Air Exciter", value: $studio.audio.params.exciterMix, range: 0...1, pct: true, accent: CyberTheme.copperGlow, note: SaticonFieldGuide.audioExciter)
            plasmaMeter("Broadcast Opto Comp", value: $studio.audio.params.compAmount, range: 0...1, pct: true, accent: CyberTheme.mint, note: SaticonFieldGuide.audioDynamics)
            plasmaMeter("Dynamic De-Esser (6.5k)", value: $studio.audio.params.deEsserAmount, range: 0...1, pct: true, accent: CyberTheme.celadon, note: SaticonFieldGuide.audioDynamics)
            plasmaMeter("Lip-Sync Mic Delay", value: $studio.audio.params.syncDelayMs, range: 0...200, pct: false, signed: false, suffix: " ms", accent: CyberTheme.copper, note: SaticonFieldGuide.audioSyncDelay)
            archSwitch("Audio-Reactive Astrolabe", isOn: $studio.audio.params.reactiveAstrolabe, note: SaticonFieldGuide.catAudio)

            // STAGE 5: 2002 TOKYO / ALTIMIT OPTICAL SOUND EFFECTS
            sectionHeader("5 // 2002 OS SOUND EFFECTS")
            Text(studio.sfx.statusSummary)
                .font(.system(size: 8, weight: .bold, design: .monospaced))
                .foregroundColor(CyberTheme.celadon)
                .lineLimit(1)
            archSwitch("UI & Portal Sound Effects", isOn: $studio.sfx.enabled, note: SaticonFieldGuide.catAudio)
            archSwitch("Route SFX Into Stream & Rec", isOn: $studio.sfx.routeToStream, note: SaticonFieldGuide.catAudio)
            if studio.sfx.enabled {
                plasmaMeter("OS SFX Volume", value: $studio.sfx.volume, range: 0...1, pct: true, accent: CyberTheme.jade, note: SaticonFieldGuide.catAudio)
                HStack(spacing: 5) {
                    hairlineActionChip("TEST VORTEX", active: false, accent: CyberTheme.mint) {
                        studio.sfx.play(.blackHoleCollapse)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) {
                            studio.sfx.play(.blackHoleExpand)
                        }
                    }
                    hairlineActionChip("TEST DIR CHIME", active: false, accent: CyberTheme.copperGlow) {
                        studio.sfx.play(.directorCue)
                    }
                }
            }
        }
        .onAppear {
            studio.audio.acquireConsumer("aud_blade")
            studio.audio.refreshRouteInfo()
        }
        .onDisappear {
            studio.audio.releaseConsumer("aud_blade")
        }
    }

    // MARK: 05 — VRD-MC3 SILICON BLADE
    private var siliconBladeBody: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("SAA7115H • 10.77.0.1:12346")
                        .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                        .foregroundColor(CyberTheme.celadon)
                    Text(studio.hardware.lastCommandStatus)
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundColor(CyberTheme.mint)
                        .lineLimit(1)
                }
                Spacer()
                Button("★ GOLD") { studio.applyGoldMaster() }
                    .font(.system(size: 9, weight: .heavy, design: .monospaced))
                    .foregroundColor(CyberTheme.deepInk)
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background(CyberTheme.copper)
            }
            .padding(7)
            .background(CyberTheme.voidBg.opacity(0.55))
            .overlay(Rectangle().stroke(CyberTheme.copperDim, lineWidth: 0.75))

            archSwitch("Crystal TV-Mode PLL (0x08)", isOn: $studio.saaTVPLL, note: SaticonFieldGuide.saaPll)
                .onChange(of: studio.saaTVPLL) { _, on in
                    studio.hardware.setSAA(reg: 0x08, val: on ? 0x60 : 0x78)
                }

            archSwitch("Manual Analog PGA (0x03)", isOn: $studio.saaManualPGA, note: SaticonFieldGuide.saaPga)
                .onChange(of: studio.saaManualPGA) { _, on in
                    studio.hardware.setSAA(reg: 0x03, val: on ? 0x71 : 0x70)
                }

            saaPlasmaMeter("Analog PGA Gain (0x04)", value: $studio.saaPGAGain, range: 32...248, reg: 0x04, note: SaticonFieldGuide.saaPga)
            saaPlasmaMeter("9-Bit Brightness (0x0A)", value: $studio.saaBrightness, range: 64...192, reg: 0x0A, note: SaticonFieldGuide.catSilicon)
            saaPlasmaMeter("9-Bit Contrast (0x0B)", value: $studio.saaContrast, range: 32...127, reg: 0x0B, note: SaticonFieldGuide.catSilicon)
            saaPlasmaMeter("9-Bit Saturation (0x0C)", value: $studio.saaSaturation, range: 16...127, reg: 0x0C, note: SaticonFieldGuide.catSilicon)
            saaPlasmaMeter("9-Bit Hue (0x0D)", value: $studio.saaHue, range: 0...255, reg: 0x0D, note: SaticonFieldGuide.catSilicon)
        }
    }

    // MARK: 05 — INTERNAL RECORDING & YOUTUBE LIVE BLADE
    private var castBladeBody: some View {
        VStack(alignment: .leading, spacing: 11) {
            // Big Tactile Standalone / Simultaneous Master Record Trigger
            Button(action: { studio.toggleRecording() }) {
                HStack(spacing: 8) {
                    Circle()
                        .fill(studio.recorder.isRecording ? Color.white : CyberTheme.tally)
                        .frame(width: 9, height: 9)
                    Text(studio.recorder.isRecording
                         ? "STOP & SAVE  •  " + formatTime(studio.recorder.elapsedSeconds)
                         : "RECORD MASTER CLIP")
                        .font(.system(size: 10.5, weight: .heavy, design: .monospaced))
                }
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(studio.recorder.isRecording ? CyberTheme.tally : CyberTheme.tally.opacity(0.35))
                .overlay(Rectangle().stroke(CyberTheme.tally, lineWidth: 1))
            }

            HStack(spacing: 5) {
                DiamondShape()
                    .fill(studio.recorder.isRecording ? CyberTheme.tally : CyberTheme.mint)
                    .frame(width: 5, height: 5)
                Text(studio.recorder.statusMessage.uppercased())
                    .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                    .foregroundColor(studio.recorder.isRecording ? CyberTheme.tally : CyberTheme.mint)
                    .lineLimit(1)
            }

            // Sculptural Codec Row
            HStack(spacing: 10) {
                Text("CODEC")
                    .font(.system(size: 8.5, weight: .heavy, design: .monospaced))
                    .foregroundColor(CyberTheme.inkDim)
                ForEach(RecordCodec.allCases) { c in
                    let sel = (studio.recordCodec == c)
                    Button(action: { studio.recordCodec = c }) {
                        VStack(spacing: 2) {
                            HStack(spacing: 4) {
                                if sel { DiamondShape().fill(CyberTheme.copperGlow).frame(width: 5, height: 5) }
                                Text(c.rawValue.uppercased())
                                    .font(.system(size: 9.5, weight: sel ? .heavy : .medium, design: .monospaced))
                                    .foregroundColor(sel ? CyberTheme.copperGlow : CyberTheme.inkDim)
                            }
                            Rectangle().fill(sel ? CyberTheme.copper : Color.clear).frame(height: 1)
                        }
                    }
                }
                Spacer()
                SpecQuestionBadge(active: showFieldGuide && activeFieldNote == SaticonFieldGuide.recording) {
                    inspectNote(SaticonFieldGuide.recording)
                }
            }

            archSwitch("Mic Audio Track (AAC 192k)", isOn: $studio.recorder.includeMicAudio, note: SaticonFieldGuide.recording)
            archSwitch("Auto-Record When Going Live", isOn: $studio.recorder.autoRecordWithStream, note: SaticonFieldGuide.streaming)
            archSwitch("16:9 Pillarbox vs Native 4:3", isOn: $studio.pillarbox16x9, note: SaticonFieldGuide.recording)

            sectionHeader("YOUTUBE LIVE RTMP  (5G / WI-FI)")

            HStack(spacing: 6) {
                Button(action: { studio.toggleStreaming {} }) {
                    HStack(spacing: 6) {
                        DiamondShape()
                            .fill(studio.youtube.isStreaming ? Color.white : CyberTheme.jade)
                            .frame(width: 6, height: 6)
                        Text(studio.youtube.isStreaming ? "END LIVE STREAM" : "GO LIVE TO YOUTUBE")
                            .font(.system(size: 10, weight: .heavy, design: .monospaced))
                    }
                    .foregroundColor(studio.youtube.isStreaming ? .white : CyberTheme.jade)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(studio.youtube.isStreaming ? CyberTheme.tally : CyberTheme.jade.opacity(0.16))
                    .overlay(Rectangle().stroke(studio.youtube.isStreaming ? CyberTheme.tally : CyberTheme.jade, lineWidth: 1))
                }

                Button(action: { withAnimation { showChatSubpanel = true } }) {
                    Text("CHAT")
                        .font(.system(size: 9.5, weight: .heavy, design: .monospaced))
                        .foregroundColor(CyberTheme.copperGlow)
                        .padding(.horizontal, 10).padding(.vertical, 9)
                        .background(CyberTheme.voidBg.opacity(0.55))
                        .overlay(Rectangle().stroke(CyberTheme.copper, lineWidth: 1))
                }
            }

            Text(studio.youtube.statusText)
                .font(.system(size: 8.5, design: .monospaced))
                .foregroundColor(studio.youtube.isStreaming ? CyberTheme.tally : CyberTheme.inkDim)

            VStack(spacing: 8) {
                underlinedField("RTMP URL", text: $studio.youtube.rtmpURL, secure: false)
                underlinedField("YouTube Stream Key", text: $studio.youtube.streamKey, secure: true)
                underlinedField("Live Video ID (for Chat)", text: $studio.youtubeVideoID, secure: false)
            }

            archSwitch("Hide Feed Until Live (Static Intro)", isOn: $studio.hideFeedUntilLive, note: SaticonFieldGuide.streaming)

            Button(action: { studio.replayFeedCornerIntro() }) {
                HStack(spacing: 6) {
                    DiamondShape().fill(CyberTheme.celadon).frame(width: 5, height: 5)
                    Text("REPLAY CORNER STATIC INTRO")
                        .font(.system(size: 9, weight: .heavy, design: .monospaced))
                        .foregroundColor(CyberTheme.celadon)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 7)
                .background(CyberTheme.voidBg.opacity(0.55))
                .overlay(Rectangle().stroke(CyberTheme.celadon.opacity(0.55), lineWidth: 0.8))
            }

            archSwitch("Stream Mic Audio", isOn: $studio.youtube.includeMicAudio, note: SaticonFieldGuide.streaming)
            plasmaMeter("Stream Bitrate", value: Binding(
                get: { Float(studio.youtube.bitrateMbps) },
                set: { studio.youtube.bitrateMbps = Double($0) }
            ), range: 3...15, pct: false, suffix: " Mbps", accent: CyberTheme.tally, note: SaticonFieldGuide.streaming)
        }
    }

    // ========================================================================
    // ACTIVE BLADE ROUTER (Handles BOTH RIG Modules AND LIVE OS Content Tabs!)
    // ========================================================================
    @ViewBuilder
    private var activeBladeView: some View {
        if spineMode == .live {
            switch liveTab {
            case .dir:
                ChamferedGlassBlade(
                    code: "DIR // 02",
                    title: studio.director.isListening ? "AI DIRECTOR • LIVE" : "AI DIRECTOR",
                    accent: studio.director.isListening ? CyberTheme.mint : CyberTheme.copperGlow,
                    onClose: { closeActiveBlade() }
                ) {
                    directorBladeBody
                }
            case .net:
                ChamferedGlassBlade(
                    code: "SATICON // NET (\(studio.browser.tabs.count))",
                    title: studio.browser.activeTab.shortTabTitle,
                    accent: studio.broadcastMode.isOnAir ? CyberTheme.tally : CyberTheme.jade,
                    onClose: { closeActiveBlade() }
                ) {
                    netTerminalBladeBody
                }
            case .chat:
                ChamferedGlassBlade(
                    code: "LIVE // CHAT",
                    title: "YOUTUBE CHAT TERMINAL",
                    accent: CyberTheme.copperGlow,
                    onClose: { closeActiveBlade() }
                ) {
                    chatSubpanelView(showBackButton: false)
                }
            case .log:
                ChamferedGlassBlade(
                    code: "LOG // PAD",
                    title: "STREAM FIELD NOTES",
                    accent: CyberTheme.copper,
                    onClose: { closeActiveBlade() }
                ) {
                    logPadStandaloneBody
                }
            case .cam:
                if let mod = openModule {
                    moduleBlade(for: mod)
                }
            case .tube:
                EmptyView()
            }
        } else if let mod = openModule {
            moduleBlade(for: mod)
        }
    }

    // MARK: 02 — AI BROADCAST DIRECTOR BLADE (Duru Sans Captions + PubChem Molecules + Wikimedia Dossiers!)
    private var directorBladeBody: some View {
        VStack(spacing: 0) {
            // 1. Live Producer Bar: LISTEN | SUB STYLE (YLW / B&W / OFF) | ON-AIR (TUBE+WEB)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    Button(action: { studio.toggleDirectorListening() }) {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(studio.director.isListening ? CyberTheme.deepInk : CyberTheme.tally)
                                .frame(width: 6, height: 6)
                            Text(studio.director.isListening ? "LISTENING" : "START DIR")
                                .font(.system(size: 8.5, weight: .heavy, design: .monospaced))
                        }
                        .foregroundColor(studio.director.isListening ? CyberTheme.deepInk : CyberTheme.ink)
                        .padding(.horizontal, 7).padding(.vertical, 4.5)
                        .background(studio.director.isListening ? CyberTheme.mint : CyberTheme.tally.opacity(0.30))
                        .overlay(Rectangle().stroke(studio.director.isListening ? CyberTheme.mint : CyberTheme.tally, lineWidth: 0.8))
                    }

                    Button(action: { studio.director.cycleSubtitleStyle() }) {
                        let st = studio.director.subtitleStyle
                        Text(st.shortLabel)
                            .font(.system(size: 8.5, weight: .heavy, design: .monospaced))
                            .foregroundColor(st == .yellow ? CyberTheme.deepInk : (st == .bw ? CyberTheme.ink : CyberTheme.inkDim))
                            .padding(.horizontal, 6).padding(.vertical, 4.5)
                            .background(st == .yellow ? Color(red: 0.973, green: 0.863, blue: 0.361) : (st == .bw ? Color.black.opacity(0.85) : CyberTheme.voidBg.opacity(0.5)))
                            .overlay(Rectangle().stroke(st == .yellow ? Color(red: 0.973, green: 0.863, blue: 0.361) : CyberTheme.celadon.opacity(0.35), lineWidth: 0.8))
                    }

                    Button(action: {
                        studio.broadcastMode = (studio.broadcastMode == .tubeBlade) ? .tubeOnly : .tubeBlade
                        studio.browser.overrideCaptureWebView = studio.director.stageWebView
                    }) {
                        let onAir = studio.broadcastMode.isOnAir
                        Text(onAir ? "● ON-AIR" : "PRIVATE")
                            .font(.system(size: 8, weight: .heavy, design: .monospaced))
                            .foregroundColor(onAir ? CyberTheme.deepInk : CyberTheme.inkDim)
                            .padding(.horizontal, 6).padding(.vertical, 4.5)
                            .background(onAir ? CyberTheme.tally : CyberTheme.voidBg.opacity(0.5))
                            .overlay(Rectangle().stroke(onAir ? CyberTheme.tally : CyberTheme.celadon.opacity(0.28), lineWidth: 0.8))
                    }

                    Button(action: {
                        let all = DirectorMode.allCases
                        let idx = ((all.firstIndex(of: studio.director.mode) ?? 0) + 1) % all.count
                        studio.director.mode = all[idx]
                    }) {
                        Text(studio.director.mode.rawValue)
                            .font(.system(size: 8, weight: .heavy, design: .monospaced))
                            .foregroundColor(CyberTheme.copperGlow)
                            .padding(.horizontal, 6).padding(.vertical, 4.5)
                            .background(CyberTheme.voidBg.opacity(0.55))
                            .overlay(Rectangle().stroke(CyberTheme.copperDim, lineWidth: 0.8))
                    }

                    Button(action: {
                        let all = DirectorPacing.allCases
                        let idx = ((all.firstIndex(of: studio.director.pacing) ?? 0) + 1) % all.count
                        studio.director.pacing = all[idx]
                    }) {
                        Text(studio.director.pacing.rawValue)
                            .font(.system(size: 8, weight: .heavy, design: .monospaced))
                            .foregroundColor(CyberTheme.celadon)
                            .padding(.horizontal, 6).padding(.vertical, 4.5)
                            .background(CyberTheme.voidBg.opacity(0.55))
                            .overlay(Rectangle().stroke(CyberTheme.celadon.opacity(0.30), lineWidth: 0.8))
                    }

                    Button(action: { showGeminiKeyField.toggle() }) {
                        let hasKey = !studio.director.geminiApiKey.trimmingCharacters(in: .whitespaces).isEmpty
                        Text(hasKey ? "GEM ✓" : "KEY")
                            .font(.system(size: 8, weight: .heavy, design: .monospaced))
                            .foregroundColor(hasKey ? CyberTheme.mint : CyberTheme.inkDim)
                            .padding(.horizontal, 6).padding(.vertical, 4.5)
                            .background(CyberTheme.voidBg.opacity(0.55))
                            .overlay(Rectangle().stroke(hasKey ? CyberTheme.mint.opacity(0.6) : CyberTheme.copperDim, lineWidth: 0.8))
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
            }
            .background(CyberTheme.voidBg.opacity(0.55))

            // Optional Free Google AI Studio Gemini API Key input (collapsible)
            if showGeminiKeyField {
                HStack(spacing: 5) {
                    SecureField("Paste free Gemini AI Studio key (optional)...", text: $studio.director.geminiApiKey)
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundColor(CyberTheme.ink)
                        .padding(.horizontal, 6).padding(.vertical, 4)
                        .background(CyberTheme.voidBg.opacity(0.8))
                        .overlay(Rectangle().stroke(CyberTheme.mint.opacity(0.5), lineWidth: 0.8))
                    Button("DONE") { showGeminiKeyField = false }
                        .font(.system(size: 8, weight: .heavy, design: .monospaced))
                        .foregroundColor(CyberTheme.deepInk)
                        .padding(.horizontal, 7).padding(.vertical, 5)
                        .background(CyberTheme.mint)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
            }

            // Co-Pilot Approval Strip (only when CO-PILOT mode has a queued visual!)
            if let pending = studio.director.pendingCard {
                HStack(spacing: 6) {
                    Text("NEXT: \(pending.title.uppercased())")
                        .font(.system(size: 8.5, weight: .heavy, design: .monospaced))
                        .foregroundColor(CyberTheme.copperGlow)
                        .lineLimit(1)
                    Spacer()
                    Button("AIR") { studio.director.approvePendingCard() }
                        .font(.system(size: 8, weight: .heavy, design: .monospaced))
                        .foregroundColor(CyberTheme.deepInk)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(CyberTheme.mint)
                    Button("SKIP") { studio.director.skipPendingCard() }
                        .font(.system(size: 8, weight: .heavy, design: .monospaced))
                        .foregroundColor(CyberTheme.inkDim)
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .overlay(Rectangle().stroke(CyberTheme.copperDim, lineWidth: 0.75))
                }
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(CyberTheme.copper.opacity(0.18))
            }

            // 2. Main Visual Stage WebView (PubChem glowing molecules + Wikimedia archival plates!)
            PersistentWebViewHost(webView: studio.director.stageWebView)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.horizontal, 4)
                .padding(.top, 4)

            // 3. Manual Instant Cue Bar + Recent Visual History Filmstrip
            HStack(spacing: 4) {
                TextField("Pull up molecule / person / place...", text: $studio.director.manualQuery)
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundColor(CyberTheme.ink)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .onSubmit { studio.director.triggerManualCue(studio.director.manualQuery) }
                    .padding(.horizontal, 6).padding(.vertical, 4)
                    .background(CyberTheme.voidBg.opacity(0.75))
                    .overlay(Rectangle().stroke(CyberTheme.copperDim, lineWidth: 0.8))
                Button("CUE") { studio.director.triggerManualCue(studio.director.manualQuery) }
                    .font(.system(size: 8, weight: .heavy, design: .monospaced))
                    .foregroundColor(CyberTheme.deepInk)
                    .padding(.horizontal, 7).padding(.vertical, 5)
                    .background(CyberTheme.copperGlow)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)

            if !studio.director.history.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(studio.director.history) { card in
                            let isCur = (studio.director.activeCard?.id == card.id)
                            Button(action: { studio.director.selectHistoryCard(card) }) {
                                Text(card.title.uppercased())
                                    .font(.system(size: 7.5, weight: .heavy, design: .monospaced))
                                    .foregroundColor(isCur ? CyberTheme.deepInk : CyberTheme.celadon)
                                    .lineLimit(1)
                                    .padding(.horizontal, 6).padding(.vertical, 3)
                                    .background(isCur ? CyberTheme.mint : CyberTheme.voidBg.opacity(0.6))
                                    .overlay(Rectangle().stroke(isCur ? CyberTheme.mint : CyberTheme.copperDim, lineWidth: 0.7))
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 5)
                }
            }
        }
    }

    // MARK: 06 — VERDANT MULTI-TAB WEB OS (Dynamic + / × Tabs, YouTube Inline Video, Desktop Mode, Zoom!)
    private var netTerminalBladeBody: some View {
        let tab = studio.browser.activeTab
        let urlBinding = Binding<String>(
            get: { studio.browser.activeTab.urlInput },
            set: { studio.browser.activeTab.urlInput = $0 }
        )

        return VStack(spacing: 0) {
            // 1. Dynamic Multi-Tab Strip ([ ◈ YOUTUBE × ]  [ ◈ VERDANT // NET × ]  [ + ])
            HStack(spacing: 4) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(Array(studio.browser.tabs.enumerated()), id: \.element.id) { idx, t in
                            let isCur = (idx == studio.browser.activeTabIndex)
                            HStack(spacing: 4) {
                                Button(action: {
                                    if !isCur {
                                        studio.sfx.play(.subBladeOpen)
                                        studio.browser.selectTab(index: idx)
                                    }
                                }) {
                                    HStack(spacing: 4) {
                                        DiamondShape()
                                            .fill(isCur ? CyberTheme.mint : CyberTheme.copperDim)
                                            .frame(width: 5, height: 5)
                                        Text(t.shortTabTitle)
                                            .font(.system(size: 8, weight: isCur ? .heavy : .semibold, design: .monospaced))
                                            .foregroundColor(isCur ? CyberTheme.ink : CyberTheme.inkDim)
                                            .lineLimit(1)
                                    }
                                }

                                Button(action: {
                                    studio.browser.closeTab(id: t.id)
                                }) {
                                    Text("×")
                                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                                        .foregroundColor(isCur ? CyberTheme.copperGlow : CyberTheme.inkDim.opacity(0.75))
                                        .frame(width: 14, height: 14)
                                }
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 4)
                            .background(isCur ? CyberTheme.jade.opacity(0.20) : CyberTheme.voidBg.opacity(0.60))
                            .overlay(Rectangle().stroke(isCur ? CyberTheme.mint.opacity(0.85) : CyberTheme.celadon.opacity(0.22), lineWidth: 0.8))
                        }
                    }
                }

                // + Add New Tab button (spawns VERDANT // NET launch portal!)
                Button(action: {
                    studio.browser.addTab(url: nil, select: true)
                }) {
                    Text("+")
                        .font(.system(size: 12, weight: .black, design: .monospaced))
                        .foregroundColor(CyberTheme.deepInk)
                        .frame(width: 24, height: 22)
                        .background(CyberTheme.mint)
                }
            }
            .padding(.horizontal, 8)
            .padding(.top, 5)
            .padding(.bottom, 4)
            .background(CyberTheme.voidBg.opacity(0.65))

            // 2. Full Navigation + Smart Address / Google Search Bar (◂ ▸ ↻ ⌂ [ URL / Search × ] GO)
            HStack(spacing: 3) {
                Button(action: { tab.goBack() }) {
                    Text("◂")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundColor(tab.canGoBack ? CyberTheme.celadon : CyberTheme.inkDim.opacity(0.32))
                        .frame(width: 20, height: 24)
                }
                Button(action: { tab.goForward() }) {
                    Text("▸")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundColor(tab.canGoForward ? CyberTheme.celadon : CyberTheme.inkDim.opacity(0.32))
                        .frame(width: 20, height: 24)
                }
                Button(action: { tab.reloadOrStop() }) {
                    Text(tab.isLoading ? "✕" : "↻")
                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                        .foregroundColor(tab.isLoading ? CyberTheme.tally : CyberTheme.copperGlow)
                        .frame(width: 20, height: 24)
                }
                Button(action: { tab.loadVerdantStartPortal() }) {
                    Image(systemName: "house")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundColor(CyberTheme.jade)
                        .frame(width: 20, height: 24)
                }

                HStack(spacing: 3) {
                    TextField("Search Google or enter URL...", text: urlBinding)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(CyberTheme.ink)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .keyboardType(.webSearch)
                        .submitLabel(.go)
                        .onSubmit { tab.navigate(to: tab.urlInput) }

                    if !tab.urlInput.isEmpty {
                        Button(action: { tab.urlInput = "" }) {
                            Text("×")
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .foregroundColor(CyberTheme.inkDim)
                        }
                    }
                }
                .padding(.horizontal, 6).padding(.vertical, 4)
                .background(CyberTheme.voidBg.opacity(0.80))
                .overlay(Rectangle().stroke(CyberTheme.copperDim, lineWidth: 0.8))

                Button(action: { tab.navigate(to: tab.urlInput) }) {
                    Text("GO")
                        .font(.system(size: 8.5, weight: .heavy, design: .monospaced))
                        .foregroundColor(CyberTheme.deepInk)
                        .padding(.horizontal, 7).padding(.vertical, 5)
                        .background(CyberTheme.jade)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)

            // 3. Compact OS Utility & Bookmarks Strip (Air Mode · DESK · Zoom · CRT · Wide · Bookmarks)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(OSBroadcastMode.allCases) { m in
                        let sel = (studio.broadcastMode == m)
                        let col: Color = m.isOnAir ? CyberTheme.tally : CyberTheme.mint
                        Button(action: {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                studio.broadcastMode = m
                            }
                        }) {
                            HStack(spacing: 3) {
                                if sel && m.isOnAir {
                                    Circle().fill(Color.white).frame(width: 4.5, height: 4.5)
                                }
                                Text(m.shortLabel)
                                    .font(.system(size: 7.5, weight: .heavy, design: .monospaced))
                            }
                            .foregroundColor(sel ? (m.isOnAir ? .white : CyberTheme.deepInk) : CyberTheme.inkDim)
                            .padding(.horizontal, 5.5).padding(.vertical, 3.5)
                            .background(sel ? col : CyberTheme.voidBg.opacity(0.55))
                            .overlay(Rectangle().stroke(sel ? col : CyberTheme.celadon.opacity(0.24), lineWidth: 0.75))
                        }
                    }

                    Button(action: { tab.toggleDesktopMode() }) {
                        Text(tab.isDesktopMode ? "DESK" : "MOB")
                            .font(.system(size: 7.5, weight: .heavy, design: .monospaced))
                            .foregroundColor(tab.isDesktopMode ? CyberTheme.deepInk : CyberTheme.copperGlow)
                            .padding(.horizontal, 5.5).padding(.vertical, 3.5)
                            .background(tab.isDesktopMode ? CyberTheme.copperGlow : CyberTheme.voidBg.opacity(0.55))
                            .overlay(Rectangle().stroke(CyberTheme.copperDim, lineWidth: 0.75))
                    }

                    Button(action: { tab.adjustZoom(delta: -0.1) }) {
                        Text("A−")
                            .font(.system(size: 7.5, weight: .bold, design: .monospaced))
                            .foregroundColor(CyberTheme.celadon)
                            .padding(.horizontal, 5).padding(.vertical, 3.5)
                            .background(CyberTheme.voidBg.opacity(0.55))
                            .overlay(Rectangle().stroke(CyberTheme.celadon.opacity(0.26), lineWidth: 0.7))
                    }
                    Button(action: { tab.adjustZoom(delta: 0.1) }) {
                        Text("A+")
                            .font(.system(size: 7.5, weight: .bold, design: .monospaced))
                            .foregroundColor(CyberTheme.celadon)
                            .padding(.horizontal, 5).padding(.vertical, 3.5)
                            .background(CyberTheme.voidBg.opacity(0.55))
                            .overlay(Rectangle().stroke(CyberTheme.celadon.opacity(0.26), lineWidth: 0.7))
                    }

                    Button(action: { tab.botanicalWebTint.toggle() }) {
                        Text("CRT")
                            .font(.system(size: 7.5, weight: .heavy, design: .monospaced))
                            .foregroundColor(tab.botanicalWebTint ? CyberTheme.deepInk : CyberTheme.jade)
                            .padding(.horizontal, 5.5).padding(.vertical, 3.5)
                            .background(tab.botanicalWebTint ? CyberTheme.jade : CyberTheme.voidBg.opacity(0.55))
                            .overlay(Rectangle().stroke(CyberTheme.jade.opacity(0.6), lineWidth: 0.75))
                    }

                    if studio.broadcastMode.isOnAir {
                        Button(action: {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                studio.previewProgramOutput.toggle()
                            }
                        }) {
                            Text(studio.previewProgramOutput ? "PGM ON" : "PGM")
                                .font(.system(size: 7.5, weight: .heavy, design: .monospaced))
                                .foregroundColor(studio.previewProgramOutput ? .white : CyberTheme.tally)
                                .padding(.horizontal, 5.5).padding(.vertical, 3.5)
                                .background(studio.previewProgramOutput ? CyberTheme.tally : CyberTheme.voidBg.opacity(0.55))
                                .overlay(Rectangle().stroke(CyberTheme.tally, lineWidth: 0.75))
                        }
                    }

                    // 1-Tap Local Width Cycle: BIG DEFAULT (46%) <-> WIDE (58%) <-> FULL (80% when feed hidden!)
                    Button(action: {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                            if landscapeBladeRatio < 0.52 {
                                landscapeBladeRatio = 0.58
                            } else if !studio.isFeedRevealed && landscapeBladeRatio < 0.72 {
                                landscapeBladeRatio = 0.80
                            } else {
                                landscapeBladeRatio = 0.46
                            }
                        }
                    }) {
                        Text(landscapeBladeRatio > 0.68 ? "⇄ STD" : (landscapeBladeRatio > 0.52 ? "⇄ FULL" : "⇄ WIDE"))
                            .font(.system(size: 7.5, weight: .heavy, design: .monospaced))
                            .foregroundColor(CyberTheme.copperGlow)
                            .padding(.horizontal, 5.5).padding(.vertical, 3.5)
                            .background(CyberTheme.voidBg.opacity(0.55))
                            .overlay(Rectangle().stroke(CyberTheme.copperDim, lineWidth: 0.75))
                    }

                    Rectangle().fill(CyberTheme.copperDim).frame(width: 1, height: 14).padding(.horizontal, 2)

                    ForEach(studio.browser.bookmarks) { bm in
                        Button(action: { tab.navigate(to: bm.url) }) {
                            Text(bm.label)
                                .font(.system(size: 7.5, weight: .heavy, design: .monospaced))
                                .foregroundColor(CyberTheme.celadon)
                                .padding(.horizontal, 6).padding(.vertical, 3.5)
                                .background(CyberTheme.voidBg.opacity(0.55))
                                .overlay(Rectangle().stroke(CyberTheme.celadon.opacity(0.26), lineWidth: 0.7))
                        }
                    }

                    SpecQuestionBadge(active: showFieldGuide && activeFieldNote == SaticonFieldGuide.catNet) {
                        inspectNote(SaticonFieldGuide.catNet)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
            }
            .background(CyberTheme.voidBg.opacity(0.45))

            // Live luminous mint loading progress hairline
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Rectangle().fill(CyberTheme.copperDim.opacity(0.35))
                    if tab.isLoading {
                        Rectangle()
                            .fill(CyberTheme.mint)
                            .frame(width: max(12, g.size.width * CGFloat(tab.loadProgress)))
                            .animation(.easeOut(duration: 0.15), value: tab.loadProgress)
                    }
                }
            }
            .frame(height: 1.8)

            // 4. Live Persistent WebView (YouTube inline video, full cookies, smooth multi-tab swapping!)
            PersistentWebViewHost(webView: tab.webView)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(3)
        }
    }

    private var logPadStandaloneBody: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("// STREAM LOG PAD  (PRIVATE SCRATCHPAD — AUTO-SAVED)")
                .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                .foregroundColor(CyberTheme.copperGlow)
                .padding(.horizontal, 8)
                .padding(.top, 8)

            TextEditor(text: $studio.browser.logPadText)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundColor(CyberTheme.ink)
                .scrollContentBackground(.hidden)
                .background(CyberTheme.voidBg.opacity(0.65))
                .overlay(Rectangle().stroke(CyberTheme.copperDim, lineWidth: 0.8))
                .padding(8)
        }
    }

    private func chatSubpanelView(showBackButton: Bool = true) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                if showBackButton {
                    Button(action: { withAnimation { showChatSubpanel = false } }) {
                        Text("◂ BACK")
                            .font(.system(size: 9, weight: .heavy, design: .monospaced))
                            .foregroundColor(CyberTheme.copperGlow)
                            .padding(.horizontal, 8).padding(.vertical, 5)
                            .overlay(Rectangle().stroke(CyberTheme.copperDim, lineWidth: 0.85))
                    }
                }
                underlinedField("YouTube Live Video ID or URL", text: $studio.youtubeVideoID, secure: false)
            }
            .padding(.horizontal, 8)
            .padding(.top, 8)

            if studio.youtubeVideoID.trimmingCharacters(in: .whitespaces).isEmpty {
                Spacer()
                Text("PASTE LIVE VIDEO ID ABOVE\nTO MONITOR CHAT IN MARGIN")
                    .font(.system(size: 9.5, design: .monospaced))
                    .foregroundColor(CyberTheme.inkDim)
                    .multilineTextAlignment(.center)
                Spacer()
            } else {
                YouTubeChatWebView(videoIDOrURL: studio.youtubeVideoID)
                    .overlay(Rectangle().stroke(CyberTheme.copperDim, lineWidth: 0.8))
                    .padding([.horizontal, .bottom], 8)
            }
        }
    }

    // ========================================================================
    // HELPER BUILDERS
    // ========================================================================
    private func sectionHeader(_ title: String) -> some View {
        HStack(spacing: 6) {
            Text("// " + title)
                .font(.system(size: 8.5, weight: .heavy, design: .monospaced))
                .tracking(0.8)
                .foregroundColor(CyberTheme.copper)
            Rectangle().fill(CyberTheme.copperDim).frame(height: 0.7)
        }
        .padding(.top, 2)
    }

    private func hairlineActionChip(_ title: String, active: Bool, accent: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 8.5, weight: .heavy, design: .monospaced))
                .foregroundColor(active ? CyberTheme.deepInk : CyberTheme.ink)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .background(active ? accent : CyberTheme.voidBg.opacity(0.45))
                .overlay(Rectangle().stroke(active ? accent : CyberTheme.celadon.opacity(0.28), lineWidth: 0.85))
        }
    }

    private func presetChip(_ title: String, id: String, accent: Color, action: @escaping () -> Void) -> some View {
        let sel = (studio.activePreset == id)
        return Button(action: action) {
            HStack(spacing: 4) {
                if sel {
                    DiamondShape().fill(CyberTheme.deepInk).frame(width: 5, height: 5)
                }
                Text(title)
                    .font(.system(size: 9, weight: .heavy, design: .monospaced))
                    .lineLimit(1)
            }
            .foregroundColor(sel ? CyberTheme.deepInk : CyberTheme.ink)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6.5)
            .background(sel ? accent : CyberTheme.voidBg.opacity(0.45))
            .overlay(Rectangle().stroke(sel ? accent : CyberTheme.celadon.opacity(0.26), lineWidth: 0.85))
        }
    }

    private func archSwitch(_ label: String, isOn: Binding<Bool>, note: FieldNote) -> some View {
        ArchitecturalSwitch(
            label: label,
            isOn: isOn,
            isNoteActive: showFieldGuide && activeFieldNote == note,
            onInspect: { inspectNote(note) }
        )
    }

    private func plasmaMeter(
        _ label: String,
        value: Binding<Float>,
        range: ClosedRange<Float>,
        pct: Bool,
        signed: Bool = false,
        suffix: String = "",
        accent: Color,
        note: FieldNote
    ) -> some View {
        SegmentedPlasmaMeter(
            label: label,
            value: value,
            range: range,
            pct: pct,
            signed: signed,
            suffix: suffix,
            accent: accent,
            isNoteActive: showFieldGuide && activeFieldNote == note,
            onInspect: { inspectNote(note) }
        )
    }

    private func saaPlasmaMeter(_ label: String, value: Binding<Double>, range: ClosedRange<Double>, reg: UInt8, note: FieldNote) -> some View {
        let floatBinding = Binding<Float>(
            get: { Float(value.wrappedValue) },
            set: { newV in
                let rounded = Double(Int(round(newV)))
                if rounded != value.wrappedValue {
                    value.wrappedValue = rounded
                    studio.hardware.setSAA(reg: reg, val: UInt8(Int(rounded) & 0xFF))
                }
            }
        )
        return SegmentedPlasmaMeter(
            label: label,
            value: floatBinding,
            range: Float(range.lowerBound)...Float(range.upperBound),
            pct: false,
            signed: false,
            suffix: "",
            accent: CyberTheme.celadon,
            isNoteActive: showFieldGuide && activeFieldNote == note,
            onInspect: { inspectNote(note) }
        )
    }

    private func underlinedField(_ placeholder: String, text: Binding<String>, secure: Bool) -> some View {
        VStack(spacing: 3) {
            Group {
                if secure {
                    SecureField(placeholder, text: text)
                } else {
                    TextField(placeholder, text: text)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                }
            }
            .font(.system(size: 10, design: .monospaced))
            .foregroundColor(CyberTheme.ink)
            .padding(.horizontal, 4).padding(.vertical, 3)

            Rectangle().fill(CyberTheme.copper.opacity(0.60)).frame(height: 0.85)
        }
    }

    private func telemetryRow(_ key: String, _ val: String, color: Color) -> some View {
        HStack(spacing: 6) {
            Text(key)
                .font(.system(size: 8, weight: .heavy, design: .monospaced))
                .foregroundColor(CyberTheme.inkDim)
                .frame(width: 28, alignment: .leading)
            Text(val)
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .foregroundColor(color)
                .lineLimit(1)
        }
    }

    private func formatTime(_ secs: Int) -> String {
        String(format: "%02d:%02d", secs / 60, secs % 60)
    }
}
