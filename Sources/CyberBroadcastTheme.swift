import SwiftUI

// ============================================================================
// SATICON // 83 — Y2K Cyber-Broadcast OS Visual Language
// Crisp hairline copper frames, translucent slate-blue glass, ice-cyan &
// phosphor-mint active pointers, angled slash headers, and a geometric
// Saticon electron-beam wireframe reticle — engineered strictly for the
// dark margins around the uncluttered 4:3 1983 Saticon live feed.
// ============================================================================

enum CyberTheme {
    static let voidBg      = Color(red: 0.024, green: 0.044, blue: 0.082)
    static let skyDeep     = Color(red: 0.045, green: 0.105, blue: 0.195)
    static let skyMist     = Color(red: 0.300, green: 0.680, blue: 0.920)
    static let pearl       = Color(red: 0.840, green: 0.935, blue: 1.000)
    static let glass       = Color(red: 0.075, green: 0.130, blue: 0.210).opacity(0.68)
    static let glassDeep   = Color(red: 0.042, green: 0.075, blue: 0.130).opacity(0.76)
    static let headerBg    = Color(red: 0.115, green: 0.195, blue: 0.300).opacity(0.74)
    static let copper      = Color(red: 0.915, green: 0.635, blue: 0.315)
    static let copperDim   = Color(red: 0.915, green: 0.635, blue: 0.315).opacity(0.42)
    static let ice         = Color(red: 0.420, green: 0.835, blue: 0.990)
    static let iceDim      = Color(red: 0.420, green: 0.835, blue: 0.990).opacity(0.32)
    static let mint        = Color(red: 0.365, green: 0.955, blue: 0.695)
    static let tally       = Color(red: 0.960, green: 0.290, blue: 0.310)
    static let ink         = Color(red: 0.945, green: 0.970, blue: 1.000)
    static let inkDim      = Color(red: 0.615, green: 0.720, blue: 0.825)
}

/// The 5 clean categorical modules living in the dark margin icon rail.
enum RigModule: String, CaseIterable, Identifiable {
    case signal  = "SIGNAL"
    case neural  = "NEURAL"
    case color   = "COLOR"
    case silicon = "RIG"
    case cast    = "CAST"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .signal:  return "waveform.path.ecg"
        case .neural:  return "sparkles"
        case .color:   return "dial.medium"
        case .silicon: return "cpu"
        case .cast:    return "record.circle"
        }
    }

    var windowTitle: String {
        switch self {
        case .signal:  return "VIDEO // SIGNAL"
        case .neural:  return "A19 // NEURAL"
        case .color:   return "OPTIC // COLOR"
        case .silicon: return "VRD // SILICON"
        case .cast:    return "REC // BROADCAST"
        }
    }

    var defaultNote: FieldNote {
        switch self {
        case .signal:  return SaticonFieldGuide.catSignal
        case .neural:  return SaticonFieldGuide.catNeural
        case .color:   return SaticonFieldGuide.catColor
        case .silicon: return SaticonFieldGuide.catSilicon
        case .cast:    return SaticonFieldGuide.catCast
        }
    }
}

/// Plain-English Field Note displayed on the opposite dark margin of the 4:3 feed when requested.
struct FieldNote: Equatable {
    let code: String
    let title: String
    let summary: String
    let chainNote: String
}

enum SaticonFieldGuide {
    static let overview = FieldNote(
        code: "SYS // 1983",
        title: "SATICON POCKET OS",
        summary: "Live 1983 Hitachi VK-C830 Saticon pickup tube bridged via hacked 2006 Sony VRD-MC3 (USB-C CDC-NCM Ethernet) into iPhone 17 Pro Max Metal + A19 Pro Neural Engine.",
        chainNote: "Pinch the 4:3 feed to zoom up to 4× for manual lens focus. Double-tap to snap 1× ↔ 2.2×. Tap any '?' badge to inspect a control here."
    )

    static let catSignal = FieldNote(
        code: "MOD // 01",
        title: "SIGNAL & OPTICS",
        summary: "Shapes the raw 720×480i NTSC composite video from the Sony VRD-MC3 before neural sharpening: 3D comb dot-crawl removal, optical-flow noise reduction, and Ikegami broadcast contour detail.",
        chainNote: "Hardware chain: Saticon Tube → SAA7115H 9-bit ADC → 22 Mbps MPEG-2 → Metal 3D Comb & 59.94p Deinterlacer."
    )

