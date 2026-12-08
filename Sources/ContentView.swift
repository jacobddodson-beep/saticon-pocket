import Combine
import SwiftUI
import UniformTypeIdentifiers

enum ActiveDrawer: String, CaseIterable {
    case none    = ""
    case span    = "SPAN & Grain"
    case grade   = "Grade & LUT"
    case comb    = "Comb & CCU"
    case silicon = "VRD Silicon"
    case youtube = "YouTube Live"
}

/// Master App State bridging UDP MPEG-2 Ingest -> Metal + CoreML ANE 59.94p Engine -> Preview + ProRes Recorder + YouTube RTMP!
final class SaticonStudioModel: ObservableObject {
    let engine = MetalSaticonEngine()
    let previewCoordinator: MetalPreviewCoordinator
    var receiver = MPEG2UDPReceiver()
    var hardware = VRDHardwareController()
    var recorder = MasterRecorder()
    var youtube  = YouTubeLiveManager()
    private var cancellables = Set<AnyCancellable>()

    @Published var uniforms = SaticonUniforms()
    @Published var pillarbox16x9: Bool = false {
        didSet { uniforms.outWidth = pillarbox16x9 ? 1920 : 1440 }
    }
    @Published var recordCodec: RecordCodec = .hevc10
    @Published var loadedLutName: String = "None"
    @Published var youtubeVideoID: String = ""
    @Published var showChat: Bool = false

    // Live VRD-MC3 Hardware Silicon mirror sliders
    @Published var saaBrightness: Double = 0x80
    @Published var saaContrast: Double   = 0x40
    @Published var saaSaturation: Double = 0x40
    @Published var saaHue: Double        = 0x00
    @Published var saaManualPGA: Bool    = false
    @Published var saaPGAGain: Double    = 0x90
    @Published var saaTVPLL: Bool        = true

    var spanStatusText: String {
        guard let eng = engine else { return "No GPU" }
        if !eng.spanEngine.isReady { return eng.spanEngine.statusLabel }
        if uniforms.spanEnabled == 0 || uniforms.spanBlend <= 0.001 { return "SPAN Bypass" }
        return String(format: "ANE SPAN %d%%", Int(round(uniforms.spanBlend * 100)))
    }

