import Combine
import Foundation
import Metal
import SwiftUI
import UniformTypeIdentifiers

/// Master App State bridging UDP MPEG-2 Ingest -> Metal + CoreML ANE 59.94p Engine ->
/// Uncluttered Zoomable Preview + Standalone/Simultaneous Recorder + YouTube RTMP.
final class SaticonStudioModel: ObservableObject {
    let engine = MetalSaticonEngine()
    let previewCoordinator: MetalPreviewCoordinator
    var receiver = MPEG2UDPReceiver()
    var hardware = VRDHardwareController()
    var recorder = MasterRecorder()
    var youtube  = YouTubeLiveManager()
    private var cancellables = Set<AnyCancellable>()

    @Published var uniforms = SaticonUniforms()
    @Published var spanRateMode: SpanRateMode = .auto60p
    @Published var spanComputeTarget: SpanComputeTarget = .ane {
        didSet { engine?.spanEngine.setComputeTarget(spanComputeTarget) }
    }
    @Published var activePreset: String = "gold"
    @Published var pillarbox16x9: Bool = false {
        didSet { uniforms.outWidth = pillarbox16x9 ? 1920 : 1440 }
    }
    @Published var recordCodec: RecordCodec = .hevc10
    @Published var loadedLutName: String = "None"
    @Published var youtubeVideoID: String = ""
    @Published var showGuides: Bool = false

    // Live output render & A19 Pro ANE telemetry (updated 1 Hz)
    @Published var renderFps: Double = 0.0
    @Published var aneMs: Double = 0.0
    @Published var aneModeSummary: String = "ANE Ready"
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

    var spanShortBadge: String {
        guard let eng = engine else { return "NO GPU" }
        if !eng.spanEngine.isReady { return "LANCZOS" }
        if uniforms.bypass != 0 { return "RAW" }
        if uniforms.spanEnabled == 0 || uniforms.spanBlend <= 0.001 { return "SPAN OFF" }
        return String(format: "SPAN %d%%", Int(round(uniforms.spanBlend * 100)))
    }