    static let catNeural = FieldNote(
        code: "MOD // 02",
        title: "A19 PRO NEURAL ENGINE",
        summary: "Runs 2xLiveActionV1_SPAN FP16 natively on the iPhone 17 Pro Max Neural Engine to resolve optical softness, then restores physical Saticon tube grain so skin and edges stay 100% organic.",
        chainNote: "Keep SPAN Blend near 65% with Real Tube Grain around 120% so footage feels like a 1980s Ikegami 730A, never artificial."
    )

    static let catColor = FieldNote(
        code: "MOD // 03",
        title: "16-BIT COLOR & .CUBE LUT",
        summary: "Floating-point broadcast color corrector + hardware 3D .cube LUT loader. Counteracts the Saticon tube's slight vintage green phosphor cast and grades live for both Photos recording and YouTube.",
        chainNote: "Use 'Kill Green Cast' for instant balanced skin tones, or import any Premiere / DaVinci .cube LUT from Files."
    )

    static let catSilicon = FieldNote(
        code: "MOD // 04",
        title: "VRD-MC3 SILICON LINK",
        summary: "Sends live I2C register packets over USB-C Ethernet (10.77.0.1:12346) directly into the 2006 Sony VRD-MC3's Philips SAA7115H 9-bit analog front-end chip in real time.",
        chainNote: "Adjusting PGA gain and 9-bit brightness here changes the actual analog-to-digital conversion BEFORE MPEG-2 encoding."
    )

    static let catCast = FieldNote(
        code: "MOD // 05",
        title: "INTERNAL REC & STREAM",
        summary: "Record full 1440×1080p59.94 HEVC 45M or Apple ProRes 422 clips straight to your iPhone Photos Library — completely standalone OR simultaneously while streaming live over 5G/Wi-Fi.",
        chainNote: "USB-C Ethernet stays local-only (10.77.0.2) so your iPhone keeps full 5G / Wi-Fi internet for YouTube Live & Chat."
    )

    // Individual Control Notes
    static let overscan = FieldNote(
        code: "SIG // CROP",
        title: "BROADCAST OVERSCAN CROP",
        summary: "Trims ~1.8% left/right analog horizontal blanking and ~1.6% top/bottom VBI lines (like the thin green vertical-interval stripe) for clean Sony BVM edge-to-edge framing.",
        chainNote: "Matches standard 1980s CRT broadcast monitor overscan without cropping your active composition."
    )

    static let bypass = FieldNote(
        code: "SIG // RAW",
        title: "GPU PIPELINE vs RAW A/B",
        summary: "Instantly switches between our full Metal + Neural restoration pipeline and the raw unprocessed 720×480i VRD-MC3 feed so you can verify character preservation live.",
        chainNote: "Great sanity check when dialing in detail or grain levels."
    )

    static let ikegamiDtl = FieldNote(
        code: "CCU // DTL",
        title: "IKEGAMI CONTOUR DETAIL",
        summary: "Two-band broadcast aperture corrector with noise coring (ignores preamp hiss below 2.2 IRE) and softer highlight overshoot so dark outlines pop cleanly without harsh white halos.",
        chainNote: "Modeled after classic 1980s Ikegami ITC-730A studio CCU contour circuits."
    )

    static let chromaDeblock = FieldNote(
        code: "CCU // DBLK",
        title: "2D CHROMA DEBLOCKER",
        summary: "Joint-bilateral 4:2:0 color smoother guided strictly by luma edges. Eliminates blocky MPEG-2 color compression without letting colors bleed across faces or collars.",
        chainNote: "Essential for rational, filmic vintage color from a 4:2:0 broadcast stream."
    )

    static let ikegamiMatrix = FieldNote(
        code: "CCU // MTX",
        title: "3×3 BROADCAST MATRIX",
        summary: "Linear-light 3×3 color matrix that separates muddy tube reds/greens into punchy, broadcast-calibrated primaries while protecting natural skin tones.",
        chainNote: "Pair with 45–55% strength for authentic 1980s broadcast truck colorimetry."
    )

    static let comb3d = FieldNote(
        code: "SIG // COMB",
        title: "3D TEMPORAL COMB & NOTCH",
        summary: "Cancels NTSC 3.579545 MHz dot-crawl and rainbow artifacts across 3 frames on static areas, backed by a 15-tap Kaiser notch and double-zero trap on moving edges.",
        chainNote: "Recovers clean horizontal luma resolution directly from single-wire composite video."
    )