    init() {
        let dev = engine?.device ?? MTLCreateSystemDefaultDevice()!
        self.previewCoordinator = MetalPreviewCoordinator(device: dev)
        receiver.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        hardware.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        recorder.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        youtube.objectWillChange.sink  { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        wirePipeline()
        receiver.start(port: 5000)
    }

    private func wirePipeline() {
        receiver.onYUVFrame = { [weak self] y, ys, cb, cbs, cr, crs in
            guard let self = self, let eng = self.engine else { return }
            let u = self.uniforms
            let outFrames = eng.processInterlacedFrame(
                yData: y, yStride: ys,
                cbData: cb, cbStride: cbs,
                crData: cr, crStride: crs,
                uniforms: u
            )
            for pb in outFrames {
                self.previewCoordinator.submit(pb)
                self.recorder.append(pixelBuffer: pb)
                self.youtube.append(pixelBuffer: pb)
            }
        }
    }

    func applyGoldMaster() {
        var u = SaticonUniforms()
        u.outWidth = pillarbox16x9 ? 1920 : 1440
        uniforms = u
        engine?.clearLUT()
        loadedLutName = "None"
        saaBrightness = 0x80; saaContrast = 0x40; saaSaturation = 0x40; saaHue = 0x00
        saaManualPGA = false; saaPGAGain = 0x90; saaTVPLL = true
        hardware.applyGoldMasterSilicon()
    }

    func applySpanPreset(_ preset: String) {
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

struct ContentView: View {
    @StateObject private var studio = SaticonStudioModel()
    @State private var drawer: ActiveDrawer = .none
    @State private var showLutPicker = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            HStack(spacing: 0) {
                // Main Live 1440x1080p59.94 Viewfinder + Cinema HUD
                ZStack {
                    MetalPreviewView(coordinator: studio.previewCoordinator)
                        .ignoresSafeArea()

                    VStack {
                        topStatusBar
                        Spacer()
                        bottomControlBar
                    }
                    .padding(12)
                }

                // Optional Slide-Out YouTube Live Chat Panel
                if studio.showChat {
                    chatSidebar
                        .frame(width: 310)
                        .transition(.move(edge: .trailing))
                }

                // Optional Control Drawer
                if drawer != .none {
                    drawerSidebar
                        .frame(width: 330)
                        .transition(.move(edge: .trailing))
                }
            }
        }
        .preferredColorScheme(.dark)
        .fileImporter(isPresented: $showLutPicker, allowedContentTypes: [.data, .plainText]) { res in
            if case .success(let url) = res {
                studio.importCubeLUT(url: url)
            }
        }
    }

    private var topStatusBar: some View {
        HStack(spacing: 8) {
            statusPill(
                title: studio.hardware.usbEthernetConnected ? "VRD-MC3 \(studio.hardware.usbLocalIP)" : "VRD-MC3 Unplugged",
                color: studio.hardware.usbEthernetConnected ? .green : .orange
            )
            statusPill(
                title: studio.hardware.internetAvailable ? "5G/Wi-Fi OK" : "No Internet",
                color: studio.hardware.internetAvailable ? .cyan : .red
            )
            statusPill(
                title: studio.spanStatusText,
                color: studio.uniforms.spanEnabled != 0 ? .purple : .gray
            )
            statusPill(
                title: String(format: "%.1f fps • %dx1080", studio.receiver.fps, studio.uniforms.outWidth),
                color: .yellow
            )

            Spacer()

            Button(action: { studio.receiver.setDemoMode(!studio.receiver.demoMode) }) {
                Text(studio.receiver.demoMode ? "DEMO ON" : "DEMO")
                    .font(.caption.bold())
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(studio.receiver.demoMode ? Color.purple : Color.white.opacity(0.15))
                    .clipShape(Capsule())
            }

            Button(action: { studio.uniforms.bypass = (studio.uniforms.bypass == 0) ? 1 : 0 }) {
                Text(studio.uniforms.bypass == 0 ? "GPU ON" : "RAW A/B")
                    .font(.caption.bold())
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(studio.uniforms.bypass == 0 ? Color.green.opacity(0.75) : Color.orange)
                    .clipShape(Capsule())
            }

            Button(action: { studio.applyGoldMaster() }) {
                Text("★ GOLD")
                    .font(.caption.bold())
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(Color.orange.opacity(0.85))
                    .foregroundColor(.black)
                    .clipShape(Capsule())
            }
        }
    }

    private var bottomControlBar: some View {
        HStack(spacing: 8) {
            // Simultaneous Master Recorder Button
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
                HStack(spacing: 6) {
                    Circle().fill(studio.recorder.isRecording ? Color.red : Color.white).frame(width: 10, height: 10)
                    Text(studio.recorder.isRecording ? formatTime(studio.recorder.elapsedSeconds) : "REC")
                        .font(.caption.bold())
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(studio.recorder.isRecording ? Color.red.opacity(0.85) : Color.white.opacity(0.18))
                .clipShape(Capsule())
            }

            // Simultaneous YouTube Live RTMP Button
            Button(action: {
                if studio.youtube.isStreaming {
                    studio.youtube.stopStream()
                } else if studio.youtube.streamKey.isEmpty {
                    drawer = .youtube
                } else {
                    studio.youtube.startStream(
                        width: Int(studio.uniforms.outWidth),
                        height: Int(studio.uniforms.outHeight)
                    )
                }
            }) {
                Text(studio.youtube.isStreaming ? "● LIVE YT" : "GO LIVE")
                    .font(.caption.bold())
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(studio.youtube.isStreaming ? Color.red : Color.red.opacity(0.45))
                    .clipShape(Capsule())
            }

            Spacer()

            ForEach([ActiveDrawer.span, .grade, .comb, .silicon, .youtube], id: \.self) { tab in
                Button(action: { withAnimation { drawer = (drawer == tab) ? .none : tab } }) {
                    Text(tab.rawValue)
                        .font(.caption.bold())
                        .padding(.horizontal, 9).padding(.vertical, 8)
                        .background(drawer == tab ? Color.orange : (tab == .span ? Color.purple.opacity(0.55) : Color.black.opacity(0.65)))
                        .foregroundColor(drawer == tab ? .black : .white)
                        .clipShape(Capsule())
                }
            }

            Button(action: { withAnimation { studio.showChat.toggle() } }) {
                Text("Chat")
                    .font(.caption.bold())
                    .padding(.horizontal, 9).padding(.vertical, 8)
                    .background(studio.showChat ? Color.cyan : Color.black.opacity(0.65))
                    .foregroundColor(studio.showChat ? .black : .white)
                    .clipShape(Capsule())
            }
        }
    }

    private var chatSidebar: some View {
        VStack(spacing: 8) {
            HStack {
                Text("YouTube Live Chat").font(.headline)
                Spacer()
                Button("Hide") { withAnimation { studio.showChat = false } }.font(.caption)
            }
            TextField("YouTube Live Video ID or URL", text: $studio.youtubeVideoID)
                .textFieldStyle(.roundedBorder)
                .font(.caption)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            if studio.youtubeVideoID.trimmingCharacters(in: .whitespaces).isEmpty {
                Spacer()
                Text("Paste your YouTube Live Video ID\n(e.g. dQw4w9WgXcQ) to see live comments here.")
                    .font(.caption).foregroundColor(.secondary).multilineTextAlignment(.center)
                Spacer()
            } else {
                YouTubeChatWebView(videoIDOrURL: studio.youtubeVideoID)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }
        }
        .padding(10)
        .background(Color(red: 0.08, green: 0.09, blue: 0.13))
    }

    private var drawerSidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(drawer.rawValue).font(.headline).foregroundColor(.orange)
                    Spacer()
                    Button("Done") { withAnimation { drawer = .none } }.font(.caption)
                }