    init() {
        let dev = engine?.device ?? MTLCreateSystemDefaultDevice()!
        self.previewCoordinator = MetalPreviewCoordinator(device: dev)
        previewCoordinator.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        receiver.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        hardware.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        recorder.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        youtube.objectWillChange.sink  { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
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

            let outFrames: [CVPixelBuffer] = renderY.withUnsafeBytes { yp in
                renderCb.withUnsafeBytes { cbp in
                    renderCr.withUnsafeBytes { crp in
                        eng.processInterlacedFrame(
                            yData: yp.baseAddress!, yStride: 720,
                            cbData: cbp.baseAddress!, cbStride: 360,
                            crData: crp.baseAddress!, crStride: 360,
                            uniforms: u,
                            spanRateMode: mode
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
                let dual = eng.lastFrameRanDualFieldSpan
                let label = eng.spanEngine.computeLabel
                let summary: String
                if !eng.spanEngine.isReady {
                    summary = "Lanczos Only"
                } else if u.spanEnabled == 0 || u.bypass != 0 {
                    summary = "\(label) Idle"
                } else if ms > 0.01 {
                    summary = String(format: "%@ • %.1f ms • %@", label, ms, dual ? "Dual 60p" : "Smart 60p")
                } else {
                    summary = "\(label) Ready"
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
                width: Int(uniforms.outWidth),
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
                width: Int(uniforms.outWidth),
                height: Int(uniforms.outHeight)
            )
            if recorder.autoRecordWithStream && !recorder.isRecording {
                recorder.startRecording(
                    width: Int(uniforms.outWidth),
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
// SATICON // 83 — Main Uncluttered Viewfinder + Dark-Margin Cyber-Broadcast UI
// ============================================================================
struct ContentView: View {
    @StateObject private var studio = SaticonStudioModel()

    @State private var openModule: RigModule? = nil
    @State private var showFieldGuide: Bool = false
    @State private var activeFieldNote: FieldNote = SaticonFieldGuide.overview
    @State private var zoomScale: CGFloat = 1.0
    @State private var showChatSubpanel: Bool = false
    @State private var showLutPicker: Bool = false

    private var feedAspect: CGFloat {
        studio.pillarbox16x9 ? (16.0 / 9.0) : (4.0 / 3.0)
    }

    var body: some View {
        GeometryReader { geo in
            let isLandscape = geo.size.width > geo.size.height

            ZStack {
                AethericPrismBackdropView(isLive: studio.previewCoordinator.hasFrame)

                if isLandscape {
                    landscapeRigLayout(size: geo.size)
                } else {
                    portraitRigLayout(size: geo.size)
                }
            }
            .statusBarHidden(isLandscape)
        }
        .preferredColorScheme(.dark)
        .fileImporter(isPresented: $showLutPicker, allowedContentTypes: [.data, .plainText]) { res in
            if case .success(let url) = res {
                studio.importCubeLUT(url: url)
            }
        }
    }

    // MARK: - Module Selection & Swipe Navigation
    private func selectModule(_ mod: RigModule) {
        withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
            if openModule == mod {
                openModule = nil
            } else {
                openModule = mod
                activeFieldNote = mod.defaultNote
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
        }
    }

    private func inspectNote(_ note: FieldNote) {
        withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
            activeFieldNote = note
            showFieldGuide = true
        }
    }

    // ========================================================================
    // LANDSCAPE LAYOUT — Controls Strictly in Left Dark Wing,
    //                    100% Uncluttered 4:3 Feed in Center,
    //                    Wireframe Reticle OR Field Guide in Right Dark Wing!
    // ========================================================================
    private func landscapeRigLayout(size: CGSize) -> some View {
        let hasLeftPanel = (openModule != nil)
        let leftPanelW: CGFloat = showFieldGuide ? min(230, size.width * 0.25) : min(262, size.width * 0.29)
        let rightWingW: CGFloat = showFieldGuide ? min(215, size.width * 0.24) : (hasLeftPanel ? 92 : 124)

        return HStack(spacing: 0) {
            // LEFT DARK WING: Singular Vertical Icon Rail + Optional Framed Category Window
            HStack(spacing: 6) {
                landscapeIconRail
                    .frame(width: 48)
                    .padding(.vertical, 8)
                    .padding(.leading, 6)

                if let mod = openModule {
                    moduleWindow(for: mod)
                        .frame(width: leftPanelW)
                        .padding(.vertical, 8)
                        .transition(.move(edge: .leading).combined(with: .opacity))
                }
            }

            // CENTER: 100% UNCLUTTERED, PINCH-TO-ZOOM 4:3 SATICON LIVE FEED
            Spacer(minLength: 4)
            unclutteredViewfinder(isLandscape: true)
                .aspectRatio(feedAspect, contentMode: .fit)
                .frame(maxHeight: size.height - 12)
                .padding(.vertical, 6)
            Spacer(minLength: 4)

            // RIGHT DARK WING (Opposite Side of Feed!): Wireframe Telemetry OR Requested Field Note Guide
            Group {
                if showFieldGuide {
                    FieldNotePanel(note: activeFieldNote) {
                        withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
                            showFieldGuide = false
                        }
                    }
                    .padding(.vertical, 8)
                    .padding(.trailing, 8)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                } else {
                    landscapeRightTelemetryWing(compact: hasLeftPanel)
                        .padding(.vertical, 10)
                        .padding(.trailing, 8)
                }
            }
            .frame(width: rightWingW)
        }
    }

    private var landscapeIconRail: some View {
        VStack(spacing: 6) {
            // Subtle Brand Slash Tag
            Text("83")
                .font(.system(size: 11, weight: .black, design: .monospaced))
                .foregroundColor(CyberTheme.copper)
                .frame(width: 36, height: 22)
                .overlay(Rectangle().stroke(CyberTheme.copperDim, lineWidth: 0.75))

            Spacer(minLength: 2)

            // 5 Singular Categorical Icons (Tap OR Swipe up/down to cycle!)
            VStack(spacing: 6) {
                ForEach(RigModule.allCases) { mod in
                    railIconButton(mod: mod, vertical: true)
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 24)
                    .onEnded { val in
                        if val.translation.height < -24 { stepModule(delta: 1) }
                        else if val.translation.height > 24 { stepModule(delta: -1) }
                    }
            )

            Spacer(minLength: 2)

            // Always-Reachable Standalone / Simultaneous REC Trigger
            cyberRecButton(compact: true)

            // Quick LIVE Trigger
            Button(action: {
                studio.toggleStreaming {
                    selectModule(.cast)
                }
            }) {
                Text(studio.youtube.isStreaming ? "LIVE" : "CAST")
                    .font(.system(size: 8, weight: .heavy, design: .monospaced))
                    .foregroundColor(studio.youtube.isStreaming ? .white : CyberTheme.ice)
                    .frame(width: 40, height: 22)
                    .background(studio.youtube.isStreaming ? CyberTheme.tally : CyberTheme.glassDeep)
                    .overlay(Rectangle().stroke(studio.youtube.isStreaming ? CyberTheme.tally : CyberTheme.iceDim, lineWidth: 1))
            }
        }
    }

    private func landscapeRightTelemetryWing(compact: Bool) -> some View {
        VStack(spacing: 10) {
            // Top Signal Readout
            VStack(spacing: 3) {
                HStack(spacing: 4) {
                    Circle()
                        .fill(studio.hardware.usbEthernetConnected ? CyberTheme.mint : CyberTheme.copper)
                        .frame(width: 5, height: 5)
                    Text(studio.hardware.usbEthernetConnected ? "LINK" : "WAIT")
                        .font(.system(size: 9, weight: .heavy, design: .monospaced))
                        .foregroundColor(CyberTheme.ink)
                }
                Text(String(format: "%.1fp", studio.liveFps))
                    .font(.system(size: 13, weight: .bold, design: .monospaced))
                    .foregroundColor(studio.liveFps >= 48 ? CyberTheme.mint : CyberTheme.copper)
                if studio.aneMs > 0.01 && studio.uniforms.spanEnabled != 0 {
                    Text(String(format: "%.1fms", studio.aneMs))
                        .font(.system(size: 9, weight: .semibold, design: .monospaced))
                        .foregroundColor(CyberTheme.ice)
                }
            }

            Spacer(minLength: 2)

            // Signature Geometric Wireframe Saticon Pickup Tube + Phosphor Arc Motif!
            ZStack {
                SaticonPhosphorArcView(accent: CyberTheme.pearl)
                    .frame(width: compact ? 22 : 30, height: compact ? 86 : 112)
                    .offset(x: compact ? -22 : -30)
                    .opacity(0.65)
                SaticonTubeWireframeView(
                    isLive: studio.previewCoordinator.hasFrame,
                    isRecording: studio.recorder.isRecording,
                    accent: studio.uniforms.spanEnabled != 0 ? CyberTheme.ice : CyberTheme.copper
                )
                .frame(width: compact ? 64 : 88, height: compact ? 64 : 88)
            }

            if zoomScale > 1.05 {
                Button(action: {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) { zoomScale = 1.0 }
                }) {
                    Text(String(format: "%.1f× ↺", zoomScale))
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundColor(CyberTheme.copper)
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background(CyberTheme.glassDeep)
                        .overlay(Rectangle().stroke(CyberTheme.copper, lineWidth: 0.75))
                }
            }

            if studio.recorder.isRecording {
                Text("● " + formatTime(studio.recorder.elapsedSeconds))
                    .font(.system(size: 10, weight: .heavy, design: .monospaced))
                    .foregroundColor(CyberTheme.tally)
            } else if !studio.recorder.lastSavedSummary.isEmpty {
                Text("SAVED ✓")
                    .font(.system(size: 8, weight: .bold, design: .monospaced))
                    .foregroundColor(CyberTheme.mint)
            }

            Spacer(minLength: 2)

            // Quick Utility Toggles in Right Dark Wing
            VStack(spacing: 6) {
                Button(action: {
                    withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
                        showFieldGuide.toggle()
                        if showFieldGuide && openModule == nil {
                            activeFieldNote = SaticonFieldGuide.overview
                        }
                    }
                }) {
                    HStack(spacing: 3) {
                        Text("?")
                            .font(.system(size: 11, weight: .black, design: .monospaced))
                        if !compact {
                            Text("GUIDE")
                                .font(.system(size: 9, weight: .bold, design: .monospaced))
                        }
                    }
                    .foregroundColor(showFieldGuide ? CyberTheme.voidBg : CyberTheme.ice)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(showFieldGuide ? CyberTheme.ice : CyberTheme.glassDeep)
                    .overlay(Rectangle().stroke(CyberTheme.ice.opacity(0.65), lineWidth: 1))
                }

                Button(action: {
                    studio.uniforms.bypass = (studio.uniforms.bypass == 0) ? 1 : 0
                }) {
                    Text(studio.uniforms.bypass == 0 ? "GPU" : "RAW")
                        .font(.system(size: 9, weight: .heavy, design: .monospaced))
                        .foregroundColor(studio.uniforms.bypass == 0 ? CyberTheme.mint : CyberTheme.copper)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                        .background(CyberTheme.glassDeep)
                        .overlay(Rectangle().stroke(CyberTheme.copperDim, lineWidth: 0.85))
                }
            }
        }
    }

    // ========================================================================
    // PORTRAIT LAYOUT — Minimalist Top Margin,
    //                   100% Uncluttered 4:3 Zoomable Feed,
    //                   Swipeable 5-Icon Dock + Framed Panel in Bottom Dark Space!
    // ========================================================================
    private func portraitRigLayout(size: CGSize) -> some View {
        VStack(spacing: 0) {
            // 1. Minimalist Top Dark Margin Bar
            portraitTopMarginBar
                .padding(.horizontal, 12)
                .padding(.top, 4)
                .padding(.bottom, 8)

            // 2. 100% UNCLUTTERED, PINCH-TO-ZOOM 4:3 SATICON LIVE FEED
            unclutteredViewfinder(isLandscape: false)
                .aspectRatio(feedAspect, contentMode: .fit)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 6)

            // 3. Bottom Dark Margin: Singular Swipeable Icon Dock + Optional Field Guide + Framed Module
            VStack(spacing: 8) {
                portraitIconDock
                    .padding(.horizontal, 10)
                    .padding(.top, 10)

                if showFieldGuide {
                    FieldNotePanel(note: activeFieldNote) {
                        withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
                            showFieldGuide = false
                        }
                    }
                    .frame(maxHeight: 138)
                    .padding(.horizontal, 10)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }

                if let mod = openModule {
                    moduleWindow(for: mod)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(.horizontal, 10)
                        .padding(.bottom, 8)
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
                    portraitCalmDeck
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(.horizontal, 10)
                        .padding(.bottom, 8)
                }
            }
        }
    }

    private var portraitTopMarginBar: some View {
        HStack(spacing: 8) {
            // Brand + Signal Status
            HStack(spacing: 6) {
                Rectangle().fill(CyberTheme.copper).frame(width: 3, height: 14)
                VStack(alignment: .leading, spacing: 1) {
                    Text("SATICON // 83")
                        .font(.system(size: 10, weight: .black, design: .monospaced))
                        .tracking(1.1)
                        .foregroundColor(CyberTheme.ink)
                    HStack(spacing: 5) {
                        Circle()
                            .fill(studio.hardware.usbEthernetConnected ? CyberTheme.mint : CyberTheme.copper)
                            .frame(width: 5, height: 5)
                        Text(String(format: "%.0fp", studio.liveFps))
                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                            .foregroundColor(studio.liveFps >= 48 ? CyberTheme.mint : CyberTheme.inkDim)
                        if studio.aneMs > 0.01 && studio.uniforms.spanEnabled != 0 {
                            Text(String(format: "• %.1fms", studio.aneMs))
                                .font(.system(size: 9, design: .monospaced))
                                .foregroundColor(CyberTheme.ice)
                        }
                        if zoomScale > 1.05 {
                            Text(String(format: "• %.1f×", zoomScale))
                                .font(.system(size: 9, weight: .bold, design: .monospaced))
                                .foregroundColor(CyberTheme.copper)
                        }
                    }
                }
            }

            Spacer()

            // Quick GPU / RAW A/B
            Button(action: { studio.uniforms.bypass = (studio.uniforms.bypass == 0) ? 1 : 0 }) {
                Text(studio.uniforms.bypass == 0 ? "GPU" : "RAW")
                    .font(.system(size: 9, weight: .heavy, design: .monospaced))
                    .foregroundColor(studio.uniforms.bypass == 0 ? CyberTheme.mint : CyberTheme.copper)
                    .padding(.horizontal, 8).padding(.vertical, 6)
                    .background(CyberTheme.glassDeep)
                    .overlay(Rectangle().stroke(CyberTheme.copperDim, lineWidth: 0.85))
            }

            // One-Tap Standalone / Simultaneous REC Pill
            cyberRecButton(compact: false)

            // Opposite-Margin Field Guide Toggle
            Button(action: {
                withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
                    showFieldGuide.toggle()
                    if showFieldGuide && openModule == nil {
                        activeFieldNote = SaticonFieldGuide.overview
                    }
                }
            }) {
                Text("?")
                    .font(.system(size: 12, weight: .black, design: .monospaced))
                    .foregroundColor(showFieldGuide ? CyberTheme.voidBg : CyberTheme.ice)
                    .frame(width: 28, height: 28)
                    .background(showFieldGuide ? CyberTheme.ice : CyberTheme.glassDeep)
                    .overlay(Rectangle().stroke(CyberTheme.ice.opacity(0.65), lineWidth: 1))
            }
        }
    }

    private var portraitIconDock: some View {
        HStack(spacing: 6) {
            ForEach(RigModule.allCases) { mod in
                railIconButton(mod: mod, vertical: false)
            }
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 24)
                .onEnded { val in
                    if val.translation.width < -24 { stepModule(delta: 1) }
                    else if val.translation.width > 24 { stepModule(delta: -1) }
                }
        )
    }

    /// Minimalist resting deck in Portrait when no category drawer is expanded.
    private var portraitCalmDeck: some View {
        VStack(spacing: 14) {
            Spacer(minLength: 8)

            HStack(spacing: 18) {
                SaticonTubeWireframeView(
                    isLive: studio.previewCoordinator.hasFrame,
                    isRecording: studio.recorder.isRecording,
                    accent: studio.uniforms.spanEnabled != 0 ? CyberTheme.ice : CyberTheme.copper
                )
                .frame(width: 102, height: 102)

                VStack(alignment: .leading, spacing: 6) {
                    Text("OPTICAL BUS // READY")
                        .font(.system(size: 10, weight: .heavy, design: .monospaced))
                        .tracking(1.1)
                        .foregroundColor(CyberTheme.copper)
                    telemetryLine("LINK", studio.hardware.usbEthernetConnected ? studio.hardware.usbLocalIP : "VRD STANDBY",
                                  color: studio.hardware.usbEthernetConnected ? CyberTheme.mint : CyberTheme.inkDim)
                    telemetryLine("ANE", studio.aneModeSummary, color: CyberTheme.ice)
                    telemetryLine("DISK", studio.recorder.statusMessage,
                                  color: studio.recorder.isRecording ? CyberTheme.tally : CyberTheme.inkDim)
                    telemetryLine("NET", studio.youtube.isStreaming ? "YOUTUBE LIVE" : (studio.hardware.internetAvailable ? "5G/WI-FI READY" : "OFFLINE"),
                                  color: studio.youtube.isStreaming ? CyberTheme.tally : CyberTheme.mint)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(14)
            .background(CyberTheme.glassDeep)
            .overlay(Rectangle().stroke(CyberTheme.copperDim, lineWidth: 0.9))

            // Quick Transport Strip (Record Standalone OR Go Live!)
            HStack(spacing: 10) {
                Button(action: { studio.toggleRecording() }) {
                    HStack(spacing: 7) {
                        Circle()
                            .fill(studio.recorder.isRecording ? Color.white : CyberTheme.tally)
                            .frame(width: 9, height: 9)
                        Text(studio.recorder.isRecording ? "STOP REC  " + formatTime(studio.recorder.elapsedSeconds) : "RECORD CLIP")
                            .font(.system(size: 11, weight: .heavy, design: .monospaced))
                    }
                    .foregroundColor(studio.recorder.isRecording ? .white : CyberTheme.ink)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(studio.recorder.isRecording ? CyberTheme.tally : CyberTheme.glass)
                    .overlay(Rectangle().stroke(studio.recorder.isRecording ? CyberTheme.tally : CyberTheme.copper, lineWidth: 1))
                }

                Button(action: {
                    studio.toggleStreaming { selectModule(.cast) }
                }) {
                    HStack(spacing: 6) {
                        Image(systemName: "dot.radiowaves.left.and.right")
                            .font(.system(size: 11, weight: .bold))
                        Text(studio.youtube.isStreaming ? "END LIVE" : "GO LIVE")
                            .font(.system(size: 11, weight: .heavy, design: .monospaced))
                    }
                    .foregroundColor(studio.youtube.isStreaming ? .white : CyberTheme.ice)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(studio.youtube.isStreaming ? CyberTheme.tally : CyberTheme.glass)
                    .overlay(Rectangle().stroke(studio.youtube.isStreaming ? CyberTheme.tally : CyberTheme.ice.opacity(0.65), lineWidth: 1))
                }
            }

            Text("▸ TAP OR SWIPE AN ICON ABOVE TO UNLOCK CONTROLS  •  PINCH FEED TO ZOOM")
                .font(.system(size: 9, design: .monospaced))
                .foregroundColor(CyberTheme.inkDim.opacity(0.8))
                .multilineTextAlignment(.center)

            Spacer(minLength: 8)
        }
    }

    // ========================================================================
    // UNCLUTTERED 4:3 VIEWFINDER (Zero Overlays on Video + Pinch-to-Zoom!)
    // ========================================================================
    private func unclutteredViewfinder(isLandscape: Bool) -> some View {
        ZStack {
            ZoomableMetalPreview(coordinator: studio.previewCoordinator, zoomScale: $zoomScale)

            // Optional Broadcast Safe-Area Guides (strictly off by default!)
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

            // Minimalist Y2K Standby Slate (only shown when zero video frames have arrived yet)
            if !studio.previewCoordinator.hasFrame {
                VStack(spacing: 12) {
                    SaticonTubeWireframeView(isLive: false, isRecording: false, accent: CyberTheme.ice)
                        .frame(width: isLandscape ? 78 : 68, height: isLandscape ? 78 : 68)

                    Text("SATICON // 1983")
                        .font(.system(size: 12, weight: .black, design: .monospaced))
                        .tracking(2.2)
                        .foregroundColor(CyberTheme.ink)

                    Text(studio.hardware.usbEthernetConnected
                         ? "VRD-MC3 LINKED (\(studio.hardware.usbLocalIP)) • WAITING FOR DIRECT PRINT VIDEO"
                         : "CONNECT SONY VRD-MC3 (USB-C) & START DIRECT PRINT")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(CyberTheme.inkDim)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 20)

                    Button(action: { studio.toggleDemo() }) {
                        HStack(spacing: 6) {
                            Text("▸")
                                .foregroundColor(CyberTheme.mint)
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
        .overlay(
            Rectangle().stroke(
                studio.isLiveOrRec ? CyberTheme.tally : CyberTheme.copper.opacity(0.55),
                lineWidth: studio.isLiveOrRec ? 2.0 : 1.0
            )
            .allowsHitTesting(false)
        )
    }

    // ========================================================================
    // FRAMED CATEGORICAL MODULE WINDOWS (Strictly Inside Dark Margins!)
    // ========================================================================
    private func moduleWindow(for mod: RigModule) -> some View {
        CyberWindowFrame(
            title: mod.windowTitle,
            subtitle: mod == .neural ? studio.spanShortBadge : nil,
            accent: mod == .neural ? CyberTheme.ice : (mod == .cast && studio.isLiveOrRec ? CyberTheme.tally : CyberTheme.copper),
            onClose: {
                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                    openModule = nil
                }
            }
        ) {
            if mod == .cast && showChatSubpanel {
                chatSubpanelView
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 11) {
                        switch mod {
                        case .signal:  signalModuleBody
                        case .neural:  neuralModuleBody
                        case .color:   colorModuleBody
                        case .silicon: siliconModuleBody
                        case .cast:    castModuleBody
                        }
                    }
                    .padding(11)
                }
            }
        }
    }

    // MARK: 1. SIGNAL & OPTICS MODULE
    private var signalModuleBody: some View {
        VStack(alignment: .leading, spacing: 11) {
            // Top Utility Row: GPU/RAW, Overscan, Guides, Bars
            HStack(spacing: 6) {
                cyberActionChip(studio.uniforms.bypass == 0 ? "GPU ACTIVE" : "RAW BYPASS",
                                active: studio.uniforms.bypass == 0, accent: CyberTheme.mint) {
                    studio.uniforms.bypass = (studio.uniforms.bypass == 0) ? 1 : 0
                }
                cyberActionChip(studio.receiver.demoMode ? "BARS ON" : "TEST BARS",
                                active: studio.receiver.demoMode, accent: CyberTheme.ice) {
                    studio.toggleDemo()
                }
                cyberActionChip("GUIDES", active: studio.showGuides, accent: CyberTheme.copper) {
                    studio.showGuides.toggle()
                }
            }

            cyberToggle("Broadcast Overscan Crop (2%)", isOn: Binding(
                get: { studio.uniforms.overscanCrop != 0 },
                set: { studio.uniforms.overscanCrop = $0 ? 1 : 0 }
            ), note: SaticonFieldGuide.overscan)

            cyberDivider("IKEGAMI ITC-730A CCU")
            cyberSlider("Contour Detail (DTL)", value: $studio.uniforms.ikegamiDtl, range: 0...1.2, pct: true, accent: CyberTheme.ice, note: SaticonFieldGuide.ikegamiDtl)
            cyberSlider("2D Chroma Deblock", value: $studio.uniforms.chromaDeblock, range: 0...1, pct: true, accent: CyberTheme.ice, note: SaticonFieldGuide.chromaDeblock)
            cyberSlider("3×3 Broadcast Matrix", value: $studio.uniforms.ikegamiMatrix, range: 0...1, pct: true, accent: CyberTheme.ice, note: SaticonFieldGuide.ikegamiMatrix)

            cyberDivider("3D COMB & OPTICAL-FLOW MCTF")
            cyberSlider("Optical-Flow MCTF", value: $studio.uniforms.mctf, range: 0...1, pct: true, accent: CyberTheme.mint, note: SaticonFieldGuide.mctf)
            cyberSlider("3D Temporal Comb", value: $studio.uniforms.comb3d, range: 0...1, pct: true, accent: CyberTheme.mint, note: SaticonFieldGuide.comb3d)
            cyberSlider("15-Tap 3.58 MHz Notch", value: $studio.uniforms.edgeNotch, range: 0...1, pct: true, accent: CyberTheme.mint, note: SaticonFieldGuide.comb3d)
            cyberSlider("Double-Zero Edge Trap", value: $studio.uniforms.edgeTrap, range: 0...1, pct: true, accent: CyberTheme.mint, note: SaticonFieldGuide.comb3d)
            cyberSlider("3D Chroma Comb", value: $studio.uniforms.chroma3d, range: 0...1, pct: true, accent: CyberTheme.mint, note: SaticonFieldGuide.comb3d)
            cyberSlider("Anti-Nyquist 6.75 MHz", value: $studio.uniforms.nyquistClean, range: 0...1, pct: true, accent: CyberTheme.mint, note: SaticonFieldGuide.comb3d)
            cyberSlider("Luma-Guided 4:4:4", value: $studio.uniforms.guidedChroma, range: 0...1, pct: true, accent: CyberTheme.mint, note: SaticonFieldGuide.chromaDeblock)

            cyberDivider("SUB-PIXEL CHROMA ALIGN")
            cyberSlider("Chroma Shift X", value: $studio.uniforms.chromaDx, range: -4...4, pct: false, signed: true, suffix: " px", accent: CyberTheme.copper, note: SaticonFieldGuide.chromaAlign)
            cyberSlider("Chroma Shift Y", value: $studio.uniforms.chromaDy, range: -4...4, pct: false, signed: true, suffix: " px", accent: CyberTheme.copper, note: SaticonFieldGuide.chromaAlign)
        }
    }

    // MARK: 2. NEURAL ENGINE & TUBE GRAIN MODULE
    private var neuralModuleBody: some View {
        VStack(alignment: .leading, spacing: 11) {
            // Live ANE Telemetry Strip + Enable Toggle
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("2xLiveActionV1_SPAN FP16")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(CyberTheme.ink)
                    Text(studio.aneModeSummary)
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(studio.liveFps >= 48 ? CyberTheme.mint : CyberTheme.copper)
                }
                Spacer()
                infoDotButton(SaticonFieldGuide.spanPacing)
                Toggle("", isOn: Binding(
                    get: { studio.uniforms.spanEnabled != 0 },
                    set: { studio.uniforms.spanEnabled = $0 ? 1 : 0 }
                ))
                .labelsHidden()
                .tint(CyberTheme.ice)
            }
            .padding(8)
            .background(CyberTheme.voidBg.opacity(0.65))
            .overlay(Rectangle().stroke(CyberTheme.iceDim, lineWidth: 0.85))

            // 60p SPAN Pacing Switch
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("60P NEURAL PACING")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundColor(CyberTheme.inkDim)
                    Spacer()
                    infoDotButton(SaticonFieldGuide.spanPacing)
                }
                HStack(spacing: 4) {
                    ForEach(SpanRateMode.allCases) { m in
                        let sel = (studio.spanRateMode == m)
                        Button(action: { studio.spanRateMode = m }) {
                            Text(m.shortLabel.uppercased())
                                .font(.system(size: 9, weight: .bold, design: .monospaced))
                                .foregroundColor(sel ? CyberTheme.voidBg : CyberTheme.ink)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                                .background(sel ? CyberTheme.ice : CyberTheme.voidBg.opacity(0.5))
                                .overlay(Rectangle().stroke(sel ? CyberTheme.ice : CyberTheme.copperDim, lineWidth: 0.8))
                        }
                    }
                }
            }

            // A19 Pro Compute Engine Switcher (ANE vs A19 Pro GPU Neural Accelerators vs Auto!)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("A19 PRO SILICON ENGINE (480×360 W8A16)")
                        .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                        .foregroundColor(CyberTheme.inkDim)
                    Spacer()
                }
                HStack(spacing: 4) {
                    ForEach(SpanComputeTarget.allCases) { t in
                        let sel = (studio.spanComputeTarget == t)
                        Button(action: { studio.spanComputeTarget = t }) {
                            Text(t.shortLabel)
                                .font(.system(size: 9, weight: .heavy, design: .monospaced))
                                .foregroundColor(sel ? CyberTheme.voidBg : CyberTheme.ink)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 5)
                                .background(sel ? CyberTheme.mint : CyberTheme.voidBg.opacity(0.5))
                                .overlay(Rectangle().stroke(sel ? CyberTheme.mint : CyberTheme.copperDim, lineWidth: 0.8))
                        }
                    }
                }
            }

            // 4 One-Tap Look Presets
            cyberDivider("OPTICAL LOOK PRESETS")
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
                presetButton("BYPASS 0%", id: "bypass", accent: CyberTheme.inkDim) { studio.applySpanPreset("bypass") }
                presetButton("SUBTLE // P2", id: "panel2", accent: CyberTheme.ice) { studio.applySpanPreset("panel2") }
                presetButton("RICH // P3", id: "panel3", accent: CyberTheme.copper) { studio.applySpanPreset("panel3") }
                presetButton("IKEGAMI // P4", id: "panel4", accent: CyberTheme.mint) { studio.applySpanPreset("panel4") }
            }

            cyberDivider("RESTORATION & PHYSICAL GRAIN")
            cyberSlider("SPAN Optical Blend", value: $studio.uniforms.spanBlend, range: 0...1, pct: true, accent: CyberTheme.ice, note: SaticonFieldGuide.spanBlend)
            cyberSlider("Real Saticon Grain", value: $studio.uniforms.realGrain, range: 0...1.5, pct: true, accent: CyberTheme.copper, note: SaticonFieldGuide.realGrain)
            cyberSlider("Preamp Micro-Grain", value: $studio.uniforms.microGrain, range: 0...1, pct: true, accent: CyberTheme.copper, note: SaticonFieldGuide.microGrain)
        }
    }

    // MARK: 3. 16-BIT COLOR & .CUBE 3D LUT MODULE
    private var colorModuleBody: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 6) {
                cyberActionChip("KILL GREEN CAST (+28%)", active: studio.uniforms.wbTint > 0.2, accent: CyberTheme.mint) {
                    studio.killSaticonGreenCast()
                }
                cyberActionChip("RESET", active: false, accent: CyberTheme.copper) {
                    studio.resetColorGrade()
                }
            }

            cyberSlider("Tint (Green ↔ Mag)", value: $studio.uniforms.wbTint, range: -1...1, pct: true, signed: true, accent: CyberTheme.mint, note: SaticonFieldGuide.tint)
            cyberSlider("Temp (Cool ↔ Warm)", value: $studio.uniforms.wbTemp, range: -1...1, pct: true, signed: true, accent: CyberTheme.copper, note: SaticonFieldGuide.catColor)
            cyberSlider("Exposure (EV)", value: $studio.uniforms.gradeExp, range: -1...1, pct: false, signed: true, suffix: " EV", accent: CyberTheme.copper, note: SaticonFieldGuide.catColor)
            cyberSlider("Blacks / Lift", value: $studio.uniforms.gradeBlacks, range: -0.25...0.25, pct: true, signed: true, accent: CyberTheme.copper, note: SaticonFieldGuide.catColor)
            cyberSlider("Contrast", value: $studio.uniforms.gradeContrast, range: 0.5...1.5, pct: true, accent: CyberTheme.copper, note: SaticonFieldGuide.catColor)
            cyberSlider("Saturation", value: $studio.uniforms.gradeSat, range: 0...2, pct: true, accent: CyberTheme.copper, note: SaticonFieldGuide.catColor)

            cyberDivider("HARDWARE .CUBE 3D LUT")
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(studio.loadedLutName)
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(CyberTheme.ice)
                        .lineLimit(1)
                }
                Spacer()
                infoDotButton(SaticonFieldGuide.lut)
                Button("LOAD") { showLutPicker = true }
                    .font(.system(size: 9, weight: .heavy, design: .monospaced))
                    .foregroundColor(CyberTheme.voidBg)
                    .padding(.horizontal, 9).padding(.vertical, 5)
                    .background(CyberTheme.ice)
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
            cyberSlider("3D LUT Strength", value: $studio.uniforms.lutStrength, range: 0...1, pct: true, accent: CyberTheme.ice, note: SaticonFieldGuide.lut)
        }
    }

    // MARK: 4. VRD-MC3 HARDWARE SILICON MODULE
    private var siliconModuleBody: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("PHILIPS SAA7115H • 10.77.0.1:12346")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundColor(CyberTheme.ice)
                    Text(studio.hardware.lastCommandStatus)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundColor(CyberTheme.mint)
                }
                Spacer()
                Button("★ GOLD") { studio.applyGoldMaster() }
                    .font(.system(size: 9, weight: .heavy, design: .monospaced))
                    .foregroundColor(CyberTheme.voidBg)
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background(CyberTheme.copper)
            }
            .padding(8)
            .background(CyberTheme.voidBg.opacity(0.65))
            .overlay(Rectangle().stroke(CyberTheme.copperDim, lineWidth: 0.85))

            cyberToggle("Crystal TV-Mode PLL (0x08=0x60)", isOn: $studio.saaTVPLL, note: SaticonFieldGuide.saaPll)
                .onChange(of: studio.saaTVPLL) { _, on in
                    studio.hardware.setSAA(reg: 0x08, val: on ? 0x60 : 0x78)
                }

            cyberToggle("Manual Analog PGA (0x03=0x71)", isOn: $studio.saaManualPGA, note: SaticonFieldGuide.saaPga)
                .onChange(of: studio.saaManualPGA) { _, on in
                    studio.hardware.setSAA(reg: 0x03, val: on ? 0x71 : 0x70)
                }

            saaCyberSlider("Analog PGA Gain (0x04)", value: $studio.saaPGAGain, range: 32...248, reg: 0x04, note: SaticonFieldGuide.saaPga)
            saaCyberSlider("9-Bit Brightness (0x0A)", value: $studio.saaBrightness, range: 64...192, reg: 0x0A, note: SaticonFieldGuide.catSilicon)
            saaCyberSlider("9-Bit Contrast (0x0B)", value: $studio.saaContrast, range: 32...127, reg: 0x0B, note: SaticonFieldGuide.catSilicon)
            saaCyberSlider("9-Bit Saturation (0x0C)", value: $studio.saaSaturation, range: 16...127, reg: 0x0C, note: SaticonFieldGuide.catSilicon)
            saaCyberSlider("9-Bit Hue (0x0D)", value: $studio.saaHue, range: 0...255, reg: 0x0D, note: SaticonFieldGuide.catSilicon)
        }
    }

    // MARK: 5. INTERNAL RECORDING & YOUTUBE LIVE BROADCAST MODULE
    private var castModuleBody: some View {
        VStack(alignment: .leading, spacing: 11) {
            // A. INTERNAL MASTER RECORDING (Standalone OR Simultaneous!)
            HStack {
                Text("INTERNAL RECORDING (PHOTOS / FILES)")
                    .font(.system(size: 9, weight: .heavy, design: .monospaced))
                    .foregroundColor(CyberTheme.copper)
                Spacer()
                infoDotButton(SaticonFieldGuide.recording)
            }

            Button(action: { studio.toggleRecording() }) {
                HStack(spacing: 8) {
                    Circle()
                        .fill(studio.recorder.isRecording ? Color.white : CyberTheme.tally)
                        .frame(width: 9, height: 9)
                    Text(studio.recorder.isRecording
                         ? "STOP & SAVE  •  " + formatTime(studio.recorder.elapsedSeconds)
                         : "START INTERNAL RECORDING")
                        .font(.system(size: 10, weight: .heavy, design: .monospaced))
                }
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(studio.recorder.isRecording ? CyberTheme.tally : CyberTheme.tally.opacity(0.28))
                .overlay(Rectangle().stroke(CyberTheme.tally, lineWidth: 1))
            }

            Text(studio.recorder.statusMessage)
                .font(.system(size: 9, design: .monospaced))
                .foregroundColor(studio.recorder.isRecording ? CyberTheme.tally : CyberTheme.mint)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8).padding(.vertical, 5)
                .background(CyberTheme.voidBg.opacity(0.65))
                .overlay(Rectangle().stroke(CyberTheme.copperDim, lineWidth: 0.7))

            // Codec Selector (HEVC 45M vs Apple ProRes 422)
            HStack(spacing: 5) {
                ForEach(RecordCodec.allCases) { c in
                    let sel = (studio.recordCodec == c)
                    Button(action: { studio.recordCodec = c }) {
                        Text(c.rawValue.uppercased())
                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                            .foregroundColor(sel ? CyberTheme.voidBg : CyberTheme.ink)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(sel ? CyberTheme.copper : CyberTheme.voidBg.opacity(0.5))
                            .overlay(Rectangle().stroke(sel ? CyberTheme.copper : CyberTheme.copperDim, lineWidth: 0.8))
                    }
                }
            }

            cyberToggle("Record Mic Audio (AAC 192k)", isOn: $studio.recorder.includeMicAudio, note: SaticonFieldGuide.recording)
            cyberToggle("Auto-Record When Going Live", isOn: $studio.recorder.autoRecordWithStream, note: SaticonFieldGuide.streaming)
            cyberToggle("16:9 Pillarbox (1920×1080) vs 4:3", isOn: $studio.pillarbox16x9, note: SaticonFieldGuide.recording)

            // B. YOUTUBE LIVE RTMP (Simultaneous over 5G / Wi-Fi!)
            cyberDivider("YOUTUBE LIVE RTMP (5G / WI-FI)")

            HStack(spacing: 6) {
                Button(action: {
                    studio.toggleStreaming {}
                }) {
                    HStack(spacing: 6) {
                        Image(systemName: "dot.radiowaves.left.and.right")
                            .font(.system(size: 10, weight: .bold))
                        Text(studio.youtube.isStreaming ? "END LIVE STREAM" : "GO LIVE TO YOUTUBE")
                            .font(.system(size: 10, weight: .heavy, design: .monospaced))
                    }
                    .foregroundColor(studio.youtube.isStreaming ? .white : CyberTheme.ice)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(studio.youtube.isStreaming ? CyberTheme.tally : CyberTheme.ice.opacity(0.16))
                    .overlay(Rectangle().stroke(studio.youtube.isStreaming ? CyberTheme.tally : CyberTheme.ice, lineWidth: 1))
                }

                Button(action: { withAnimation { showChatSubpanel = true } }) {
                    Text("CHAT")
                        .font(.system(size: 9, weight: .heavy, design: .monospaced))
                        .foregroundColor(CyberTheme.copper)
                        .padding(.horizontal, 10).padding(.vertical, 9)
                        .background(CyberTheme.voidBg.opacity(0.6))
                        .overlay(Rectangle().stroke(CyberTheme.copper, lineWidth: 1))
                }
            }

            Text(studio.youtube.statusText)
                .font(.system(size: 9, design: .monospaced))
                .foregroundColor(studio.youtube.isStreaming ? CyberTheme.tally : CyberTheme.inkDim)

            VStack(spacing: 6) {
                cyberTextField("RTMP URL", text: $studio.youtube.rtmpURL, secure: false)
                cyberTextField("YouTube Stream Key", text: $studio.youtube.streamKey, secure: true)
                cyberTextField("Live Video ID (for Chat)", text: $studio.youtubeVideoID, secure: false)
            }

            cyberToggle("Stream Mic Audio", isOn: $studio.youtube.includeMicAudio, note: SaticonFieldGuide.streaming)
            cyberSlider("Stream Bitrate", value: Binding(
                get: { Float(studio.youtube.bitrateMbps) },
                set: { studio.youtube.bitrateMbps = Double($0) }
            ), range: 3...15, pct: false, suffix: " Mbps", accent: CyberTheme.tally, note: SaticonFieldGuide.streaming)
        }
    }

    private var chatSubpanelView: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                Button(action: { withAnimation { showChatSubpanel = false } }) {
                    Text("◂ BACK")
                        .font(.system(size: 9, weight: .heavy, design: .monospaced))
                        .foregroundColor(CyberTheme.copper)
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .overlay(Rectangle().stroke(CyberTheme.copperDim, lineWidth: 0.85))
                }
                cyberTextField("YouTube Live Video ID or URL", text: $studio.youtubeVideoID, secure: false)
            }
            .padding(.horizontal, 8)
            .padding(.top, 8)

            if studio.youtubeVideoID.trimmingCharacters(in: .whitespaces).isEmpty {
                Spacer()
                Text("PASTE LIVE VIDEO ID ABOVE\nTO MONITOR CHAT IN DARK MARGIN")
                    .font(.system(size: 10, design: .monospaced))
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
    // REUSABLE Y2K CYBER-BROADCAST COMPONENTS
    // ========================================================================
    private func railIconButton(mod: RigModule, vertical: Bool) -> some View {
        let sel = (openModule == mod)
        return Button(action: { selectModule(mod) }) {
            Group {
                if vertical {
                    VStack(spacing: 3) {
                        HStack(spacing: 2) {
                            if sel {
                                Text("▸")
                                    .font(.system(size: 8, weight: .black))
                                    .foregroundColor(CyberTheme.mint)
                            }
                            Image(systemName: mod.icon)
                                .font(.system(size: 13, weight: .semibold))
                        }
                        Text(mod.rawValue)
                            .font(.system(size: 7.5, weight: .heavy, design: .monospaced))
                    }
                    .frame(width: 42, height: 42)
                } else {
                    VStack(spacing: 3) {
                        HStack(spacing: 2) {
                            if sel {
                                Text("▸")
                                    .font(.system(size: 8, weight: .black))
                                    .foregroundColor(CyberTheme.mint)
                            }
                            Image(systemName: mod.icon)
                                .font(.system(size: 13, weight: .semibold))
                        }
                        Text(mod.rawValue)
                            .font(.system(size: 8.5, weight: .heavy, design: .monospaced))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                }
            }
            .foregroundColor(sel ? CyberTheme.mint : CyberTheme.ink.opacity(0.82))
            .background(sel ? CyberTheme.headerBg : CyberTheme.glassDeep)
            .overlay(
                Rectangle().stroke(
                    sel ? CyberTheme.copper : CyberTheme.copperDim.opacity(0.55),
                    lineWidth: sel ? 1.25 : 0.75
                )
            )
        }
    }

    private func cyberRecButton(compact: Bool) -> some View {
        Button(action: { studio.toggleRecording() }) {
            HStack(spacing: 5) {
                RoundedRectangle(cornerRadius: studio.recorder.isRecording ? 1.5 : 5)
                    .fill(studio.recorder.isRecording ? Color.white : CyberTheme.tally)
                    .frame(width: 8, height: 8)
                Text(studio.recorder.isRecording
                     ? (compact ? formatTime(studio.recorder.elapsedSeconds) : "REC " + formatTime(studio.recorder.elapsedSeconds))
                     : "REC")
                    .font(.system(size: compact ? 8 : 9.5, weight: .heavy, design: .monospaced))
                    .foregroundColor(studio.recorder.isRecording ? .white : CyberTheme.ink)
            }
            .frame(width: compact ? 40 : nil)
            .padding(.horizontal, compact ? 2 : 9)
            .padding(.vertical, 6)
            .background(studio.recorder.isRecording ? CyberTheme.tally : CyberTheme.glassDeep)
            .overlay(Rectangle().stroke(studio.recorder.isRecording ? CyberTheme.tally : CyberTheme.tally.opacity(0.7), lineWidth: 1))
        }
    }

    private func cyberDivider(_ title: String) -> some View {
        HStack(spacing: 6) {
            Text("// " + title)
                .font(.system(size: 8.5, weight: .heavy, design: .monospaced))
                .tracking(0.8)
                .foregroundColor(CyberTheme.copper)
            Rectangle().fill(CyberTheme.copperDim).frame(height: 0.75)
        }
        .padding(.top, 2)
    }

    private func infoDotButton(_ note: FieldNote) -> some View {
        Button(action: { inspectNote(note) }) {
            Text("?")
                .font(.system(size: 9, weight: .black, design: .monospaced))
                .foregroundColor(showFieldGuide && activeFieldNote == note ? CyberTheme.voidBg : CyberTheme.ice)
                .frame(width: 16, height: 16)
                .background(showFieldGuide && activeFieldNote == note ? CyberTheme.ice : CyberTheme.voidBg.opacity(0.6))
                .overlay(Rectangle().stroke(CyberTheme.iceDim, lineWidth: 0.75))
        }
    }

    private func cyberActionChip(_ title: String, active: Bool, accent: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 9, weight: .heavy, design: .monospaced))
                .foregroundColor(active ? CyberTheme.voidBg : CyberTheme.ink)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .background(active ? accent : CyberTheme.voidBg.opacity(0.55))
                .overlay(Rectangle().stroke(active ? accent : CyberTheme.copperDim, lineWidth: 0.85))
        }
    }

    private func presetButton(_ title: String, id: String, accent: Color, action: @escaping () -> Void) -> some View {
        let sel = (studio.activePreset == id)
        return Button(action: action) {
            HStack(spacing: 4) {
                if sel {
                    Text("▸")
                        .font(.system(size: 9, weight: .black))
                        .foregroundColor(CyberTheme.voidBg)
                }
                Text(title)
                    .font(.system(size: 9, weight: .heavy, design: .monospaced))
                    .lineLimit(1)
            }
            .foregroundColor(sel ? CyberTheme.voidBg : CyberTheme.ink)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7)
            .background(sel ? accent : CyberTheme.voidBg.opacity(0.55))
            .overlay(Rectangle().stroke(sel ? accent : CyberTheme.copperDim, lineWidth: 0.85))
        }
    }

    private func cyberToggle(_ label: String, isOn: Binding<Bool>, note: FieldNote) -> some View {
        HStack(spacing: 6) {
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(CyberTheme.ink)
                .lineLimit(1)
            Spacer(minLength: 4)
            infoDotButton(note)
            Toggle("", isOn: isOn)
                .labelsHidden()
                .tint(CyberTheme.mint)
                .scaleEffect(0.84)
        }
    }

    private func cyberSlider(
        _ label: String,
        value: Binding<Float>,
        range: ClosedRange<Float>,
        pct: Bool,
        signed: Bool = false,
        suffix: String = "",
        accent: Color,
        note: FieldNote
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                Text(label)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(CyberTheme.ink.opacity(0.9))
                    .lineLimit(1)
                Spacer(minLength: 4)
                let v = value.wrappedValue
                let txt: String = {
                    if pct {
                        let p = Int(round(v * 100))
                        return (signed && p > 0 ? "+" : "") + "\(p)%"
                    }
                    return (signed && v > 0 ? "+" : "") + String(format: "%.2f", v) + suffix
                }()
                Text(txt)
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundColor(accent)
                infoDotButton(note)
            }
            Slider(value: value, in: range).tint(accent)
        }
    }

    private func saaCyberSlider(_ label: String, value: Binding<Double>, range: ClosedRange<Double>, reg: UInt8, note: FieldNote) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                Text(label)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(CyberTheme.ink.opacity(0.9))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(String(format: "0x%02X", Int(value.wrappedValue)))
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundColor(CyberTheme.ice)
                infoDotButton(note)
            }
            Slider(value: value, in: range, step: 1)
                .tint(CyberTheme.ice)
                .onChange(of: value.wrappedValue) { _, v in
                    studio.hardware.setSAA(reg: reg, val: UInt8(Int(v) & 0xFF))
                }
        }
    }

    private func cyberTextField(_ placeholder: String, text: Binding<String>, secure: Bool) -> some View {
        Group {
            if secure {
                SecureField(placeholder, text: text)
            } else {
                TextField(placeholder, text: text)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
            }
        }
        .font(.system(size: 10.5, design: .monospaced))
        .foregroundColor(CyberTheme.ink)
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(CyberTheme.voidBg.opacity(0.75))
        .overlay(Rectangle().stroke(CyberTheme.copperDim, lineWidth: 0.8))
    }

    private func telemetryLine(_ key: String, _ val: String, color: Color) -> some View {
        HStack(spacing: 6) {
            Text(key)
                .font(.system(size: 8.5, weight: .heavy, design: .monospaced))
                .foregroundColor(CyberTheme.inkDim)
                .frame(width: 30, alignment: .leading)
            Text(val)
                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                .foregroundColor(color)
                .lineLimit(1)
        }
    }

    private func formatTime(_ secs: Int) -> String {
        String(format: "%02d:%02d", secs / 60, secs % 60)
    }
}
