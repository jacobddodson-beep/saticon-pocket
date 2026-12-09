import Combine
import SwiftUI
import UniformTypeIdentifiers

enum ActiveDrawer: String, CaseIterable, Identifiable {
    case span    = "SPAN"
    case grade   = "Grade"
    case comb    = "CCU"
    case silicon = "VRD"
    case youtube = "Live"
    case chat    = "Chat"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .span:    return "sparkles"
        case .grade:   return "slider.horizontal.3"
        case .comb:    return "waveform.path.ecg"
        case .silicon: return "cpu"
        case .youtube: return "dot.radiowaves.left.and.right"
        case .chat:    return "bubble.left.and.bubble.right"
        }
    }

    var title: String {
        switch self {
        case .span:    return "ANE SPAN & Tube Grain"
        case .grade:   return "16-Bit Color & .cube LUT"
        case .comb:    return "Ikegami CCU & 3D Comb"
        case .silicon: return "VRD-MC3 Hardware Silicon"
        case .youtube: return "YouTube Live & Recording"
        case .chat:    return "YouTube Live Chat"
        }
    }
}

/// Master App State bridging UDP MPEG-2 Ingest -> Metal + CoreML ANE 59.94p Engine -> Preview + ProRes Recorder + YouTube RTMP.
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

    var spanBadgeText: String {
        guard let eng = engine else { return "NO GPU" }
        if !eng.spanEngine.isReady { return "LANCZOS" }
        if uniforms.bypass != 0 { return "RAW" }
        if uniforms.spanEnabled == 0 || uniforms.spanBlend <= 0.001 { return "SPAN OFF" }
        return String(format: "SPAN %d%%", Int(round(uniforms.spanBlend * 100)))
    }

    var isLiveOrRec: Bool {
        recorder.isRecording || youtube.isStreaming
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

// MARK: - Broadcast Cinema Palette
private enum BroadcastTheme {
    static let bg          = Color(red: 0.035, green: 0.04, blue: 0.055)
    static let surface     = Color(red: 0.08, green: 0.09, blue: 0.12)
    static let surfaceHi   = Color(red: 0.13, green: 0.15, blue: 0.20)
    static let border      = Color.white.opacity(0.10)
    static let amber       = Color(red: 1.0, green: 0.68, blue: 0.22)
    static let violet      = Color(red: 0.69, green: 0.45, blue: 1.0)
    static let green       = Color(red: 0.22, green: 0.85, blue: 0.56)
    static let cyan        = Color(red: 0.30, green: 0.80, blue: 1.0)
    static let tallyRed    = Color(red: 0.94, green: 0.24, blue: 0.24)
}

// MARK: - Main Adaptive Cinema Monitor View
struct ContentView: View {
    @StateObject private var studio = SaticonStudioModel()
    @State private var portraitTab: ActiveDrawer = .span
    @State private var landscapeDrawer: ActiveDrawer? = nil
    @State private var showHudInLandscape: Bool = true
    @State private var showLutPicker = false

    var body: some View {
        GeometryReader { geo in
            let isLandscape = geo.size.width > geo.size.height

            ZStack {
                BroadcastTheme.bg.ignoresSafeArea()

                if isLandscape {
                    landscapeLayout(size: geo.size)
                } else {
                    portraitLayout(size: geo.size)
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

    // MARK: - PORTRAIT LAYOUT (Blackmagic Camera Handheld Rig Style)
    private func portraitLayout(size: CGSize) -> some View {
        VStack(spacing: 0) {
            // 1. Clean Top Telemetry Header
            portraitTopBar
                .padding(.horizontal, 12)
                .padding(.top, 6)
                .padding(.bottom, 8)

            // 2. Full-Width 4:3 Cinema Viewfinder
            viewfinderCanvas(isLandscape: false)
                .aspectRatio(studio.pillarbox16x9 ? (16.0 / 9.0) : (4.0 / 3.0), contentMode: .fit)
                .frame(maxWidth: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(
                            studio.isLiveOrRec ? BroadcastTheme.tallyRed : BroadcastTheme.border,
                            lineWidth: studio.isLiveOrRec ? 2.5 : 1
                        )
                )
                .padding(.horizontal, 10)

            // 3. Cinema Transport Row (LIVE | Shutter REC | Quick Preset)
            portraitTransportBar
                .padding(.horizontal, 14)
                .padding(.vertical, 10)

            // 4. Segmented Broadcast Tool Tabs
            segmentedTabBar(selection: $portraitTab, allowDeselect: false)
                .padding(.horizontal, 10)
                .padding(.bottom, 8)

            // 5. Dedicated Inspector Deck
            drawerContent(for: portraitTab)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(BroadcastTheme.surface)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(BroadcastTheme.border, lineWidth: 1)
                )
                .padding(.horizontal, 10)
                .padding(.bottom, 8)
        }
    }

    private var portraitTopBar: some View {
        HStack(spacing: 6) {
            telemetryChip(
                dot: studio.hardware.usbEthernetConnected ? BroadcastTheme.green : BroadcastTheme.amber,
                text: studio.hardware.usbEthernetConnected ? studio.hardware.usbLocalIP : "VRD WAIT"
            )
            telemetryChip(
                dot: studio.renderFps > 45 ? BroadcastTheme.green : (studio.renderFps > 1 ? BroadcastTheme.amber : .gray),
                text: String(format: "%.0ffps", studio.renderFps > 0.1 ? studio.renderFps : studio.receiver.fps)
            )
            telemetryChip(
                dot: studio.uniforms.spanEnabled != 0 ? BroadcastTheme.violet : .gray,
                text: studio.spanBadgeText
            )

            Spacer(minLength: 4)

            compactIconButton(
                label: studio.uniforms.bypass == 0 ? "GPU" : "RAW",
                active: studio.uniforms.bypass == 0,
                tint: studio.uniforms.bypass == 0 ? BroadcastTheme.green : BroadcastTheme.amber
            ) {
                studio.uniforms.bypass = (studio.uniforms.bypass == 0) ? 1 : 0
            }

            compactIconButton(label: "★", active: true, tint: BroadcastTheme.amber) {
                studio.applyGoldMaster()
            }
        }
    }

    private var portraitTransportBar: some View {
        HStack(spacing: 12) {
            // Left: YouTube GO LIVE button
            Button(action: toggleYouTubeLive) {
                HStack(spacing: 5) {
                    Image(systemName: "dot.radiowaves.left.and.right")
                        .font(.system(size: 12, weight: .bold))
                    Text(studio.youtube.isStreaming ? "LIVE" : "STREAM")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                }
                .foregroundColor(studio.youtube.isStreaming ? .white : .white.opacity(0.85))
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(studio.youtube.isStreaming ? BroadcastTheme.tallyRed : BroadcastTheme.surfaceHi)
                .clipShape(Capsule())
                .overlay(Capsule().stroke(studio.youtube.isStreaming ? BroadcastTheme.tallyRed : BroadcastTheme.border, lineWidth: 1))
            }

            Spacer()

            // Center: Iconic Cinema Circular Record Shutter
            VStack(spacing: 2) {
                recordShutterButton(size: 52)
                if studio.recorder.isRecording {
                    Text(formatTime(studio.recorder.elapsedSeconds))
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(BroadcastTheme.tallyRed)
                }
            }

            Spacer()

            // Right: Quick Demo + Safe Guides toggles
            HStack(spacing: 6) {
                Button(action: { studio.showGuides.toggle() }) {
                    Image(systemName: "viewfinder")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(studio.showGuides ? BroadcastTheme.amber : .white.opacity(0.75))
                        .frame(width: 36, height: 36)
                        .background(BroadcastTheme.surfaceHi)
                        .clipShape(Circle())
                        .overlay(Circle().stroke(studio.showGuides ? BroadcastTheme.amber : BroadcastTheme.border, lineWidth: 1))
                }

                Button(action: { studio.toggleDemo() }) {
                    Text(studio.receiver.demoMode ? "DEMO" : "BARS")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(studio.receiver.demoMode ? .black : .white.opacity(0.8))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 9)
                        .background(studio.receiver.demoMode ? BroadcastTheme.violet : BroadcastTheme.surfaceHi)
                        .clipShape(Capsule())
                        .overlay(Capsule().stroke(BroadcastTheme.border, lineWidth: 1))
                }
            }
        }
    }

    // MARK: - LANDSCAPE LAYOUT (Full-Bleed Field Cinema Monitor)
    private func landscapeLayout(size: CGSize) -> some View {
        HStack(spacing: 0) {
            // Left / Main Full-Height Live Viewfinder + Floating Cinema HUD
            ZStack {
                viewfinderCanvas(isLandscape: true)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            showHudInLandscape.toggle()
                        }
                    }

                // Red Tally Border when Recording or Live
                if studio.isLiveOrRec {
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(BroadcastTheme.tallyRed.opacity(0.9), lineWidth: 3)
                        .padding(4)
                        .allowsHitTesting(false)
                }

                if showHudInLandscape {
                    VStack(spacing: 0) {
                        landscapeTopBar
                        Spacer()
                        landscapeBottomDock
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .transition(.opacity)
                }
            }

            // Optional Slide-In Broadcast Sidebar (shrinks monitor smoothly, never covers subject!)
            if let openTab = landscapeDrawer {
                VStack(spacing: 0) {
                    HStack {
                        Label(openTab.title, systemImage: openTab.icon)
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(BroadcastTheme.amber)
                        Spacer()
                        Button(action: { withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) { landscapeDrawer = nil } }) {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 18))
                                .foregroundColor(.white.opacity(0.55))
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(BroadcastTheme.surfaceHi.opacity(0.75))

                    Divider().background(BroadcastTheme.border)

                    drawerContent(for: openTab)
                }
                .frame(width: min(320, size.width * 0.42))
                .background(BroadcastTheme.surface.opacity(0.96))
                .overlay(Rectangle().frame(width: 1).foregroundColor(BroadcastTheme.border), alignment: .leading)
                .transition(.move(edge: .trailing))
            }
        }
    }

    private var landscapeTopBar: some View {
        HStack(spacing: 7) {
            telemetryChip(
                dot: studio.hardware.usbEthernetConnected ? BroadcastTheme.green : BroadcastTheme.amber,
                text: studio.hardware.usbEthernetConnected ? "VRD \(studio.hardware.usbLocalIP)" : "VRD UNPLUGGED"
            )
            telemetryChip(
                dot: studio.hardware.internetAvailable ? BroadcastTheme.cyan : BroadcastTheme.tallyRed,
                text: studio.hardware.internetAvailable ? "NET OK" : "OFFLINE"
            )
            telemetryChip(
                dot: studio.uniforms.spanEnabled != 0 ? BroadcastTheme.violet : .gray,
                text: studio.spanBadgeText
            )
            telemetryChip(
                dot: studio.renderFps > 45 ? BroadcastTheme.green : (studio.renderFps > 1 ? BroadcastTheme.amber : .gray),
                text: String(format: "%.1fp • %d×1080", studio.renderFps > 0.1 ? studio.renderFps : studio.receiver.fps, studio.uniforms.outWidth)
            )

            Spacer()

            compactIconButton(label: studio.receiver.demoMode ? "DEMO ON" : "DEMO", active: studio.receiver.demoMode, tint: BroadcastTheme.violet) {
                studio.toggleDemo()
            }
            compactIconButton(label: studio.uniforms.bypass == 0 ? "GPU" : "RAW A/B", active: studio.uniforms.bypass == 0, tint: studio.uniforms.bypass == 0 ? BroadcastTheme.green : BroadcastTheme.amber) {
                studio.uniforms.bypass = (studio.uniforms.bypass == 0) ? 1 : 0
            }
            compactIconButton(label: "★ GOLD", active: true, tint: BroadcastTheme.amber) {
                studio.applyGoldMaster()
            }
        }
    }

    private var landscapeBottomDock: some View {
        HStack(spacing: 10) {
            // Cinema Record + Live Capsule
            HStack(spacing: 10) {
                recordShutterButton(size: 40)
                if studio.recorder.isRecording {
                    Text(formatTime(studio.recorder.elapsedSeconds))
                        .font(.system(size: 12, weight: .bold, design: .monospaced))
                        .foregroundColor(BroadcastTheme.tallyRed)
                }

                Button(action: toggleYouTubeLive) {
                    HStack(spacing: 4) {
                        Image(systemName: "dot.radiowaves.left.and.right")
                            .font(.system(size: 11, weight: .bold))
                        Text(studio.youtube.isStreaming ? "LIVE" : "YT")
                            .font(.system(size: 11, weight: .bold, design: .monospaced))
                    }
                    .foregroundColor(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(studio.youtube.isStreaming ? BroadcastTheme.tallyRed : Color.white.opacity(0.14))
                    .clipShape(Capsule())
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.ultraThinMaterial)
            .clipShape(Capsule())
            .overlay(Capsule().stroke(BroadcastTheme.border, lineWidth: 1))

            Spacer()

            // Frosted Broadcast Inspector Tabs
            HStack(spacing: 4) {
                ForEach(ActiveDrawer.allCases) { tab in
                    let isSel = (landscapeDrawer == tab)
                    Button(action: {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                            landscapeDrawer = isSel ? nil : tab
                        }
                    }) {
                        HStack(spacing: 4) {
                            Image(systemName: tab.icon)
                                .font(.system(size: 11, weight: .semibold))
                            Text(tab.rawValue)
                                .font(.system(size: 11, weight: .bold))
                        }
                        .foregroundColor(isSel ? .black : .white.opacity(0.9))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(isSel ? (tab == .span ? BroadcastTheme.violet : BroadcastTheme.amber) : Color.clear)
                        .clipShape(Capsule())
                    }
                }
            }
            .padding(4)
            .background(.ultraThinMaterial)
            .clipShape(Capsule())
            .overlay(Capsule().stroke(BroadcastTheme.border, lineWidth: 1))
        }
    }

    // MARK: - Viewfinder Canvas + Standby Slate + Safe Guides
    private func viewfinderCanvas(isLandscape: Bool) -> some View {
        ZStack {
            MetalPreviewView(coordinator: studio.previewCoordinator)

            // Broadcast Safe-Area & Center Crosshair Overlay
            if studio.showGuides && studio.previewCoordinator.hasFrame {
                GeometryReader { g in
                    ZStack {
                        Rectangle()
                            .stroke(Color.white.opacity(0.28), style: StrokeStyle(lineWidth: 1, dash: [5, 5]))
                            .frame(width: g.size.width * 0.90, height: g.size.height * 0.90)
                        Path { p in
                            let cx = g.size.width * 0.5
                            let cy = g.size.height * 0.5
                            p.move(to: CGPoint(x: cx - 10, y: cy)); p.addLine(to: CGPoint(x: cx + 10, y: cy))
                            p.move(to: CGPoint(x: cx, y: cy - 10)); p.addLine(to: CGPoint(x: cx, y: cy + 10))
                        }
                        .stroke(BroadcastTheme.amber.opacity(0.65), lineWidth: 1.2)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .allowsHitTesting(false)
            }

            // Sleek Broadcast Standby Slate (replaces blank black void before VRD-MC3 connects!)
            if !studio.previewCoordinator.hasFrame {
                VStack(spacing: 10) {
                    Image(systemName: studio.hardware.usbEthernetConnected ? "antenna.radiowaves.left.and.right" : "cable.connector")
                        .font(.system(size: isLandscape ? 30 : 26, weight: .light))
                        .foregroundColor(studio.hardware.usbEthernetConnected ? BroadcastTheme.green : BroadcastTheme.amber)

                    Text("SATICON POCKET")
                        .font(.system(size: 13, weight: .heavy, design: .monospaced))
                        .tracking(2.0)
                        .foregroundColor(.white.opacity(0.92))

                    Text(studio.hardware.usbEthernetConnected
                         ? "VRD-MC3 Linked (\(studio.hardware.usbLocalIP)) • Waiting for Direct Print Video (UDP :5000)"
                         : "Connect Sony VRD-MC3 (Rear USB-B → USB-C) & Enter Direct Print")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(.white.opacity(0.55))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)

                    Button(action: { studio.toggleDemo() }) {
                        Label("Launch Color-Bar Test Signal", systemImage: "play.fill")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(.black)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(BroadcastTheme.amber)
                            .clipShape(Capsule())
                    }
                    .padding(.top, 4)
                }
                .padding(16)
            }
        }
    }

    // MARK: - Segmented Tab Bar (Portrait)
    private func segmentedTabBar(selection: Binding<ActiveDrawer>, allowDeselect: Bool) -> some View {
        HStack(spacing: 4) {
            ForEach(ActiveDrawer.allCases) { tab in
                let isSel = (selection.wrappedValue == tab)
                Button(action: {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        selection.wrappedValue = tab
                    }
                }) {
                    VStack(spacing: 3) {
                        Image(systemName: tab.icon)
                            .font(.system(size: 13, weight: .semibold))
                        Text(tab.rawValue)
                            .font(.system(size: 10, weight: .bold))
                    }
                    .foregroundColor(isSel ? .black : .white.opacity(0.75))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .background(isSel ? (tab == .span ? BroadcastTheme.violet : BroadcastTheme.amber) : Color.clear)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
        }
        .padding(4)
        .background(BroadcastTheme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 13, style: .continuous).stroke(BroadcastTheme.border, lineWidth: 1))
    }

    // MARK: - Inspector Drawer Content
    @ViewBuilder
    private func drawerContent(for tab: ActiveDrawer) -> some View {
        if tab == .chat {
            chatPanel
        } else {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 14) {
                    switch tab {
                    case .span:
                        spanInspector
                    case .grade:
                        gradeInspector
                    case .comb:
                        combInspector
                    case .silicon:
                        siliconInspector
                    case .youtube:
                        youtubeInspector
                    case .chat:
                        EmptyView()
                    }
                }
                .padding(14)
            }
        }
    }

    private var spanInspector: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("A19 PRO NEURAL ENGINE • 2xLiveActionV1_SPAN")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(BroadcastTheme.violet)
                    Text(studio.aneModeSummary)
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundColor(studio.renderFps >= 50 ? BroadcastTheme.green : BroadcastTheme.amber)
                }
                Spacer()
                Toggle("", isOn: Binding(
                    get: { studio.uniforms.spanEnabled != 0 },
                    set: { studio.uniforms.spanEnabled = $0 ? 1 : 0 }
                ))
                .labelsHidden()
                .tint(BroadcastTheme.violet)
            }

            // 60p SPAN Pacing Mode (Auto 60p / Smart Motion-Adaptive 60p / Force Dual 60p)
            Picker("SPAN Pacing", selection: $studio.spanRateMode) {
                ForEach(SpanRateMode.allCases) { m in
                    Text(m.shortLabel).tag(m)
                }
            }
            .pickerStyle(.segmented)

            // 4 One-Tap Live Look Presets
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                presetChip("Bypass (0%)", id: "bypass", accent: .gray) { studio.applySpanPreset("bypass") }
                presetChip("Panel 2 • Subtle", id: "panel2", accent: BroadcastTheme.cyan) { studio.applySpanPreset("panel2") }
                presetChip("Panel 3 • Rich", id: "panel3", accent: BroadcastTheme.amber) { studio.applySpanPreset("panel3") }
                presetChip("Panel 4 • Ikegami", id: "panel4", accent: BroadcastTheme.violet) { studio.applySpanPreset("panel4") }
            }

            sectionDivider

            broadcastSlider("SPAN Optical Blend", value: $studio.uniforms.spanBlend, range: 0...1, pct: true, tint: BroadcastTheme.violet)
            broadcastSlider("Real Saticon Grain Transfer", value: $studio.uniforms.realGrain, range: 0...1.5, pct: true, tint: BroadcastTheme.amber)
            broadcastSlider("Broadcast Preamp Micro-Grain", value: $studio.uniforms.microGrain, range: 0...1, pct: true, tint: BroadcastTheme.amber)
        }
    }

    private var gradeInspector: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Button(action: { studio.killSaticonGreenCast() }) {
                    Label("Kill Green Cast (+28%)", systemImage: "wand.and.stars")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(BroadcastTheme.violet.opacity(0.85))
                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
                Button(action: { studio.resetColorGrade() }) {
                    Text("Reset")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(.white.opacity(0.85))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(BroadcastTheme.surfaceHi)
                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
            }

            broadcastSlider("Tint (Green ↔ Magenta)", value: $studio.uniforms.wbTint, range: -1...1, pct: true, signed: true, tint: BroadcastTheme.violet)
            broadcastSlider("Temp (Cool ↔ Warm)", value: $studio.uniforms.wbTemp, range: -1...1, pct: true, signed: true, tint: BroadcastTheme.amber)
            broadcastSlider("Exposure (EV)", value: $studio.uniforms.gradeExp, range: -1...1, pct: false, signed: true, suffix: " EV", tint: BroadcastTheme.amber)
            broadcastSlider("Blacks / Lift", value: $studio.uniforms.gradeBlacks, range: -0.25...0.25, pct: true, signed: true, tint: BroadcastTheme.amber)
            broadcastSlider("Contrast", value: $studio.uniforms.gradeContrast, range: 0.5...1.5, pct: true, tint: BroadcastTheme.amber)
            broadcastSlider("Saturation", value: $studio.uniforms.gradeSat, range: 0...2, pct: true, tint: BroadcastTheme.amber)

            sectionDivider

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("PREMIERE .CUBE 3D LUT")
                        .font(.system(size: 10, weight: .bold, design: .monospaced))
                        .foregroundColor(BroadcastTheme.cyan)
                    Text(studio.loadedLutName)
                        .font(.system(size: 11))
                        .foregroundColor(.white.opacity(0.75))
                        .lineLimit(1)
                }
                Spacer()
                Button("Import") { showLutPicker = true }
                    .font(.system(size: 11, weight: .bold))
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(BroadcastTheme.cyan.opacity(0.22))
                    .foregroundColor(BroadcastTheme.cyan)
                    .clipShape(Capsule())
                Button("Clear") {
                    studio.engine?.clearLUT()
                    studio.loadedLutName = "None"
                    studio.uniforms.lutStrength = 0
                }
                .font(.system(size: 11, weight: .semibold))
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background(BroadcastTheme.surfaceHi)
                .foregroundColor(.white.opacity(0.75))
                .clipShape(Capsule())
            }
            broadcastSlider("3D LUT Strength", value: $studio.uniforms.lutStrength, range: 0...1, pct: true, tint: BroadcastTheme.cyan)
        }
    }

    private var combInspector: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text("IKEGAMI ITC-730A CCU")
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundColor(BroadcastTheme.cyan)
            Toggle("Broadcast Overscan Crop (Trim VBI/Blanking)", isOn: Binding(
                get: { studio.uniforms.overscanCrop != 0 },
                set: { studio.uniforms.overscanCrop = $0 ? 1 : 0 }
            ))
            .font(.system(size: 12, weight: .medium))
            .tint(BroadcastTheme.cyan)
            broadcastSlider("Contour Detail (DTL)", value: $studio.uniforms.ikegamiDtl, range: 0...1.2, pct: true, tint: BroadcastTheme.cyan)
            broadcastSlider("2D Chroma Deblock", value: $studio.uniforms.chromaDeblock, range: 0...1, pct: true, tint: BroadcastTheme.cyan)
            broadcastSlider("3×3 Broadcast Matrix", value: $studio.uniforms.ikegamiMatrix, range: 0...1, pct: true, tint: BroadcastTheme.cyan)

            sectionDivider

            Text("3D COMB & OPTICAL-FLOW MCTF")
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundColor(BroadcastTheme.green)
            broadcastSlider("Optical-Flow YCbCr MCTF", value: $studio.uniforms.mctf, range: 0...1, pct: true, tint: BroadcastTheme.green)
            broadcastSlider("3D Temporal Comb", value: $studio.uniforms.comb3d, range: 0...1, pct: true, tint: BroadcastTheme.green)
            broadcastSlider("15-Tap 3.58 MHz Notch", value: $studio.uniforms.edgeNotch, range: 0...1, pct: true, tint: BroadcastTheme.green)
            broadcastSlider("Double-Zero Edge Trap", value: $studio.uniforms.edgeTrap, range: 0...1, pct: true, tint: BroadcastTheme.green)
            broadcastSlider("3D Chroma Comb", value: $studio.uniforms.chroma3d, range: 0...1, pct: true, tint: BroadcastTheme.green)
            broadcastSlider("Anti-Nyquist 6.75 MHz", value: $studio.uniforms.nyquistClean, range: 0...1, pct: true, tint: BroadcastTheme.green)
            broadcastSlider("Luma-Guided 4:4:4", value: $studio.uniforms.guidedChroma, range: 0...1, pct: true, tint: BroadcastTheme.green)

            sectionDivider

            broadcastSlider("Chroma Align X", value: $studio.uniforms.chromaDx, range: -4...4, pct: false, signed: true, suffix: " px", tint: BroadcastTheme.amber)
            broadcastSlider("Chroma Align Y", value: $studio.uniforms.chromaDy, range: -4...4, pct: false, signed: true, suffix: " px", tint: BroadcastTheme.amber)
        }
    }

    private var siliconInspector: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text("PHILIPS SAA7115H • UDP 10.77.0.1:12346")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundColor(BroadcastTheme.cyan)
                Spacer()
            }
            Text(studio.hardware.lastCommandStatus)
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(BroadcastTheme.green)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(BroadcastTheme.bg)
                .clipShape(RoundedRectangle(cornerRadius: 8))

            Toggle("Crystal TV-Mode PLL (0x08=0x60)", isOn: $studio.saaTVPLL)
                .font(.system(size: 12, weight: .medium))
                .tint(BroadcastTheme.cyan)
                .onChange(of: studio.saaTVPLL) { _, on in
                    studio.hardware.setSAA(reg: 0x08, val: on ? 0x60 : 0x78)
                }
            Toggle("Manual Analog PGA (0x03=0x71)", isOn: $studio.saaManualPGA)
                .font(.system(size: 12, weight: .medium))
                .tint(BroadcastTheme.cyan)
                .onChange(of: studio.saaManualPGA) { _, on in
                    studio.hardware.setSAA(reg: 0x03, val: on ? 0x71 : 0x70)
                }

            saaSlider("Analog PGA Gain (0x04)", value: $studio.saaPGAGain, range: 32...248, reg: 0x04)
            saaSlider("9-Bit Brightness (0x0A)", value: $studio.saaBrightness, range: 64...192, reg: 0x0A)
            saaSlider("9-Bit Contrast (0x0B)", value: $studio.saaContrast, range: 32...127, reg: 0x0B)
            saaSlider("9-Bit Saturation (0x0C)", value: $studio.saaSaturation, range: 16...127, reg: 0x0C)
            saaSlider("9-Bit Hue (0x0D)", value: $studio.saaHue, range: 0...255, reg: 0x0D)
        }
    }

    private var youtubeInspector: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("SIMULTANEOUS RECORD + YOUTUBE LIVE (5G/WI-FI)")
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundColor(BroadcastTheme.amber)

            Text(studio.youtube.statusText)
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(studio.youtube.isStreaming ? BroadcastTheme.tallyRed : .white.opacity(0.75))
                .padding(.horizontal, 10).padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(BroadcastTheme.bg)
                .clipShape(RoundedRectangle(cornerRadius: 8))

            VStack(alignment: .leading, spacing: 6) {
                TextField("RTMP URL", text: $studio.youtube.rtmpURL)
                    .textFieldStyle(.roundedBorder).font(.caption)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
                SecureField("YouTube Stream Key", text: $studio.youtube.streamKey)
                    .textFieldStyle(.roundedBorder).font(.caption)
                TextField("Live Video ID (for Chat)", text: $studio.youtubeVideoID)
                    .textFieldStyle(.roundedBorder).font(.caption)
                    .autocorrectionDisabled().textInputAutocapitalization(.never)
            }

            Toggle("16:9 Pillarbox (1920×1080) vs Native 4:3", isOn: $studio.pillarbox16x9)
                .font(.system(size: 12)).tint(BroadcastTheme.amber)
            Toggle("Include iPhone Mic Audio", isOn: $studio.youtube.includeMicAudio)
                .font(.system(size: 12)).tint(BroadcastTheme.amber)

            HStack {
                Text("Photos Record Codec").font(.system(size: 12))
                Spacer()
                Picker("", selection: $studio.recordCodec) {
                    ForEach(RecordCodec.allCases) { c in Text(c.rawValue).tag(c) }
                }
                .labelsHidden()
                .pickerStyle(.menu)
            }

            broadcastSlider("YouTube Bitrate", value: Binding(
                get: { Float(studio.youtube.bitrateMbps) },
                set: { studio.youtube.bitrateMbps = Double($0) }
            ), range: 3...15, pct: false, suffix: " Mbps", tint: BroadcastTheme.tallyRed)
        }
    }

    private var chatPanel: some View {
        VStack(spacing: 8) {
            TextField("Paste YouTube Live Video ID or URL", text: $studio.youtubeVideoID)
                .textFieldStyle(.roundedBorder)
                .font(.caption)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .padding(.horizontal, 12)
                .padding(.top, 10)

            if studio.youtubeVideoID.trimmingCharacters(in: .whitespaces).isEmpty {
                Spacer()
                VStack(spacing: 8) {
                    Image(systemName: "bubble.left.and.bubble.right")
                        .font(.system(size: 28, weight: .light))
                        .foregroundColor(.white.opacity(0.35))
                    Text("Paste your YouTube Live Video ID above\nto monitor live chat while filming.")
                        .font(.caption)
                        .foregroundColor(.white.opacity(0.5))
                        .multilineTextAlignment(.center)
                }
                Spacer()
            } else {
                YouTubeChatWebView(videoIDOrURL: studio.youtubeVideoID)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .padding([.horizontal, .bottom], 10)
            }
        }
    }

    // MARK: - Reusable Precision Broadcast Components
    private func recordShutterButton(size: CGFloat) -> some View {
        Button(action: {
            if studio.recorder.isRecording {
                studio.recorder.stopRecording()
            } else {
                studio.recorder.startRecording(
                    width: Int(studio.uniforms.outWidth),
                    height: Int(studio.uniforms.outHeight),
                    codec: studio.recordCodec
                )
            }
        }) {
            ZStack {
                Circle()
                    .stroke(Color.white.opacity(0.85), lineWidth: 2.5)
                    .frame(width: size, height: size)
                RoundedRectangle(cornerRadius: studio.recorder.isRecording ? 6 : size * 0.4, style: .continuous)
                    .fill(BroadcastTheme.tallyRed)
                    .frame(
                        width: studio.recorder.isRecording ? size * 0.42 : size * 0.76,
                        height: studio.recorder.isRecording ? size * 0.42 : size * 0.76
                    )
                    .animation(.spring(response: 0.22, dampingFraction: 0.75), value: studio.recorder.isRecording)
            }
        }
    }

    private func toggleYouTubeLive() {
        if studio.youtube.isStreaming {
            studio.youtube.stopStream()
        } else if studio.youtube.streamKey.isEmpty {
            portraitTab = .youtube
            withAnimation { landscapeDrawer = .youtube }
        } else {
            studio.youtube.startStream(
                width: Int(studio.uniforms.outWidth),
                height: Int(studio.uniforms.outHeight)
            )
        }
    }

    private func telemetryChip(dot: Color, text: String) -> some View {
        HStack(spacing: 5) {
            Circle().fill(dot).frame(width: 6, height: 6)
            Text(text)
                .font(.system(size: 10, weight: .bold, design: .monospaced))
                .foregroundColor(.white.opacity(0.92))
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(.ultraThinMaterial)
        .clipShape(Capsule())
        .overlay(Capsule().stroke(BroadcastTheme.border, lineWidth: 1))
    }

    private func compactIconButton(label: String, active: Bool, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 10, weight: .heavy, design: .monospaced))
                .foregroundColor(active ? .black : .white.opacity(0.85))
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(active ? tint : BroadcastTheme.surfaceHi)
                .clipShape(Capsule())
                .overlay(Capsule().stroke(active ? tint : BroadcastTheme.border, lineWidth: 1))
        }
    }

    private func presetChip(_ title: String, id: String, accent: Color, action: @escaping () -> Void) -> some View {
        let sel = (studio.activePreset == id)
        return Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(sel ? .black : .white.opacity(0.9))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9)
                .background(sel ? accent : BroadcastTheme.surfaceHi)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .stroke(sel ? accent : BroadcastTheme.border, lineWidth: 1)
                )
        }
    }

    private var sectionDivider: some View {
        Rectangle()
            .fill(BroadcastTheme.border)
            .frame(height: 1)
    }

    private func broadcastSlider(
        _ label: String,
        value: Binding<Float>,
        range: ClosedRange<Float>,
        pct: Bool,
        signed: Bool = false,
        suffix: String = "",
        tint: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(label)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.white.opacity(0.88))
                Spacer()
                let v = value.wrappedValue
                let txt: String = {
                    if pct {
                        let p = Int(round(v * 100))
                        return (signed && p > 0 ? "+" : "") + "\(p)%"
                    }
                    return (signed && v > 0 ? "+" : "") + String(format: "%.2f", v) + suffix
                }()
                Text(txt)
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundColor(tint)
            }
            Slider(value: value, in: range).tint(tint)
        }
    }

    private func saaSlider(_ label: String, value: Binding<Double>, range: ClosedRange<Double>, reg: UInt8) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(label)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.white.opacity(0.88))
                Spacer()
                Text(String(format: "0x%02X", Int(value.wrappedValue)))
                    .font(.system(size: 11, weight: .bold, design: .monospaced))
                    .foregroundColor(BroadcastTheme.cyan)
            }
            Slider(value: value, in: range, step: 1)
                .tint(BroadcastTheme.cyan)
                .onChange(of: value.wrappedValue) { _, v in
                    studio.hardware.setSAA(reg: reg, val: UInt8(Int(v) & 0xFF))
                }
        }
    }

    private func formatTime(_ secs: Int) -> String {
        String(format: "%02d:%02d", secs / 60, secs % 60)
    }
}