                switch drawer {
                case .span:
                    Text("A19 Pro Apple Neural Engine — 2xLiveActionV1_SPAN FP16 + Real Tube Grain")
                        .font(.caption2).foregroundColor(.purple)

                    HStack(spacing: 6) {
                        Button("ON") { studio.uniforms.spanEnabled = 1 }
                            .buttonStyle(.borderedProminent)
                            .tint(studio.uniforms.spanEnabled != 0 ? .green : .gray)
                        Button("Bypass (0%)") { studio.applySpanPreset("bypass") }
                            .buttonStyle(.bordered)
                    }

                    VStack(spacing: 6) {
                        HStack(spacing: 6) {
                            Button("Panel 2: Subtle") { studio.applySpanPreset("panel2") }
                                .buttonStyle(.bordered).font(.caption)
                            Button("Panel 3: Rich") { studio.applySpanPreset("panel3") }
                                .buttonStyle(.bordered).font(.caption)
                        }
                        Button("Panel 4: Ikegami 3-Tube (68% + Matrix + Tint)") {
                            studio.applySpanPreset("panel4")
                        }
                        .buttonStyle(.borderedProminent).tint(.purple).font(.caption)
                    }

                    Divider()
                    sliderRow("SPAN Optical Blend", value: $studio.uniforms.spanBlend, range: 0...1)
                    sliderRow("Real Saticon Grain Transfer", value: $studio.uniforms.realGrain, range: 0...1.5)
                    sliderRow("Broadcast Preamp Micro-Grain", value: $studio.uniforms.microGrain, range: 0...1)

                case .grade:
                    Button("Kill Saticon Green Cast (+28% Magenta)") {
                        studio.killSaticonGreenCast()
                    }
                    .buttonStyle(.borderedProminent).tint(.purple)

                    sliderRow("Tint (Green ↔ Magenta)", value: $studio.uniforms.wbTint, range: -1...1)
                    sliderRow("Temp (Cool ↔ Warm)", value: $studio.uniforms.wbTemp, range: -1...1)
                    sliderRow("Exposure (EV)", value: $studio.uniforms.gradeExp, range: -1...1)
                    sliderRow("Blacks / Lift", value: $studio.uniforms.gradeBlacks, range: -0.25...0.25)
                    sliderRow("Contrast", value: $studio.uniforms.gradeContrast, range: 0.5...1.5)
                    sliderRow("Saturation", value: $studio.uniforms.gradeSat, range: 0...2)

                    Divider()
                    Text("Premiere Pro .cube 3D LUT: \(studio.loadedLutName)").font(.caption).foregroundColor(.cyan)
                    HStack {
                        Button("Import .cube LUT") { showLutPicker = true }.buttonStyle(.bordered)
                        Button("Clear") {
                            studio.engine?.clearLUT()
                            studio.loadedLutName = "None"
                            studio.uniforms.lutStrength = 0
                        }.buttonStyle(.bordered)
                    }
                    sliderRow("LUT Strength", value: $studio.uniforms.lutStrength, range: 0...1)

                case .comb:
                    Text("Ikegami ITC-730A CCU").font(.caption.bold()).foregroundColor(.cyan)
                    sliderRow("Ikegami Contour Detail (DTL)", value: $studio.uniforms.ikegamiDtl, range: 0...1.2)
                    sliderRow("2D Chroma Deblock (4:2:0)", value: $studio.uniforms.chromaDeblock, range: 0...1)
                    sliderRow("Ikegami 3×3 Color Matrix", value: $studio.uniforms.ikegamiMatrix, range: 0...1)
                    Divider()
                    Text("3D Broadcast Comb & MCTF").font(.caption.bold()).foregroundColor(.green)
                    sliderRow("3D Temporal Comb", value: $studio.uniforms.comb3d, range: 0...1)
                    sliderRow("15-Tap 3.58MHz Notch", value: $studio.uniforms.edgeNotch, range: 0...1)
                    sliderRow("Double-Zero Edge Trap", value: $studio.uniforms.edgeTrap, range: 0...1)
                    sliderRow("3D Chroma Comb", value: $studio.uniforms.chroma3d, range: 0...1)
                    sliderRow("Anti-Nyquist 6.75MHz", value: $studio.uniforms.nyquistClean, range: 0...1)
                    sliderRow("Luma-Guided 4:4:4", value: $studio.uniforms.guidedChroma, range: 0...1)
                    sliderRow("Optical-Flow YCbCr MCTF", value: $studio.uniforms.mctf, range: 0...1)
                    Divider()
                    sliderRow("Chroma Shift X (px)", value: $studio.uniforms.chromaDx, range: -4...4)
                    sliderRow("Chroma Shift Y (px)", value: $studio.uniforms.chromaDy, range: -4...4)

                case .silicon:
                    Text("Direct UDP -> 10.77.0.1:12346").font(.caption2).foregroundColor(.secondary)
                    Text(studio.hardware.lastCommandStatus).font(.caption2).foregroundColor(.green)
                    Toggle("Crystal TV-Mode PLL (0x08=0x60)", isOn: $studio.saaTVPLL)
                        .font(.caption)
                        .onChange(of: studio.saaTVPLL) { _, on in
                            studio.hardware.setSAA(reg: 0x08, val: on ? 0x60 : 0x78)
                        }
                    Toggle("Manual Analog PGA (0x03=0x71)", isOn: $studio.saaManualPGA)
                        .font(.caption)
                        .onChange(of: studio.saaManualPGA) { _, on in
                            studio.hardware.setSAA(reg: 0x03, val: on ? 0x71 : 0x70)
                        }
                    saaSlider("Analog PGA Gain (0x04)", value: $studio.saaPGAGain, range: 32...248, reg: 0x04)
                    saaSlider("9-Bit Brightness (0x0A)", value: $studio.saaBrightness, range: 64...192, reg: 0x0A)
                    saaSlider("9-Bit Contrast (0x0B)", value: $studio.saaContrast, range: 32...127, reg: 0x0B)
                    saaSlider("9-Bit Saturation (0x0C)", value: $studio.saaSaturation, range: 16...127, reg: 0x0C)
                    saaSlider("9-Bit Hue (0x0D)", value: $studio.saaHue, range: 0...255, reg: 0x0D)

                case .youtube:
                    Text("Stream over 5G/Wi-Fi while USB-C receives VRD-MC3!").font(.caption2).foregroundColor(.cyan)
                    Text(studio.youtube.statusText).font(.caption).foregroundColor(.yellow)
                    TextField("RTMP URL", text: $studio.youtube.rtmpURL).textFieldStyle(.roundedBorder).font(.caption)
                    SecureField("YouTube Stream Key", text: $studio.youtube.streamKey).textFieldStyle(.roundedBorder).font(.caption)
                    TextField("Live Video ID (for Chat)", text: $studio.youtubeVideoID).textFieldStyle(.roundedBorder).font(.caption)
                    Toggle("16:9 Pillarbox (1920x1080) vs 4:3 (1440x1080)", isOn: $studio.pillarbox16x9).font(.caption)
                    Toggle("Include iPhone Mic Audio", isOn: $studio.youtube.includeMicAudio).font(.caption)
                    Picker("Local Record Codec", selection: $studio.recordCodec) {
                        ForEach(RecordCodec.allCases) { c in Text(c.rawValue).tag(c) }
                    }.pickerStyle(.menu)
                    sliderRow("YouTube Bitrate (Mbps)", value: Binding(
                        get: { Float(studio.youtube.bitrateMbps) },
                        set: { studio.youtube.bitrateMbps = Double($0) }
                    ), range: 3...15)

                case .none:
                    EmptyView()
                }
            }
            .padding(12)
        }
        .background(Color(red: 0.09, green: 0.11, blue: 0.15))
    }

    private func statusPill(title: String, color: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(title).font(.caption2.monospaced())
        }
        .padding(.horizontal, 9).padding(.vertical, 5)
        .background(Color.black.opacity(0.65))
        .clipShape(Capsule())
    }

    private func sliderRow(_ label: String, value: Binding<Float>, range: ClosedRange<Float>) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(label).font(.caption)
                Spacer()
                Text(String(format: "%.2f", value.wrappedValue)).font(.caption2.monospaced()).foregroundColor(.orange)
            }
            Slider(value: value, in: range).tint(.orange)
        }
    }

    private func saaSlider(_ label: String, value: Binding<Double>, range: ClosedRange<Double>, reg: UInt8) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(label).font(.caption)
                Spacer()
                Text(String(format: "0x%02X", Int(value.wrappedValue))).font(.caption2.monospaced()).foregroundColor(.cyan)
            }
            Slider(value: value, in: range, step: 1)
                .tint(.cyan)
                .onChange(of: value.wrappedValue) { _, v in
                    studio.hardware.setSAA(reg: reg, val: UInt8(Int(v) & 0xFF))
                }
        }
    }

    private func formatTime(_ secs: Int) -> String {
        String(format: "%02d:%02d", secs / 60, secs % 60)
    }
}