    static let mctf = FieldNote(
        code: "SIG // MCTF",
        title: "OPTICAL-FLOW YCbCr MCTF",
        summary: "Sub-pixel motion-compensated temporal fusion across Luma, Cb, and Cr. Calms tube amplifier snow and chroma flicker without ghosting on motion.",
        chainNote: "Keep near 55% so fine analog texture remains alive."
    )

    static let chromaAlign = FieldNote(
        code: "SIG // C-XY",
        title: "SUB-PIXEL CHROMA ALIGN",
        summary: "Shifts the NTSC color subcarrier horizontally or vertically in sub-pixel increments to cancel vintage cable delay or composite decoder chroma lag.",
        chainNote: "Adjust if colored fringes sit slightly left or right of high-contrast edges."
    )

    static let spanPacing = FieldNote(
        code: "ANE // RATE",
        title: "60P NEURAL PACING",
        summary: "Auto 60p runs SPAN on all 59.94 fields whenever ANE is <10ms, or engages Smart 60p (Field 0 SPAN + motion-masked Field 1) to stay locked at 60fps with zero slow-motion.",
        chainNote: "Watch the live 'ANE • X.X ms' readout above the switch to see exact Neural Engine speed."
    )

    static let spanBlend = FieldNote(
        code: "ANE // BLND",
        title: "SPAN OPTICAL BLEND",
        summary: "Mixes the A19 Pro 2xLiveActionV1_SPAN optical restoration with our anti-ringing Lanczos-3 baseline. 60–70% restores crisp eye/hair micro-detail while staying 100% honest to the tube.",
        chainNote: "Going to 100% can look too smooth on low-light skin — 65% is the sweet spot."
    )

    static let realGrain = FieldNote(
        code: "ANE // GRN1",
        title: "REAL SATICON GRAIN TRANSFER",
        summary: "Extracts the authentic high-frequency physical noise from the original Saticon frame that neural upscaling tends to smooth out, and transfers it cleanly back onto the 1080p image.",
        chainNote: "Kills the 'waxy AI' look instantly using real noise from your actual 1983 tube!"
    )

    static let microGrain = FieldNote(
        code: "ANE // GRN2",
        title: "PREAMP MICRO-GRAIN",
        summary: "Adds subtle, horizontally-correlated 59.94p analog video-preamp texture weighted toward midtones (protected in deep blacks and specular whites).",
        chainNote: "Gives the 1440×1080 upscale fine, lively analog tooth in motion."
    )

    static let tint = FieldNote(
        code: "CLR // TINT",
        title: "SATICON GREEN ↔ MAGENTA",
        summary: "Counteracts the characteristic faint green phosphor tint of aging 1980s Saticon tubes and fluorescent room lighting without shifting overall brightness.",
        chainNote: "+16% to +28% magenta restores neutral whites and healthy skin tones."
    )

    static let lut = FieldNote(
        code: "CLR // LUT",
        title: "HARDWARE .CUBE 3D LUT",
        summary: "Loads any standard Premiere Pro or DaVinci Resolve .cube 3D LUT (17³ / 33³ / 65³) directly into an Apple Metal 3D trilinear texture with live strength blending.",
        chainNote: "Applied in real time to Viewfinder, Photos Recording, and YouTube Live simultaneously."
    )

    static let saaPll = FieldNote(
        code: "VRD // PLL",
        title: "SAA7115H TV-MODE PLL",
        summary: "Switches the Philips SAA7115H horizontal sync PLL to tight crystal TV mode (0x08=0x60) for cleaner vertical edges from a live camera tube, vs VCR mode (0x78) for wobbly tapes.",
        chainNote: "Keep ON for your live Hitachi VK-C830 camera."
    )

    static let saaPga = FieldNote(
        code: "VRD // PGA",
        title: "MANUAL ANALOG PGA GAIN",
        summary: "Locks the VRD-MC3's analog input amplifier (0x03=0x71) so automatic gain doesn't pump exposure when lamps or bright highlights enter the Saticon frame.",
        chainNote: "Turn ON and dial 0x04 gain manually for rock-steady cinema exposure."
    )

    static let recording = FieldNote(
        code: "REC // DISK",
        title: "INTERNAL MASTER RECORDING",
        summary: "Captures the exact processed 1440×1080p59.94 feed (with optional mic audio) directly to your iPhone Photos Library — works standalone OR simultaneously during a YouTube Live stream!",
        chainNote: "HEVC 45M (~330 MB/min) is ideal for long shoots; Apple ProRes 422 gives zero-compromise editing masters. Clips also back up to Files if Photos access is off."
    )

