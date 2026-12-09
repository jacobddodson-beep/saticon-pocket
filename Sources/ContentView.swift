import Combine
import Foundation
import Metal
import SwiftUI
import UniformTypeIdentifiers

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
    private var cancellables = Set<AnyCancellable>()

    @Published var uniforms = SaticonUniforms()
    @Published var spanRateMode: SpanRateMode = .auto60p
    @Published var spanComputeTarget: SpanComputeTarget = .ane {
        didSet { engine?.spanEngine.setComputeTarget(spanComputeTarget) }
    }
    @Published var broadcastMode: OSBroadcastMode = .tubeOnly {
        didSet {
            browser.setLiveCapture(enabled: broadcastMode.isOnAir, engine: engine)
        }
    }
    @Published var osCrtScanlines: Float = 0.35
    @Published var activePreset: String = "gold"
    @Published var pillarbox16x9: Bool = false {
        didSet { uniforms.outWidth = pillarbox16x9 ? 1920 : 1440 }
    }
    @Published var recordCodec: RecordCodec = .hevc10
    @Published var loadedLutName: String = "None"
    @Published var youtubeVideoID: String = ""
    @Published var showGuides: Bool = false

    // Live output render & A19 Pro telemetry (updated 1 Hz)
    @Published var renderFps: Double = 0.0
    @Published var aneMs: Double = 0.0
    @Published var aneModeSummary: String = "ANE READY"
    @Published var droppedFrames: Int = 0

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
        renderFps > 0.1 ? renderFps : receiver.fps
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
        broadcastMode.isOnAir ? 1920 : Int(uniforms.outWidth)
    }

    init() {
        let dev = engine?.device ?? MTLCreateSystemDefaultDevice()!
        self.previewCoordinator = MetalPreviewCoordinator(device: dev)
        previewCoordinator.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        receiver.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        hardware.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        recorder.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        youtube.objectWillChange.sink  { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        browser.objectWillChange.sink  { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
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

            let u = self.uniforms
            let mode = self.spanRateMode
            var comp = OSCompositorUniforms()
            comp.mode = Int32(self.broadcastMode.rawValue)
            comp.crtScanlines = self.osCrtScanlines
            comp.isRecording = self.recorder.isRecording ? 1 : 0

            let outFrames: [CVPixelBuffer] = renderY.withUnsafeBytes { yp in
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

            for (fieldIdx, pb) in outFrames.enumerated() {
                self.previewCoordinator.submit(pb)
                self.recorder.append(pixelBuffer: pb, fieldOffset: fieldIdx)
                self.youtube.append(pixelBuffer: pb, fieldOffset: fieldIdx)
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

                let ms = eng.spanEngine.avgInferenceMs
                let hz = eng.asyncNeuralHz
                let label = eng.spanEngine.computeLabel
                let summary: String
                if !eng.spanEngine.isReady {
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
                    self.aneModeSummary = summary
                    self.droppedFrames = drops
                }
            }
        }
    }

    func toggleRecording() {
        if recorder.isRecording {
            recorder.stopRecording()
        } else {
            recorder.startRecording(
                width: activeOutputWidth,
                height: Int(uniforms.outHeight),
                codec: recordCodec
            )
        }
    }

    func toggleStreaming(openCastDrawerIfEmpty: () -> Void) {
        if youtube.isStreaming {
            youtube.stopStream()
            if recorder.autoRecordWithStream && recorder.isRecording {
                recorder.stopRecording()
            }
        } else if youtube.streamKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            openCastDrawerIfEmpty()
        } else {
            youtube.startStream(
                width: activeOutputWidth,
                height: Int(uniforms.outHeight)
            )
            if recorder.autoRecordWithStream && !recorder.isRecording {
                recorder.startRecording(
                    width: activeOutputWidth,
                    height: Int(uniforms.outHeight),
                    codec: recordCodec
                )
            }
        }
    }

    func toggleDemo() {
        let next = !receiver.demoMode
        receiver.setDemoMode(next)
        if !next && !receiver.isReceivingLive {
            previewCoordinator.clear()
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

    @State private var openModule: RigModule? = nil
    @State private var showFieldGuide: Bool = false
    @State private var activeFieldNote: FieldNote = SaticonFieldGuide.overview
    @State private var zoomScale: CGFloat = 1.0
    @State private var isFullScreen: Bool = false
    @State private var showFullScreenControls: Bool = true
    @State private var showAdvancedComb: Bool = false
    @State private var showChatSubpanel: Bool = false
    @State private var showLutPicker: Bool = false

    private var feedAspect: CGFloat {
        (studio.pillarbox16x9 || studio.broadcastMode.isOnAir) ? (16.0 / 9.0) : (4.0 / 3.0)
    }

    var body: some View {
        GeometryReader { geo in
            let isLandscape = geo.size.width > geo.size.height

            ZStack {
                if isFullScreen {
                    fullScreenMonitorLayout(size: geo.size)
                } else {
                    BotanicalAtmosphereView(isLive: studio.previewCoordinator.hasFrame)

                    if isLandscape {
                        landscapeOpticalLayout(size: geo.size)
                    } else {
                        portraitOpticalLayout(size: geo.size)
                    }
                }
            }
            .statusBarHidden(isLandscape || isFullScreen)
        }
        .preferredColorScheme(.dark)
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

    // MARK: - Module Selection & Swipe Cycling
    private func selectModule(_ mod: RigModule) {
        withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
            if openModule == mod {
                openModule = nil
            } else {
                openModule = mod
                activeFieldNote = mod.defaultNote
                showChatSubpanel = false
            }
        }
    }

    private func stepModule(delta: Int) {
        let all = RigModule.allCases
        let currentIdx = openModule.flatMap { all.firstIndex(of: $0) } ?? (delta > 0 ? -1 : all.count)
        let nextIdx = (currentIdx + delta + all.count) % all.count
        withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
            openModule = all[nextIdx]
            activeFieldNote = all[nextIdx].defaultNote
            showChatSubpanel = false
        }
    }

    private func inspectNote(_ note: FieldNote) {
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
    // LANDSCAPE LAYOUT — Luminous Vertical Spine + Chamfered Blade (Left),
    //                    100% Pure 4:3 Pinch-to-Zoom Feed (Center),
    //                    Kinetic Astrolabe OR Opposite-Side Spec Plate (Right)!
    // ========================================================================
    private func landscapeOpticalLayout(size: CGSize) -> some View {
        let hasBlade = (openModule != nil)
        let isNetOpen = (openModule == .net)
        let bladeW: CGFloat = isNetOpen
            ? min(490, size.width * 0.52)
            : (showFieldGuide ? min(234, size.width * 0.25) : min(258, size.width * 0.29))
        let rightW: CGFloat = showFieldGuide ? min(214, size.width * 0.23) : (isNetOpen ? 86 : (hasBlade ? 104 : 156))

        return HStack(spacing: 0) {
            // LEFT WING: Floating Diamond Spine Rail + Optional Chamfered Frosted Blade
            HStack(spacing: 4) {
                landscapeVerticalSpine
                    .frame(width: 66)
                    .padding(.vertical, 14)
                    .padding(.leading, 8)

                if let mod = openModule {
                    moduleBlade(for: mod)
                        .frame(width: bladeW)
                        .padding(.vertical, 16)
                        .transition(.move(edge: .leading).combined(with: .opacity))
                }
            }

            // CENTER: 100% UNCLUTTERED, PINCH-TO-ZOOM 4:3 TUBE FEED
            Spacer(minLength: 6)
            unclutteredViewfinder(isLandscape: true)
                .aspectRatio(feedAspect, contentMode: .fit)
                .frame(maxHeight: size.height - 26)
                .padding(.vertical, 13)
            Spacer(minLength: 6)

            // RIGHT WING (Opposite Side of Feed!): Kinetic Astrolabe OR Editorial Spec Plate
            Group {
                if showFieldGuide {
                    EditorialSpecPlate(note: activeFieldNote) {
                        withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
                            showFieldGuide = false
                        }
                    }
                    .padding(.vertical, 16)
                    .padding(.trailing, 12)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                } else {
                    landscapeRightAstrolabeWing(compact: hasBlade)
                        .padding(.vertical, 16)
                        .padding(.trailing, 14)
                }
            }
            .frame(width: rightW)
        }
    }

    /// Floating Vertical Luminous Spine (zero clunky boxes! Swipe up/down or tap!)
    private var landscapeVerticalSpine: some View {
        ZStack(alignment: .leading) {
            // Razor-thin vertical celadon spine
            Rectangle()
                .fill(CyberTheme.celadon.opacity(0.28))
                .frame(width: 1)
                .padding(.vertical, 18)
                .padding(.leading, 18)

            VStack(alignment: .leading, spacing: 0) {
                Text("SATICON // 83")
                    .font(.system(size: 7.5, weight: .heavy, design: .monospaced))
                    .foregroundColor(CyberTheme.copper)
                    .lineLimit(1)
                    .padding(.bottom, 6)

                Spacer(minLength: 4)

                VStack(alignment: .leading, spacing: 14) {
                    ForEach(RigModule.allCases) { mod in
                        let sel = (openModule == mod)
                        Button(action: { selectModule(mod) }) {
                            ZStack(alignment: .leading) {
                                if sel {
                                    // Glowing horizontal selection beam extending into the blade!
                                    Rectangle()
                                        .fill(CyberTheme.mint.opacity(0.82))
                                        .frame(width: 60, height: 1)
                                        .offset(x: 2)
                                }
                                HStack(spacing: 8) {
                                    ZStack {
                                        if sel {
                                            Text(mod.indexCode)
                                                .font(.system(size: 7.5, weight: .bold, design: .monospaced))
                                                .foregroundColor(CyberTheme.copperGlow)
                                                .offset(x: -14, y: -11)
                                        }
                                        DiamondShape()
                                            .fill(sel ? CyberTheme.mint : CyberTheme.deepInk)
                                            .frame(width: sel ? 12 : 8, height: sel ? 12 : 8)
                                            .overlay(
                                                DiamondShape().stroke(sel ? CyberTheme.pearl : CyberTheme.copper, lineWidth: 1)
                                            )
                                    }
                                    .frame(width: 14)
                                    .padding(.leading, 11)

                                    Text(mod.rawValue)
                                        .font(.system(size: sel ? 10 : 9, weight: sel ? .heavy : .semibold, design: .monospaced))
                                        .foregroundColor(sel ? CyberTheme.mint : CyberTheme.ink.opacity(0.76))
                                }
                            }
                            .frame(height: 22)
                            .contentShape(Rectangle())
                        }
                    }
                }
                .gesture(
                    DragGesture(minimumDistance: 20)
                        .onEnded { val in
                            if val.translation.height < -20 { stepModule(delta: 1) }
                            else if val.translation.height > 20 { stepModule(delta: -1) }
                        }
                )

                Spacer(minLength: 8)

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
                        .padding(.leading, 10)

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

    /// Serene Right Dark Wing: Whispered giant '83' + Kinetic 360° Saticon Astrolabe + minimal floating type!
    private func landscapeRightAstrolabeWing(compact: Bool) -> some View {
        ZStack {
            // Whispered giant architectural '83' floating behind telemetry
            if !compact {
                Text("83")
                    .font(.system(size: 108, weight: .ultraLight))
                    .foregroundColor(CyberTheme.celadon.opacity(0.08))
                    .offset(x: 4, y: -56)
                    .allowsHitTesting(false)
            }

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
                     ? String(format: "%@ %.1fms • %@", studio.engine?.spanEngine.computeLabel ?? "ANE", studio.aneMs, studio.hardware.usbEthernetConnected ? studio.hardware.usbLocalIP : "WAIT")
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

                // Kinetic 360° Saticon Pickup Tube Deflection Astrolabe
                SaticonAstrolabeView(
                    isLive: studio.previewCoordinator.hasFrame,
                    isRecording: studio.recorder.isRecording,
                    accent: studio.uniforms.spanEnabled != 0 ? CyberTheme.jade : CyberTheme.copper
                )
                .frame(width: compact ? 84 : 126, height: compact ? 84 : 126)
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
                    Text("3.579545 MHz // VK-C830")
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

                    Button(action: { studio.cycleOpticalMode() }) {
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

            // 2. Pure 4:3 (or 16:9 ON-AIR OS) Pinch-to-Zoom Feed — docks compactly when NET browser is open!
            unclutteredViewfinder(isLandscape: false)
                .aspectRatio(feedAspect, contentMode: .fit)
                .frame(maxWidth: .infinity, maxHeight: openModule == .net ? 168 : .infinity)
                .padding(.horizontal, 12)

            // 3. Horizontal Luminous Swipeable Diamond Spine
            portraitHorizontalSpine
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .padding(.bottom, 10)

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

            // 5. Chamfered Frosted Module Blade OR Serene Botanical Resting Deck
            if let mod = openModule {
                moduleBlade(for: mod)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 18)
                    .transition(.opacity)
                    .gesture(
                        DragGesture(minimumDistance: 36)
                            .onEnded { val in
                                if abs(val.translation.width) > abs(val.translation.height) * 1.4 {
                                    if val.translation.width < -36 { stepModule(delta: 1) }
                                    else if val.translation.width > 36 { stepModule(delta: -1) }
                                }
                            }
                    )
            } else {
                portraitRestingConservatoryDeck
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 18)
            }
        }
    }

    private var portraitTopBar: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("SATICON // 83")
                    .font(.system(size: 11, weight: .heavy, design: .monospaced))
                    .tracking(1.0)
                    .foregroundColor(CyberTheme.copperGlow)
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

            Button(action: { studio.cycleOpticalMode() }) {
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
                    if showFieldGuide && openModule == nil {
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
            Rectangle()
                .fill(CyberTheme.celadon.opacity(0.30))
                .frame(height: 1)
                .offset(y: -8)

            HStack(spacing: 0) {
                ForEach(RigModule.allCases) { mod in
                    let sel = (openModule == mod)
                    Button(action: { selectModule(mod) }) {
                        VStack(spacing: 6) {
                            DiamondShape()
                                .fill(sel ? CyberTheme.mint : CyberTheme.deepInk)
                                .frame(width: sel ? 13 : 8, height: sel ? 13 : 8)
                                .overlay(
                                    DiamondShape().stroke(sel ? CyberTheme.pearl : CyberTheme.copper, lineWidth: 1)
                                )
                            Text(mod.rawValue)
                                .font(.system(size: 9.5, weight: sel ? .heavy : .semibold, design: .monospaced))
                                .foregroundColor(sel ? CyberTheme.mint : CyberTheme.inkDim)
                        }
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                    }
                }
            }
        }
        .gesture(
            DragGesture(minimumDistance: 20)
                .onEnded { val in
                    if val.translation.width < -20 { stepModule(delta: 1) }
                    else if val.translation.width > 20 { stepModule(delta: -1) }
                }
        )
    }

    private var portraitRestingConservatoryDeck: some View {
        VStack(spacing: 14) {
            Spacer(minLength: 4)

            HStack(spacing: 16) {
                SaticonAstrolabeView(
                    isLive: studio.previewCoordinator.hasFrame,
                    isRecording: studio.recorder.isRecording,
                    accent: studio.uniforms.spanEnabled != 0 ? CyberTheme.jade : CyberTheme.copper
                )
                .frame(width: 96, height: 96)

                VStack(alignment: .leading, spacing: 6) {
                    Text("OPTICAL BUS // READY")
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

                Button(action: { studio.toggleStreaming { selectModule(.cast) } }) {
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
    // UNCLUTTERED 4:3 VIEWFINDER (Zero Clutter + Pinch-to-Zoom + Brackets!)
    // ========================================================================
    private func unclutteredViewfinder(isLandscape: Bool) -> some View {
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

            if !studio.previewCoordinator.hasFrame {
                VStack(spacing: 12) {
                    SaticonAstrolabeView(isLive: false, isRecording: false, accent: CyberTheme.jade)
                        .frame(width: isLandscape ? 88 : 74, height: isLandscape ? 88 : 74)

                    Text("SATICON // 1983")
                        .font(.system(size: 12, weight: .black, design: .monospaced))
                        .tracking(2.2)
                        .foregroundColor(CyberTheme.ink)

                    Text(studio.hardware.usbEthernetConnected
                         ? "VRD-MC3 LINKED (\(studio.hardware.usbLocalIP)) • WAITING FOR DIRECT PRINT VIDEO"
                         : "CONNECT SONY VRD-MC3 (USB-C) & START DIRECT PRINT")
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundColor(CyberTheme.inkDim)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 20)

                    Button(action: { studio.toggleDemo() }) {
                        HStack(spacing: 6) {
                            DiamondShape().fill(CyberTheme.mint).frame(width: 6, height: 6)
                            Text("SIGNAL GENERATOR")
                        }
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(CyberTheme.ink)
                        .padding(.horizontal, 14).padding(.vertical, 7)
                        .background(CyberTheme.glass)
                        .overlay(Rectangle().stroke(CyberTheme.copper, lineWidth: 1))
                    }
                }
                .padding(16)
            }
        }
        .background(Color.black)
        .overlay(ViewfinderBracketsOverlay(isTallyActive: studio.isLiveOrRec))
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
            case .silicon: return CyberTheme.copper
            case .cast:    return studio.isLiveOrRec ? CyberTheme.tally : CyberTheme.copper
            case .net:     return studio.broadcastMode.isOnAir ? CyberTheme.tally : CyberTheme.jade
            }
        }()

        return ChamferedGlassBlade(
            code: mod.windowCode,
            title: mod.windowTitle,
            accent: accent,
            onClose: {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                    openModule = nil
                }
            }
        ) {
            if mod == .net {
                netTerminalBladeBody
            } else if mod == .cast && showChatSubpanel {
                chatSubpanelView
            } else {
                BotanicalScrollView {
                    VStack(alignment: .leading, spacing: 11) {
                        switch mod {
                        case .signal:  signalBladeBody
                        case .neural:  neuralBladeBody
                        case .color:   colorBladeBody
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

    // MARK: 04 — VRD-MC3 SILICON BLADE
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

            archSwitch("Stream Mic Audio", isOn: $studio.youtube.includeMicAudio, note: SaticonFieldGuide.streaming)
            plasmaMeter("Stream Bitrate", value: Binding(
                get: { Float(studio.youtube.bitrateMbps) },
                set: { studio.youtube.bitrateMbps = Double($0) }
            ), range: 3...15, pct: false, suffix: " Mbps", accent: CyberTheme.tally, note: SaticonFieldGuide.streaming)
        }
    }

    // MARK: 06 — IN-UNIVERSE 2002 NET TERMINAL + ON-AIR OS BROADCAST + LOG PAD!
    private var netTerminalBladeBody: some View {
        VStack(spacing: 0) {
            // 1. ON-AIR Broadcast Safety Strip (PRIVATE vs OS DESK vs SPLIT) + CRT Web + LOG Pad
            HStack(spacing: 5) {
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
                                Circle().fill(Color.white).frame(width: 5, height: 5)
                            }
                            Text(m.shortLabel)
                                .font(.system(size: 8.5, weight: .heavy, design: .monospaced))
                        }
                        .foregroundColor(sel ? (m.isOnAir ? .white : CyberTheme.deepInk) : CyberTheme.inkDim)
                        .padding(.horizontal, 7).padding(.vertical, 5)
                        .background(sel ? col : CyberTheme.voidBg.opacity(0.55))
                        .overlay(Rectangle().stroke(sel ? col : CyberTheme.celadon.opacity(0.24), lineWidth: 0.8))
                    }
                }

                Spacer(minLength: 2)

                Button(action: { studio.browser.botanicalWebTint.toggle() }) {
                    Text("CRT")
                        .font(.system(size: 8.5, weight: .heavy, design: .monospaced))
                        .foregroundColor(studio.browser.botanicalWebTint ? CyberTheme.deepInk : CyberTheme.jade)
                        .padding(.horizontal, 6).padding(.vertical, 5)
                        .background(studio.browser.botanicalWebTint ? CyberTheme.jade : CyberTheme.voidBg.opacity(0.55))
                        .overlay(Rectangle().stroke(CyberTheme.jade.opacity(0.6), lineWidth: 0.8))
                }

                Button(action: { studio.browser.showLogPad.toggle() }) {
                    Text(studio.browser.showLogPad ? "WEB" : "LOG")
                        .font(.system(size: 8.5, weight: .heavy, design: .monospaced))
                        .foregroundColor(studio.browser.showLogPad ? CyberTheme.deepInk : CyberTheme.copperGlow)
                        .padding(.horizontal, 6).padding(.vertical, 5)
                        .background(studio.browser.showLogPad ? CyberTheme.copper : CyberTheme.voidBg.opacity(0.55))
                        .overlay(Rectangle().stroke(CyberTheme.copperDim, lineWidth: 0.8))
                }

                SpecQuestionBadge(active: showFieldGuide && activeFieldNote == SaticonFieldGuide.catNet) {
                    inspectNote(SaticonFieldGuide.catNet)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(CyberTheme.voidBg.opacity(0.50))

            if studio.browser.showLogPad {
                // In-Universe Stream Field Notes Scratchpad (auto-saved!)
                VStack(alignment: .leading, spacing: 6) {
                    Text("// STREAM LOG PAD  (PRIVATE SCRATCHPAD — AUTO-SAVED)")
                        .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                        .foregroundColor(CyberTheme.copperGlow)
                        .padding(.horizontal, 8)
                        .padding(.top, 6)

                    TextEditor(text: $studio.browser.logPadText)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundColor(CyberTheme.ink)
                        .scrollContentBackground(.hidden)
                        .background(CyberTheme.voidBg.opacity(0.65))
                        .overlay(Rectangle().stroke(CyberTheme.copperDim, lineWidth: 0.8))
                        .padding(8)
                }
            } else {
                // 2. 2002 Terminal Address Bar (Back / Fwd / Reload / URL or Search)
                HStack(spacing: 5) {
                    Button(action: { studio.browser.goBack() }) {
                        Text("◂")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundColor(studio.browser.canGoBack ? CyberTheme.celadon : CyberTheme.inkDim.opacity(0.35))
                            .frame(width: 22, height: 24)
                    }
                    Button(action: { studio.browser.goForward() }) {
                        Text("▸")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundColor(studio.browser.canGoForward ? CyberTheme.celadon : CyberTheme.inkDim.opacity(0.35))
                            .frame(width: 22, height: 24)
                    }
                    Button(action: { studio.browser.reload() }) {
                        Text("↻")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                            .foregroundColor(CyberTheme.copperGlow)
                            .frame(width: 22, height: 24)
                    }

                    TextField("URL or search...", text: $studio.browser.urlInput)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(CyberTheme.ink)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        .submitLabel(.go)
                        .onSubmit { studio.browser.navigate(to: studio.browser.urlInput) }
                        .padding(.horizontal, 6).padding(.vertical, 4)
                        .background(CyberTheme.voidBg.opacity(0.75))
                        .overlay(Rectangle().stroke(CyberTheme.copperDim, lineWidth: 0.8))

                    Button(action: { studio.browser.navigate(to: studio.browser.urlInput) }) {
                        Text("GO")
                            .font(.system(size: 8.5, weight: .heavy, design: .monospaced))
                            .foregroundColor(CyberTheme.deepInk)
                            .padding(.horizontal, 7).padding(.vertical, 5)
                            .background(CyberTheme.jade)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)

                // 3. One-Tap Quick Portal Bookmarks Strip
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(studio.browser.bookmarks) { bm in
                            Button(action: { studio.browser.navigate(to: bm.url) }) {
                                Text(bm.label)
                                    .font(.system(size: 8, weight: .heavy, design: .monospaced))
                                    .foregroundColor(CyberTheme.celadon)
                                    .padding(.horizontal, 7).padding(.vertical, 3.5)
                                    .background(CyberTheme.voidBg.opacity(0.55))
                                    .overlay(Rectangle().stroke(CyberTheme.celadon.opacity(0.26), lineWidth: 0.7))
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                }
                .padding(.bottom, 5)

                // Subtle 1.5pt mint loading hairline
                Rectangle()
                    .fill(studio.browser.isLoading ? CyberTheme.mint : CyberTheme.copperDim.opacity(0.45))
                    .frame(height: 1.5)

                // 4. Persistent Live WebView (never reloads when switching tabs!)
                PersistentWebViewHost(webView: studio.browser.webView)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(4)
            }
        }
    }

    private var chatSubpanelView: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                Button(action: { withAnimation { showChatSubpanel = false } }) {
                    Text("◂ BACK")
                        .font(.system(size: 9, weight: .heavy, design: .monospaced))
                        .foregroundColor(CyberTheme.copperGlow)
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .overlay(Rectangle().stroke(CyberTheme.copperDim, lineWidth: 0.85))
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