    static let streaming = FieldNote(
        code: "NET // RTMP",
        title: "YOUTUBE LIVE STREAMING",
        summary: "Pushes hardware H.264 59.94p RTMP out over 5G or Wi-Fi at the same time your USB-C Ethernet port receives the 22 Mbps VRD-MC3 feed.",
        chainNote: "Enable 'Auto-Record When Live' to automatically save a clean local master every time you go live."
    )
}

// ============================================================================
// AETHERIC SKY-GLASS BACKDROP: Translucent Diagonal Light-Shards + Micro-Ruler
// Lives strictly in the margins around the 4:3 feed — serene, luminous Y2K zen!
// ============================================================================
struct AethericPrismBackdropView: View {
    let isLive: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20.0, paused: !isLive)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let drift = isLive ? CGFloat(sin(t * 0.22) * 14.0) : 0.0

            Canvas { ctx, size in
                // 1. Deep nocturnal cerulean twilight gradient
                let bgRect = CGRect(origin: .zero, size: size)
                ctx.fill(
                    Path(bgRect),
                    with: .linearGradient(
                        Gradient(colors: [
                            Color(red: 0.020, green: 0.042, blue: 0.082),
                            Color(red: 0.045, green: 0.112, blue: 0.205),
                            Color(red: 0.022, green: 0.052, blue: 0.105)
                        ]),
                        startPoint: CGPoint(x: 0, y: 0),
                        endPoint: CGPoint(x: size.width, y: size.height)
                    )
                )

                // 2. Soft aetheric diagonal prism light-shards (glacial cerulean & pearl mist)
                let shards: [(CGFloat, CGFloat, CGFloat, Double)] = [
                    (-0.08, 0.22, 0.14, 0.11),
                    ( 0.12, 0.36, 0.07, 0.07),
                    ( 0.66, 0.92, 0.18, 0.12),
                    ( 0.80, 1.06, 0.09, 0.09),
                    ( 0.38, 0.56, 0.05, 0.05)
                ]
                for (x0f, x1f, slant, alpha) in shards {
                    var p = Path()
                    let x0 = size.width * x0f + drift
                    let x1 = size.width * x1f + drift
                    let dx = size.width * slant
                    p.move(to: CGPoint(x: x0 + dx, y: 0))
                    p.addLine(to: CGPoint(x: x1 + dx, y: 0))
                    p.addLine(to: CGPoint(x: x1 - dx, y: size.height))
                    p.addLine(to: CGPoint(x: x0 - dx, y: size.height))
                    p.closeSubpath()
                    ctx.fill(
                        p,
                        with: .linearGradient(
                            Gradient(colors: [
                                CyberTheme.pearl.opacity(alpha * 1.15),
                                CyberTheme.skyMist.opacity(alpha * 0.75),
                                Color.clear
                            ]),
                            startPoint: CGPoint(x: x0 + dx, y: 0),
                            endPoint: CGPoint(x: x1 - dx, y: size.height)
                        )
                    )
                }

                // 3. Ethereal horizontal optical horizon hairline
                let horY = size.height * 0.14
                var hor = Path()
                hor.move(to: CGPoint(x: 0, y: horY))
                hor.addLine(to: CGPoint(x: size.width, y: horY))
                ctx.stroke(hor, with: .color(CyberTheme.pearl.opacity(0.14)), lineWidth: 0.75)

                // 4. Crisp Y2K bottom telemetry ruler ticks (subtle architectural framing!)
                let tickY = size.height - 8
                var ruler = Path()
                ruler.move(to: CGPoint(x: 12, y: tickY))
                ruler.addLine(to: CGPoint(x: size.width - 12, y: tickY))
                var x: CGFloat = 16
                var idx = 0
                while x < size.width - 16 {
                    let h: CGFloat = (idx % 5 == 0) ? 5.5 : 2.8
                    ruler.move(to: CGPoint(x: x, y: tickY))
                    ruler.addLine(to: CGPoint(x: x, y: tickY - h))
                    x += 12
                    idx += 1
                }
                ctx.stroke(ruler, with: .color(CyberTheme.pearl.opacity(0.22)), lineWidth: 0.75)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

/// Delicate segmented phosphor sweep-arc motif (1983 Saticon electron beam plume!)
struct SaticonPhosphorArcView: View {
    let accent: Color

    var body: some View {
        Canvas { ctx, size in
            let segments = 14
            for i in 0..<segments {
                let f = CGFloat(i) / CGFloat(segments - 1)
                let y = size.height * (0.08 + f * 0.84)
                let arch = sin(f * .pi)
                let segW = max(3.0, size.width * (0.18 + 0.72 * arch))
                let xOff = (size.width - segW) * (0.5 - 0.18 * (f - 0.5))
                let h = max(1.6, size.height / CGFloat(segments * 2))
                let r = CGRect(x: xOff, y: y, width: segW, height: h)
                ctx.fill(Path(r), with: .color(accent.opacity(0.16 + 0.34 * arch)))
            }
        }
        .allowsHitTesting(false)
    }
}

// ============================================================================
// SIGNATURE GEOMETRIC MOTIF: Wireframe Saticon Pickup Tube & Deflection Reticle
// Clean, calm, retro-futuristic technical art for the opposite dark margin!
// ============================================================================
struct SaticonTubeWireframeView: View {
    let isLive: Bool
    let isRecording: Bool
    let accent: Color

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24.0, paused: !isLive && !isRecording)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let phase = (isLive || isRecording) ? (t * 0.45) : 0.35

            Canvas { ctx, size in
                let c = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
                let r = min(size.width, size.height) * 0.42

                // Outer copper precision ring
                let outer = Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
                ctx.stroke(outer, with: .color(CyberTheme.copper.opacity(0.65)), lineWidth: 1.0)

                // Inner Saticon target phosphor ring
                let r2 = r * 0.62
                let inner = Path(ellipseIn: CGRect(x: c.x - r2, y: c.y - r2, width: r2 * 2, height: r2 * 2))
                ctx.stroke(inner, with: .color(accent.opacity(0.42)), lineWidth: 0.85)

                // 3 rotating electron-beam meridian ellipses (clean geometric wireframe!)
                for i in 0..<3 {
                    let ang = phase + Double(i) * (.pi / 3.0)
                    let rx = max(3.0, abs(cos(ang)) * r)
                    let ell = Path(ellipseIn: CGRect(x: c.x - rx, y: c.y - r, width: rx * 2, height: r * 2))
                    ctx.stroke(ell, with: .color(accent.opacity(0.24)), lineWidth: 0.75)
                }

                // 2 subtle latitude scan rings
                for frac in [-0.46, 0.46] {
                    let y = c.y + CGFloat(frac) * r
                    let halfW = sqrt(max(0, 1.0 - frac * frac)) * r
                    var lat = Path()
                    lat.move(to: CGPoint(x: c.x - halfW, y: y))
                    lat.addLine(to: CGPoint(x: c.x + halfW, y: y))
                    ctx.stroke(lat, with: .color(CyberTheme.inkDim.opacity(0.28)), lineWidth: 0.65)
                }

                // 4:3 Active Raster Box centered inside the tube circle
                let boxW = r * 0.84
                let boxH = boxW * 0.75
                let raster = Path(CGRect(x: c.x - boxW * 0.5, y: c.y - boxH * 0.5, width: boxW, height: boxH))
                ctx.stroke(raster, with: .color(CyberTheme.copper.opacity(0.75)), style: StrokeStyle(lineWidth: 0.85, dash: [3, 2]))

                // Crosshair ticks
                var ticks = Path()
                ticks.move(to: CGPoint(x: c.x - r * 1.12, y: c.y))
                ticks.addLine(to: CGPoint(x: c.x - r * 0.90, y: c.y))
                ticks.move(to: CGPoint(x: c.x + r * 0.90, y: c.y))
                ticks.addLine(to: CGPoint(x: c.x + r * 1.12, y: c.y))
                ticks.move(to: CGPoint(x: c.x, y: c.y - r * 1.12))
                ticks.addLine(to: CGPoint(x: c.x, y: c.y - r * 0.90))
                ticks.move(to: CGPoint(x: c.x, y: c.y + r * 0.90))
                ticks.addLine(to: CGPoint(x: c.x, y: c.y + r * 1.12))
                ctx.stroke(ticks, with: .color(CyberTheme.copper.opacity(0.8)), lineWidth: 1.0)

                // Live center beam dot
                let dotR: CGFloat = isRecording ? 3.2 : 2.2
                let dot = Path(ellipseIn: CGRect(x: c.x - dotR, y: c.y - dotR, width: dotR * 2, height: dotR * 2))
                ctx.fill(dot, with: .color(isRecording ? CyberTheme.tally : (isLive ? CyberTheme.mint : CyberTheme.copper)))
            }
        }
    }
}

// ============================================================================
// SIGNATURE Y2K FRAMED WINDOW: Hairline Copper Border + Micro-Scanline Titlebar
// ============================================================================
struct CyberWindowFrame<Content: View>: View {
    let title: String
    let subtitle: String?
    let accent: Color
    var onClose: (() -> Void)? = nil
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            // Slanted Y2K terminal header bar with subtle horizontal scanline rule
            HStack(spacing: 6) {
                Rectangle()
                    .fill(accent)
                    .frame(width: 3, height: 11)
                Text(title)
                    .font(.system(size: 10, weight: .heavy, design: .monospaced))
                    .tracking(1.2)
                    .foregroundColor(CyberTheme.ink)
                    .lineLimit(1)
                if let sub = subtitle, !sub.isEmpty {
                    Text(sub)
                        .font(.system(size: 9, weight: .semibold, design: .monospaced))
                        .foregroundColor(accent)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if let close = onClose {
                    Button(action: close) {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundColor(CyberTheme.inkDim)
                            .frame(width: 20, height: 20)
                            .background(CyberTheme.voidBg.opacity(0.6))
                            .overlay(Rectangle().stroke(CyberTheme.copperDim, lineWidth: 0.75))
                    }
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(
                ZStack {
                    CyberTheme.headerBg
                    // Subtle Y2K micro-scanline bands inside header only
                    VStack(spacing: 2) {
                        ForEach(0..<5, id: \.self) { _ in
                            Rectangle().fill(Color.white.opacity(0.035)).frame(height: 1)
                        }
                    }
                }
            )

            Rectangle().fill(CyberTheme.copper.opacity(0.75)).frame(height: 1)

            content()
        }
        .background(
            ZStack {
                Rectangle().fill(.ultraThinMaterial)
                CyberTheme.glass
            }
        )
        .overlay(
            Rectangle().stroke(CyberTheme.copper.opacity(0.88), lineWidth: 1)
        )
        .overlay(
            // Crisp inner pearl-ice hairline for aetheric glass depth
            Rectangle().inset(by: 2).stroke(CyberTheme.pearl.opacity(0.18), lineWidth: 0.6)
                .allowsHitTesting(false)
        )
        .shadow(color: CyberTheme.skyMist.opacity(0.12), radius: 10, x: 0, y: 0)
    }
}

/// Opposite-side Editorial Field Note Card (explains what any category or control does!).
struct FieldNotePanel: View {
    let note: FieldNote
    let onDismiss: () -> Void

    var body: some View {
        CyberWindowFrame(title: note.code, subtitle: "GUIDE", accent: CyberTheme.ice, onClose: onDismiss) {
            ZStack(alignment: .trailing) {
                // Subtle whispered vertical architectural label & phosphor arc in the frosted background
                HStack(spacing: 2) {
                    SaticonPhosphorArcView(accent: CyberTheme.pearl)
                        .frame(width: 24, height: 110)
                        .opacity(0.45)
                    Text(note.code)
                        .font(.system(size: 10, weight: .black, design: .monospaced))
                        .tracking(2.0)
                        .foregroundColor(CyberTheme.pearl.opacity(0.10))
                        .rotationEffect(.degrees(-90))
                        .fixedSize()
                }
                .padding(.trailing, 4)
                .allowsHitTesting(false)

                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(note.title)
                            .font(.system(size: 11, weight: .heavy, design: .monospaced))
                            .tracking(0.8)
                            .foregroundColor(CyberTheme.copper)

                        Text(note.summary)
                            .font(.system(size: 11, weight: .regular))
                            .foregroundColor(CyberTheme.ink.opacity(0.95))
                            .fixedSize(horizontal: false, vertical: true)
                            .lineSpacing(2.2)

                        Rectangle().fill(CyberTheme.copperDim).frame(height: 0.75)

                        HStack(alignment: .top, spacing: 5) {
                            Text("▸")
                                .font(.system(size: 10, weight: .bold, design: .monospaced))
                                .foregroundColor(CyberTheme.mint)
                            Text(note.chainNote)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundColor(CyberTheme.inkDim)
                                .fixedSize(horizontal: false, vertical: true)
                                .lineSpacing(1.6)
                        }
                    }
                    .padding(10)
                }
            }
        }
    }
}
