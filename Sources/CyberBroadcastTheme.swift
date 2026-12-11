import CoreGraphics
import SwiftUI
import UIKit

// ============================================================================
// SATICON // 83 — 2002 Tokyo Viridian-Botanical Optical OS
// Deep pine-viridian conservatory twilight, procedural Japanese fern & ginkgo
// silhouettes, halftone dot-matrix, diagonal micro-weave, tiled optical film
// grain, 45° chamfered frosted glass blades, 20-segment optical plasma meters,
// architectural [ ON ]/[ — ] switches, kinetic 360° Saticon Deflection
// Astrolabe, and opposite-side vector Specification Plates.
// ============================================================================

enum CyberTheme {
    static let voidBg      = Color(red: 0.020, green: 0.055, blue: 0.055)
    static let deepInk     = Color(red: 0.020, green: 0.075, blue: 0.070)
    static let glass       = Color(red: 0.039, green: 0.125, blue: 0.125).opacity(0.66)
    static let glassDeep   = Color(red: 0.024, green: 0.085, blue: 0.085).opacity(0.76)
    static let headerBg    = Color(red: 0.085, green: 0.215, blue: 0.195).opacity(0.60)
    static let copper      = Color(red: 0.941, green: 0.698, blue: 0.361) // #F0B25C
    static let copperGlow  = Color(red: 1.000, green: 0.831, blue: 0.557) // #FFD48E
    static let copperDim   = Color(red: 0.941, green: 0.698, blue: 0.361).opacity(0.42)
    static let jade        = Color(red: 0.447, green: 0.949, blue: 0.737) // #72F2BC
    static let celadon     = Color(red: 0.659, green: 0.973, blue: 0.847) // #A8F8D8
    static let jadeDim     = Color(red: 0.447, green: 0.949, blue: 0.737).opacity(0.32)
    static let pearl       = Color(red: 0.910, green: 0.980, blue: 0.949) // #E8FAF2
    static let mint        = Color(red: 0.384, green: 0.980, blue: 0.698) // #62FAB2
    static let tally       = Color(red: 1.000, green: 0.322, blue: 0.345) // #FF5258
    static let ink         = Color(red: 0.941, green: 0.980, blue: 0.961) // #F0FAF5
    static let inkDim      = Color(red: 0.596, green: 0.761, blue: 0.706) // #98C2B4
}

/// Two operating modes for the luminous diamond spine:
///  - `.rig`: Full Camera Engineering Console (SIG / ANE / CLR / VRD / REC / NET)
///  - `.live`: In-Universe Live Broadcast OS (TUBE / WEB1 / WEB2 / CHAT / LOG / CAM sub-diamonds!)
enum SpineMode: Int {
    case rig  = 0
    case live = 1
}

/// Content & browsing destinations along the diamond spine when in LIVE OS mode.
enum LiveDeskTab: String, CaseIterable, Identifiable {
    case tube = "TUBE"
    case dir  = "DIR"
    case web1 = "WEB1"
    case web2 = "WEB2"
    case chat = "CHAT"
    case log  = "LOG"
    case cam  = "CAM"

    var id: String { rawValue }
    var indexCode: String {
        switch self {
        case .tube: return "01"
        case .dir:  return "02"
        case .web1: return "03"
        case .web2: return "04"
        case .chat: return "05"
        case .log:  return "06"
        case .cam:  return "◇"
        }
    }
}

/// The 6 engineering modules (5 camera+audio modules also shown privately under ◇ CAM in LIVE OS mode!)
enum RigModule: String, CaseIterable, Identifiable {
    case signal  = "SIG"
    case neural  = "ANE"
    case color   = "CLR"
    case audio   = "AUD"
    case silicon = "VRD"
    case cast    = "REC"
    case net     = "NET"

    var id: String { rawValue }

    static var cameraOnlyCases: [RigModule] {
        [.signal, .neural, .color, .audio, .silicon, .cast]
    }

    var indexCode: String {
        switch self {
        case .signal:  return "01"
        case .neural:  return "02"
        case .color:   return "03"
        case .audio:   return "04"
        case .silicon: return "05"
        case .cast:    return "06"
        case .net:     return "07"
        }
    }

    var windowCode: String { "MOD // \(indexCode)" }

    var windowTitle: String {
        switch self {
        case .signal:  return "SIGNAL & OPTICS"
        case .neural:  return "NEURAL OPTICS"
        case .color:   return "COLOR & 3D LUT"
        case .audio:   return "AUDIO DSP // SM58"
        case .silicon: return "VRD-MC3 SILICON"
        case .cast:    return "INTERNAL REC & CAST"
        case .net:     return "NET // TERMINAL"
        }
    }

    var defaultNote: FieldNote {
        switch self {
        case .signal:  return SaticonFieldGuide.catSignal
        case .neural:  return SaticonFieldGuide.catNeural
        case .color:   return SaticonFieldGuide.catColor
        case .audio:   return SaticonFieldGuide.catAudio
        case .silicon: return SaticonFieldGuide.catSilicon
        case .cast:    return SaticonFieldGuide.catCast
        case .net:     return SaticonFieldGuide.catNet
        }
    }
}

/// Plain-English Specification Note + 3-node vector schematic displayed on the opposite margin.
struct FieldNote: Equatable {
    let code: String
    let title: String
    let summary: String
    let bullets: [String]
    let nodes: [String]       // 3 short labels e.g. ["83 TUBE", "HPF", "1080p"]
    let symbols: [String]     // 3 short glyphs e.g. ["~", "Δ", "+"]
}

enum SaticonFieldGuide {
    static let overview = FieldNote(
        code: "SYS // 1983",
        title: "SATICON POCKET OS",
        summary: "Live 1983 Hitachi VK-C830 Saticon pickup tube bridged via custom 2006 Sony VRD-MC3 USB-C Ethernet into iPhone 17 Pro Max Metal & A19 Pro.",
        bullets: [
            "Pinch 4:3 feed up to 4× to check focus",
            "Double-tap feed for 1× ↔ 2.2× snap",
            "Tap any '?' badge to inspect here"
        ],
        nodes: ["VK-C830", "VRD-MC3", "A19 PRO"],
        symbols: ["◎", "⇄", "◆"]
    )

    static let catSignal = FieldNote(
        code: "SPEC // SIG.01",
        title: "SIGNAL & OPTICS",
        summary: "Shapes the raw 720×480i NTSC composite stream before neural restoration: 3D comb dot-crawl cancellation, optical-flow MCTF, and Ikegami contour detail.",
        bullets: [
            "Runs in <2 ms on Apple Metal GPU",
            "Broadcast 2% crop trims VBI & blanking",
            "Zero AI hallucination — pure DSP"
        ],
        nodes: ["NTSC-M", "3D COMB", "59.94p"],
        symbols: ["~", "⊞", "▶"]
    )

    static let catNeural = FieldNote(
        code: "SPEC // ANE.02",
        title: "A19 PRO NEURAL ENGINE",
        summary: "Runs 2xLiveActionV1_SPAN W8A16 at 480×360 → 960×720 (exact Saticon optical bandwidth, square 4:3 pixels) then restores real physical tube grain.",
        bullets: [
            "2.0× faster than 720×480 FP16",
            "Test ANE vs A19 GPU Neural cores live",
            "65% blend keeps faces 100% organic"
        ],
        nodes: ["480×360", "SPAN 2×", "1080p"],
        symbols: ["□", "◈", "✦"]
    )

    static let catColor = FieldNote(
        code: "SPEC // CLR.03",
        title: "16-BIT COLOR & LUT",
        summary: "Floating-point broadcast color pipeline with hardware trilinear .cube 3D LUTs. Neutralizes aging Saticon green phosphor drift in real time.",
        bullets: [
            "Kill Green Cast restores neutral whites",
            "Supports Premiere / DaVinci .cube LUTs",
            "Applied identically to Rec & Live"
        ],
        nodes: ["RGB16F", "GRADE", "3D LUT"],
        symbols: ["◐", "≡", "❖"]
    )

    static let catSilicon = FieldNote(
        code: "SPEC // VRD.04",
        title: "VRD-MC3 SILICON LINK",
        summary: "Sends live UDP I2C register packets (10.77.0.1:12346) directly into the 2006 Sony VRD-MC3's Philips SAA7115H 9-bit analog video decoder.",
        bullets: [
            "Adjusts analog ADC BEFORE MPEG-2",
            "Lock Manual PGA to stop lamp pumping",
            "Gold Master resets optimal silicon"
        ],
        nodes: ["UDP:12346", "I2C BUS", "SAA7115"],
        symbols: ["⌁", "⇢", "▤"]
    )

    static let catCast = FieldNote(
        code: "SPEC // REC.05",
        title: "INTERNAL REC & STREAM",
        summary: "Records 1440×1080p59.94 HEVC 45M or Apple ProRes 422 straight to Photos (with automatic Files backup) — standalone OR simultaneously while streaming live.",
        bullets: [
            "Optional AAC 192k live mic audio track",
            "Auto-Record syncs local master to Live",
            "5G/Wi-Fi stays online with USB Ethernet"
        ],
        nodes: ["METAL", "PHOTOS", "YT LIVE"],
        symbols: ["◈", "●", "◉"]
    )

    static let catNet = FieldNote(
        code: "SPEC // NET.07",
        title: "IN-UNIVERSE NET & OS CAST",
        summary: "Self-contained 2002 web terminal & stream log pad inside SATICON // 83. Browse privately while streaming pure 4:3 tube video, OR flip to TUBE+WEB / SPLIT to composite the live browser + Saticon directly on-air!",
        bullets: [
            "PRIVATE: only you see the browser",
            "TUBE+WEB / SPLIT: GPU-composited on-air",
            "Never exposes iOS apps or notifications"
        ],
        nodes: ["NET WEB", "METAL OS", "ON-AIR"],
        symbols: ["◎", "⊞", "◉"]
    )

    static let catDirector = FieldNote(
        code: "SPEC // DIR.02",
        title: "AI BROADCAST DIRECTOR",
        summary: "Transcribes your denoised 48 kHz speech on-device into Yellow or B&W Duru Sans captions AND spontaneously conjures glowing PubChem molecules & Wikimedia archival dossiers right on the beat of your voice!",
        bullets: [
            "LOCAL A19 works free with zero API key",
            "Optional free Gemini AI Studio upgrade",
            "Beat-synced cuts + Yellow/B&W Duru Sans"
        ],
        nodes: ["VOICE", "AI DIR", "ON BEAT"],
        symbols: ["◉", "◈", "✦"]
    )

    static let catAudio = FieldNote(
        code: "SPEC // AUD.04",
        title: "PROLOGUE 24L → SM58 DSP",
        summary: "Unified 48 kHz real-time broadcast channel strip tailored for the vintage Shure Prologue 24L. Feeds mastered, centered mono audio into BOTH Photos recordings & YouTube Live simultaneously!",
        bullets: [
            "24 dB/oct HPF kills grip & cable thump",
            "48 kHz STFT denoiser + SM58 EQ curve",
            "Harmonic exciter + 0–200ms lip-sync"
        ],
        nodes: ["24L MIC", "48k DSP", "SM58 AIR"],
        symbols: ["◉", "∿", "✦"]
    )

    static let audioHPF = FieldNote(
        code: "AUD // HPF",
        title: "24 dB/OCT RUMBLE FILTER",
        summary: "Cascaded 4th-order Butterworth high-pass filter first in the chain. Strips low-frequency finger shifts, desk knocks, cable rub, and HVAC hum below your vocal fundamental before downstream DSP reacts.",
        bullets: [
            "80–100 Hz ideal for Shure Prologue 24L",
            "Prevents thumps from tripping compressor",
            "Zero effect on natural voice warmth"
        ],
        nodes: ["40Hz THUMP", "24dB HPF", "CLEAN"],
        symbols: ["⚡", "⌠", "✓"]
    )

    static let audioDenoise = FieldNote(
        code: "AUD // DNR",
        title: "SPECTRAL & THUMP DENOISE",
        summary: "Real-time 48 kHz Apple Accelerate STFT Wiener denoiser paired with a low-mid (100–320 Hz) handling-thump impulse suppressor. Tap LEARN ROOM for 0.8s of silence to lock onto copy-shop fans!",
        bullets: [
            "Kills mid-band cable & grip bumps",
            "Tap A19 VOICE ISO for Apple neural mode",
            "Soft expander quiets pauses naturally"
        ],
        nodes: ["STFT 512", "THUMP", "QUIET"],
        symbols: ["⊞", "⟐", "◎"]
    )

    static let audioSM58EQ = FieldNote(
        code: "AUD // EQ",
        title: "SM58 VOCAL CURVE + GUARD",
        summary: "Recreates the Shure SM58 frequency profile on a Prologue 24L: cuts boxy 260 Hz low-mids (-3 dB), boosts crisp 4.5 kHz vocal bite (+4 dB), adds 9 kHz air (+2.5 dB), and rolls off above 13.5 kHz to block preamp hiss.",
        bullets: [
            "Prologue 24L capsule tops out at 13 kHz",
            "13.5 kHz guard prevents boosting hiss",
            "Exact broadcast vocal intelligibility"
        ],
        nodes: ["-3@260", "+4@4.5k", "13.5k LPF"],
        symbols: ["▽", "△", "┐"]
    )

    static let audioExciter = FieldNote(
        code: "AUD // EXC",
        title: "HARMONIC AIR EXCITER",
        summary: "Because EQ cannot boost frequencies a vintage capsule never captured, this Aphex-style exciter generates warm 8–16 kHz harmonics from your 4–8 kHz voice band for effortless studio sheen.",
        bullets: [
            "Synthesizes true crispness past 13 kHz",
            "Zero hiss amplification on quiet parts",
            "Sweet spot: 15–30% for natural air"
        ],
        nodes: ["4–8 kHz", "HARMONIC", "SHEEN"],
        symbols: ["∿", "◈", "✦"]
    )

    static let audioDynamics = FieldNote(
        code: "AUD // DYN",
        title: "OPTO COMP, DE-ESS & LIMIT",
        summary: "Smooth broadcast opto compressor keeps your voice level steady when leaning in/out, a 6.5 kHz dynamic de-esser tames bright 'S' sounds, and a -1.0 dBFS brick-wall limiter prevents clipping forever.",
        bullets: [
            "Impossible to clip on YouTube Live",
            "Survives slamming desk phones down",
            "Auto-centers Ch1 USB XLR interfaces"
        ],
        nodes: ["OPTO 3:1", "DE-ESS", "-1 dBFS"],
        symbols: ["═", "S", "▮"]
    )

    static let audioSyncDelay = FieldNote(
        code: "AUD // SYNC",
        title: "LIP-SYNC MIC DELAY",
        summary: "Delays live USB/iPhone mic audio (0–200 ms) so it aligns frame-accurately with the Sony VRD-MC3's MPEG-2 video pipeline on YouTube Live and internal Photos clips.",
        bullets: [
            "VRD-MC3 video path is ~80–110 ms",
            "90 ms default nails broadcast lip-sync",
            "Set 0 ms if testing with demo bars"
        ],
        nodes: ["USB MIC", "+90 ms", "59.94p"],
        symbols: ["◉", "◷", "▶"]
    )

    static let overscan = FieldNote(
        code: "SIG // CROP",
        title: "BROADCAST OVERSCAN",
        summary: "Trims ~1.8% L/R analog blanking and ~1.6% T/B vertical-interval lines (such as the thin top-right green VBI stripe) for clean Sony BVM framing.",
        bullets: [
            "Matches 1980s CRT broadcast overscan",
            "100% aligned across Lanczos & SPAN",
            "Toggle off anytime to inspect raw VBI"
        ],
        nodes: ["720×480", "2% CROP", "4:3 BVM"],
        symbols: ["▣", "⌌", "□"]
    )

    static let ikegamiDtl = FieldNote(
        code: "CCU // DTL",
        title: "IKEGAMI CONTOUR DTL",
        summary: "Two-band broadcast aperture corrector with 2.2 IRE noise coring and soft highlight overshoot so outlines crisp up without harsh white ringing.",
        bullets: [
            "Modeled after Ikegami ITC-730A CCU",
            "Ignores faint preamp floor noise",
            "Sweet spot: 65–80%"
        ],
        nodes: ["LUMA", "CORING", "DTL+"],
        symbols: ["Y", "⟐", "▲"]
    )

    static let chromaDeblock = FieldNote(
        code: "CCU // DBLK",
        title: "2D CHROMA DEBLOCKER",
        summary: "Luma-guided joint-bilateral 4:2:0 color smoother. Dissolves blocky MPEG-2 chroma compression while strictly respecting facial & clothing edges.",
        bullets: [
            "Turns blocky color rational & filmic",
            "Zero color bleed across sharp contours",
            "Runs before neural sharpening"
        ],
        nodes: ["4:2:0", "GUIDED", "4:4:4"],
        symbols: ["▦", "◈", "■"]
    )

    static let ikegamiMatrix = FieldNote(
        code: "CCU // MTX",
        title: "3×3 BROADCAST MATRIX",
        summary: "Linear-light 3×3 color matrix that separates muddy tube primaries into punchy 1980s broadcast-truck colorimetry while protecting natural skin tones.",
        bullets: [
            "Computed in linear 2.2 gamma light",
            "Enriches reds & blues without neon clip",
            "Sweet spot: 45–55%"
        ],
        nodes: ["LINEAR", "3×3 MTX", "SMPTE"],
        symbols: ["γ", "⊞", "◉"]
    )

    static let comb3d = FieldNote(
        code: "SIG // COMB",
        title: "3D TEMPORAL COMB",
        summary: "Cancels NTSC 3.579545 MHz dot-crawl and rainbow artifacts across 3 frames on static areas, backed by a 15-tap Kaiser notch & double-zero trap on motion.",
        bullets: [
            "-116 dB notch at 3.58 MHz subcarrier",
            "Preserves full horizontal tube detail",
            "Adaptive motion mask prevents ghosts"
        ],
        nodes: ["3-FRM", "3.58MHz", "CLEAN Y"],
        symbols: ["◫", "∿", "✦"]
    )

    static let mctf = FieldNote(
        code: "SIG // MCTF",
        title: "OPTICAL-FLOW MCTF",
        summary: "Sub-pixel motion-compensated temporal fusion across Y, Cb, and Cr. Calms tube amplifier snow and chroma flicker without smearing moving subjects.",
        bullets: [
            "Sub-pixel parabolic block matching",
            "Stronger calm on chroma than luma",
            "Keep near 55% so analog life stays"
        ],
        nodes: ["T-1", "FLOW", "FUSED"],
        symbols: ["◁", "⇢", "◈"]
    )

    static let chromaAlign = FieldNote(
        code: "SIG // C-XY",
        title: "SUB-PIXEL CHROMA ALIGN",
        summary: "Shifts decoded NTSC Cb/Cr color sub-pixel left/right or up/down to cancel vintage cable delay or composite decoder chroma lag.",
        bullets: [
            "Fixes colored halos on contrast edges",
            "Sub-pixel bilinear hardware shift",
            "Zero resolution penalty"
        ],
        nodes: ["Cb/Cr", "ΔX/ΔY", "LOCKED"],
        symbols: ["◐", "⊹", "◆"]
    )

    static let spanPacing = FieldNote(
        code: "ANE // PACE",
        title: "60P NEURAL PACING",
        summary: "Auto 60p runs SPAN on both 59.94 fields when inference is <13.5 ms, or uses Smart 60p (Field 0 SPAN + motion-masked Field 1) to stay locked at 60 fps.",
        bullets: [
            "Try ANE vs GPU (A19 Pro Neural cores!)",
            "480×360 W8A16 matches Saticon TVL",
            "Zero slow-motion via decoupled queue"
        ],
        nodes: ["480×360", "W8A16", "59.94p"],
        symbols: ["□", "⚡", "▶"]
    )

    static let spanBlend = FieldNote(
        code: "ANE // BLND",
        title: "SPAN OPTICAL BLEND",
        summary: "Mixes 2xLiveActionV1_SPAN optical restoration with our anti-ringing Lanczos-3 baseline. Restores crisp eye & hair micro-detail while honoring the tube.",
        bullets: [
            "60–70% is the organic broadcast sweet spot",
            "100% can look too smooth in dim light",
            "Pair with Real Tube Grain 110–130%"
        ],
        nodes: ["LANCZOS", "MIX", "SPAN 2×"],
        symbols: ["◯", "⋈", "◆"]
    )

    static let realGrain = FieldNote(
        code: "SPEC // ANE.02",
        title: "REAL TUBE GRAIN",
        summary: "Extracts the physical high-frequency grain from your 1983 Hitachi Saticon pickup tube that neural sharpening strips out, and weaves it back into 1080p.",
        bullets: [
            "Zero waxy AI skin",
            "100% real tube noise",
            "Sweet spot: 110–130%"
        ],
        nodes: ["83 TUBE", "HPF", "1080p"],
        symbols: ["~", "Δ", "+"]
    )

    static let microGrain = FieldNote(
        code: "ANE // GRN2",
        title: "PREAMP MICRO-GRAIN",
        summary: "Generates subtle horizontally-correlated 59.94p video-preamp texture weighted toward midtones and protected in deep shadows & highlights.",
        bullets: [
            "Adds tactile analog tooth in motion",
            "Horizontally correlated like real video",
            "Sweet spot: 45–65%"
        ],
        nodes: ["59.94Hz", "MIDTONE", "ANALOG"],
        symbols: ["≋", "◐", "✦"]
    )

    static let tint = FieldNote(
        code: "CLR // TINT",
        title: "SATICON GREEN ↔ MAG",
        summary: "Counteracts the characteristic faint green phosphor tint of aging 1980s Saticon tubes and indoor lamps without shifting exposure.",
        bullets: [
            "+16% to +28% restores healthy skin",
            "Luma-normalized so whites never clip",
            "One-tap Kill Green Cast preset above"
        ],
        nodes: ["GREEN", "WB NORM", "NEUTRAL"],
        symbols: ["◈", "⇄", "○"]
    )

    static let lut = FieldNote(
        code: "CLR // LUT",
        title: "HARDWARE .CUBE 3D LUT",
        summary: "Loads standard Premiere Pro or DaVinci Resolve .cube 3D LUTs directly into an Apple Metal hardware trilinear 3D texture.",
        bullets: [
            "Supports 17³, 33³, and 65³ .cube files",
            "Smooth 0–100% strength blending",
            "Zero extra GPU frame time"
        ],
        nodes: [".CUBE", "3D TEX", "GRADED"],
        symbols: ["▤", "❖", "✦"]
    )

    static let saaPll = FieldNote(
        code: "VRD // PLL",
        title: "SAA7115H TV-MODE PLL",
        summary: "Locks the Philips SAA7115H horizontal sync loop to tight crystal TV mode (0x08=0x60) for crisp vertical edges on a live Saticon camera.",
        bullets: [
            "ON (0x60): crisp live camera geometry",
            "OFF (0x78): loose VCR tracking mode",
            "Sent live over USB-C UDP :12346"
        ],
        nodes: ["SYNC", "TV-PLL", "STABLE"],
        symbols: ["∿", "⌖", "◆"]
    )

    static let saaPga = FieldNote(
        code: "VRD // PGA",
        title: "MANUAL ANALOG PGA",
        summary: "Disables automatic analog gain pumping (0x03=0x71) so bright lamps or windows entering the Saticon frame never cause sudden exposure shifts.",
        bullets: [
            "Locks actual analog front-end amp",
            "Dial 0x04 gain cleanly by eye",
            "Prevents highlight breathing"
        ],
        nodes: ["ANALOG", "LOCK 0x04", "9-BIT"],
        symbols: ["~", "⊞", "◈"]
    )

    static let recording = FieldNote(
        code: "REC // DISK",
        title: "INTERNAL MASTER REC",
        summary: "Captures the full processed 1440×1080p59.94 feed with optional AAC mic audio straight to Photos — standalone OR simultaneously while live!",
        bullets: [
            "HEVC 45M (~330 MB/min) or ProRes 422",
            "Wall-clock PTS — never drifts speed",
            "Auto-backups to Files if Photos off"
        ],
        nodes: ["59.94p", "HEVC/PR", "PHOTOS"],
        symbols: ["◈", "●", "✓"]
    )

    static let streaming = FieldNote(
        code: "NET // RTMP",
        title: "YOUTUBE LIVE RTMP",
        summary: "Pushes hardware H.264 59.94p RTMP out over 5G or Wi-Fi simultaneously while USB-C Ethernet ingests the 22 Mbps Sony VRD-MC3 feed.",
        bullets: [
            "Enable Auto-Record for local masters",
            "Built-in live chat right in dark margin",
            "USB stays local-only (10.77.0.2)"
        ],
        nodes: ["5G/WIFI", "H.264", "YOUTUBE"],
        symbols: ["⌁", "▶", "◉"]
    )
}

// ============================================================================
// VECTOR SHAPES: Crisp Diamond + 45° Chamfered Glass Blade
// ============================================================================
struct DiamondShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.midX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        p.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.midY))
        p.closeSubpath()
        return p
    }
}

struct ChamferedBladeShape: Shape {
    var notch: CGFloat = 14
    func path(in rect: CGRect) -> Path {
        let n = min(notch, min(rect.width, rect.height) * 0.25)
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX - n, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + n))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX + n, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - n))
        p.closeSubpath()
        return p
    }
}

// ============================================================================
// TACTILE OPTICAL FILM GRAIN GENERATOR (Cached 128x128 tile — zero CPU per frame!)
// ============================================================================
enum OpticalGrainCache {
    static let tileImage: UIImage = {
        let sz = 128
        var bytes = [UInt8](repeating: 128, count: sz * sz * 4)
        var state: UInt32 = 0x1983_C830
        for i in 0..<(sz * sz) {
            // Fast xorshift32 + 2-tap triangular approximation for organic optical vellum grain
            state ^= state << 13; state ^= state >> 17; state ^= state << 5
            let a = Int(state & 0xFF)
            state ^= state << 13; state ^= state >> 17; state ^= state << 5
            let b = Int(state & 0xFF)
            let v = UInt8((a + b) >> 1)
            let off = i * 4
            bytes[off]     = v
            bytes[off + 1] = v
            bytes[off + 2] = v
            bytes[off + 3] = 255
        }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        if let provider = CGDataProvider(data: Data(bytes) as CFData),
           let cg = CGImage(
               width: sz, height: sz, bitsPerComponent: 8, bitsPerPixel: 32,
               bytesPerRow: sz * 4, space: colorSpace, bitmapInfo: bitmapInfo,
               provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
           ) {
            return UIImage(cgImage: cg)
        }
        return UIImage()
    }()
}

// ============================================================================
// LIVING VIRIDIAN-BOTANICAL ATMOSPHERE BACKDROP
// Gently swaying Japanese fern fronds & veined ginkgo leaves, drifting celadon
// sunbeams, 14 rising luminous dust motes, halftone dot-matrix, diagonal
// micro-weave, orbital drafting rings, bottom ruler ticks, and living grain!
// ============================================================================
struct BotanicalAtmosphereView: View {
    let isLive: Bool

    /// Slow, gentle conservatory draft: calm and unhurried, yet softly noticeable whenever your eye rests on the foliage.
    private static func organicGust(t: Double, delay: Double) -> Double {
        let u = t - delay
        let swell = 0.5 + 0.5 * sin(u * 0.21 + 0.55 * sin(u * 0.11 + 0.4))
        let gustEnv = pow(max(0.0, swell - 0.12) / 0.88, 1.5)
        let drift = 0.45 * sin(u * 0.28 + 0.6) + 0.25 * sin(u * 0.44 + 2.1)
        return 0.18 + gustEnv * 0.62 + drift * (0.35 + 0.30 * gustEnv)
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20.0)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let drift = CGFloat(sin(t * 0.16) * 14.0 + sin(t * 0.07) * 6.0)
            let grainStep = Int(t * 9.0) & 7
            let gx = CGFloat((grainStep * 37) % 128)
            let gy = CGFloat((grainStep * 53) % 128)

            ZStack {
                Canvas { ctx, size in
                    let w = size.width
                    let h = size.height

                    // 1. Deep pine-viridian / jade twilight gradient
                    ctx.fill(
                        Path(CGRect(origin: .zero, size: size)),
                        with: .linearGradient(
                            Gradient(colors: [
                                Color(red: 0.024, green: 0.095, blue: 0.095),
                                Color(red: 0.055, green: 0.195, blue: 0.175),
                                Color(red: 0.020, green: 0.075, blue: 0.080)
                            ]),
                            startPoint: CGPoint(x: 0, y: 0),
                            endPoint: CGPoint(x: w, y: h)
                        )
                    )

                    // Left & Right soft breathing conservatory radial glow pools
                    let breatheGlow = 0.88 + 0.12 * sin(t * 0.42)
                    let glowL = Path(ellipseIn: CGRect(x: -w * 0.15, y: -h * 0.10, width: w * 0.45, height: h * 0.85))
                    ctx.fill(glowL, with: .radialGradient(
                        Gradient(colors: [CyberTheme.jade.opacity(0.18 * breatheGlow), .clear]),
                        center: CGPoint(x: w * 0.07 + drift * 0.4, y: h * 0.28),
                        startRadius: 8, endRadius: max(w, h) * 0.36
                    ))
                    let glowR = Path(ellipseIn: CGRect(x: w * 0.68, y: h * 0.12, width: w * 0.48, height: h * 0.90))
                    ctx.fill(glowR, with: .radialGradient(
                        Gradient(colors: [CyberTheme.celadon.opacity(0.19 * breatheGlow), .clear]),
                        center: CGPoint(x: w * 0.92 - drift * 0.4, y: h * 0.62),
                        startRadius: 8, endRadius: max(w, h) * 0.38
                    ))

                    // 2. Slowly drifting diagonal celadon & sun-mist prism shafts
                    let shafts: [(CGFloat, CGFloat, CGFloat, Double)] = [
                        (-0.07, 0.15, 0.17, 0.14 * breatheGlow),
                        ( 0.06, 0.20, 0.11, 0.08 * breatheGlow),
                        ( 0.72, 0.94, 0.19, 0.15 * breatheGlow),
                        ( 0.85, 1.05, 0.12, 0.09 * breatheGlow)
                    ]
                    for (x0f, x1f, sl, a) in shafts {
                        var p = Path()
                        let x0 = w * x0f + drift
                        let x1 = w * x1f + drift
                        let dx = w * sl
                        p.move(to: CGPoint(x: x0 + dx, y: 0))
                        p.addLine(to: CGPoint(x: x1 + dx, y: 0))
                        p.addLine(to: CGPoint(x: x1 - dx, y: h))
                        p.addLine(to: CGPoint(x: x0 - dx, y: h))
                        p.closeSubpath()
                        ctx.fill(p, with: .linearGradient(
                            Gradient(colors: [CyberTheme.celadon.opacity(a), CyberTheme.jade.opacity(a * 0.55), .clear]),
                            startPoint: CGPoint(x: x0 + dx, y: 0),
                            endPoint: CGPoint(x: x1 - dx, y: h)
                        ))
                    }

                    // 3. Architectural Halftone Dot-Matrix fading gently in outer margins
                    var dots = Path()
                    let step: CGFloat = 16
                    var y: CGFloat = 20
                    while y < h - 20 {
                        var x: CGFloat = 18
                        while x < w - 18 {
                            let edge = abs((x / w) - 0.5) * 2.0
                            if edge > 0.42 || h > w {
                                dots.addRect(CGRect(x: x, y: y, width: 1.2, height: 1.2))
                            }
                            x += step
                        }
                        y += step
                    }
                    ctx.fill(dots, with: .color(CyberTheme.celadon.opacity(0.14)))

                    // 4. Subtle diagonal botanical micro-weave along top & bottom bands
                    var weave = Path()
                    var wx: CGFloat = -24
                    while wx < w + 24 {
                        weave.move(to: CGPoint(x: wx, y: 0))
                        weave.addLine(to: CGPoint(x: wx + 22, y: 22))
                        weave.move(to: CGPoint(x: wx, y: h - 22))
                        weave.addLine(to: CGPoint(x: wx + 22, y: h))
                        wx += 16
                    }
                    ctx.stroke(weave, with: .color(CyberTheme.celadon.opacity(0.07)), lineWidth: 0.75)

                    // 5. Organic Komorebi Cantilevered Foliage (Anchored roots + traveling wind-gust flex + soft depth shadow!)
                    if w > h {
                        // Soft depth-of-field shadow layer behind frosted glass
                        ctx.drawLayer { shadowCtx in
                            shadowCtx.addFilter(.blur(radius: 5.5))
                            Self.drawFernFrond(in: &shadowCtx, origin: CGPoint(x: -14, y: h * 0.90), baseAngleDeg: -58, length: h * 0.72, leaflets: 9, restCurve: -0.25, t: t, windDelay: 0.0, windDir: 1.0, isShadow: true)
                            Self.drawFernFrond(in: &shadowCtx, origin: CGPoint(x: w + 16, y: h * 0.12), baseAngleDeg: 132, length: h * 0.70, leaflets: 9, restCurve: 0.23, t: t, windDelay: 1.6, windDir: -1.0, isShadow: true)
                        }
                        // Delicate translucent backlit fern silhouettes & anchored edge Ginkgo sprigs
                        Self.drawFernFrond(in: &ctx, origin: CGPoint(x: -10, y: h * 0.88), baseAngleDeg: -58, length: h * 0.70, leaflets: 9, restCurve: -0.26, t: t, windDelay: 0.0, windDir: 1.0, isShadow: false)
                        Self.drawFernFrond(in: &ctx, origin: CGPoint(x: w + 12, y: h * 0.10), baseAngleDeg: 132, length: h * 0.68, leaflets: 9, restCurve: 0.24, t: t, windDelay: 1.6, windDir: -1.0, isShadow: false)
                        Self.drawAnchoredGinkgo(in: &ctx, anchor: CGPoint(x: w * 0.95, y: h + 10), stemLen: 56, baseAngleDeg: -118, scale: 46, t: t, windDelay: 1.9, windDir: -1.0)
                        Self.drawAnchoredGinkgo(in: &ctx, anchor: CGPoint(x: w * 0.05, y: -8), stemLen: 48, baseAngleDeg: 58, scale: 36, t: t, windDelay: 0.4, windDir: 1.0)
                    } else {
                        ctx.drawLayer { shadowCtx in
                            shadowCtx.addFilter(.blur(radius: 5.0))
                            Self.drawFernFrond(in: &shadowCtx, origin: CGPoint(x: -16, y: h * 0.95), baseAngleDeg: -56, length: w * 0.80, leaflets: 9, restCurve: -0.22, t: t, windDelay: 0.0, windDir: 1.0, isShadow: true)
                            Self.drawFernFrond(in: &shadowCtx, origin: CGPoint(x: w + 14, y: h * 0.59), baseAngleDeg: 144, length: w * 0.70, leaflets: 8, restCurve: 0.20, t: t, windDelay: 1.5, windDir: -1.0, isShadow: true)
                        }
                        Self.drawFernFrond(in: &ctx, origin: CGPoint(x: -12, y: h * 0.94), baseAngleDeg: -56, length: w * 0.78, leaflets: 9, restCurve: -0.22, t: t, windDelay: 0.0, windDir: 1.0, isShadow: false)
                        Self.drawFernFrond(in: &ctx, origin: CGPoint(x: w + 10, y: h * 0.58), baseAngleDeg: 144, length: w * 0.68, leaflets: 8, restCurve: 0.20, t: t, windDelay: 1.5, windDir: -1.0, isShadow: false)
                        Self.drawAnchoredGinkgo(in: &ctx, anchor: CGPoint(x: w * 0.92, y: h + 8), stemLen: 52, baseAngleDeg: -116, scale: 44, t: t, windDelay: 1.8, windDir: -1.0)
                    }

                    // 6. 18 Luminous Soft-Glow Rising Dust / Pollen Motes (Retina-visible in outer margins!)
                    for m in 0..<18 {
                        let mf = Double(m)
                        let sideX: Double = (m % 2 == 0) ? (0.03 + (mf * 0.029).truncatingRemainder(dividingBy: 0.20))
                                                         : (0.76 + (mf * 0.033).truncatingRemainder(dividingBy: 0.21))
                        let mx = w * CGFloat(sideX) + CGFloat(sin(t * (0.34 + mf * 0.03) + mf * 1.9)) * 9.0
                        let yPhase = (0.11 * mf + t * (0.018 + 0.0025 * Double(m % 5))).truncatingRemainder(dividingBy: 1.0)
                        let my = h * CGFloat(1.0 - yPhase)
                        let pulse = 0.35 + 0.65 * (0.5 + 0.5 * sin(t * 1.45 + mf * 1.4))
                        let rCore: CGFloat = (m % 3 == 0) ? 2.4 : 1.7
                        let rHalo: CGFloat = rCore * 3.0
                        let mCol = (m % 4 == 0) ? CyberTheme.copperGlow : CyberTheme.celadon
                        ctx.fill(
                            Path(ellipseIn: CGRect(x: mx - rHalo, y: my - rHalo, width: rHalo * 2, height: rHalo * 2)),
                            with: .color(mCol.opacity(0.14 * pulse))
                        )
                        ctx.fill(
                            Path(ellipseIn: CGRect(x: mx - rCore, y: my - rCore, width: rCore * 2, height: rCore * 2)),
                            with: .color(mCol.opacity(0.55 * pulse))
                        )
                    }

                    // 7. Giant golden-ratio orbital drafting arcs
                    let arc1 = Path(ellipseIn: CGRect(x: -w * 0.22, y: -h * 0.45, width: w * 0.58, height: h * 1.60))
                    ctx.stroke(arc1, with: .color(CyberTheme.pearl.opacity(0.11)), lineWidth: 0.8)
                    let arc2 = Path(ellipseIn: CGRect(x: w * 0.64, y: -h * 0.18, width: w * 0.62, height: h * 1.56))
                    ctx.stroke(arc2, with: .color(CyberTheme.jade.opacity(0.15)), lineWidth: 0.85)
                    let arc3 = Path(ellipseIn: CGRect(x: w * 0.72, y: h * 0.04, width: w * 0.46, height: h * 1.12))
                    ctx.stroke(arc3, with: .color(CyberTheme.copper.opacity(0.12)), lineWidth: 0.8)

                    // 8. Top & Bottom fine optical drafting hairlines + micro-tick scale + corner crosshairs (+)
                    var frameLines = Path()
                    frameLines.move(to: CGPoint(x: 16, y: 12)); frameLines.addLine(to: CGPoint(x: w - 16, y: 12))
                    frameLines.move(to: CGPoint(x: 16, y: h - 12)); frameLines.addLine(to: CGPoint(x: w - 16, y: h - 12))
                    var tx: CGFloat = 22
                    var idx = 0
                    while tx < w - 22 {
                        let th: CGFloat = (idx % 5 == 0) ? 6.0 : 2.8
                        frameLines.move(to: CGPoint(x: tx, y: h - 12))
                        frameLines.addLine(to: CGPoint(x: tx, y: h - 12 - th))
                        tx += 14
                        idx += 1
                    }
                    ctx.stroke(frameLines, with: .color(CyberTheme.pearl.opacity(0.22)), lineWidth: 0.75)

                    var crosses = Path()
                    for pt in [CGPoint(x: 20, y: 20), CGPoint(x: w - 20, y: 20), CGPoint(x: 20, y: h - 22), CGPoint(x: w - 20, y: h - 22)] {
                        crosses.move(to: CGPoint(x: pt.x - 4.5, y: pt.y)); crosses.addLine(to: CGPoint(x: pt.x + 4.5, y: pt.y))
                        crosses.move(to: CGPoint(x: pt.x, y: pt.y - 4.5)); crosses.addLine(to: CGPoint(x: pt.x, y: pt.y + 4.5))
                    }
                    ctx.stroke(crosses, with: .color(CyberTheme.copper.opacity(0.55)), lineWidth: 0.85)
                }

                // 9. Living Fine Optical Paper / Film Grain Overlay (~9 Hz organic analog shimmer!)
                Image(uiImage: OpticalGrainCache.tileImage)
                    .resizable(resizingMode: .tile)
                    .offset(x: -gx, y: -gy)
                    .padding(-128)
                    .blendMode(.overlay)
                    .opacity(0.125)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    /// Euler-Bernoulli Cantilever Fern Frond: root stays 100% anchored (0° rigid rotation),
    /// while wind bends progressively toward the flexible tip (`f^2.15`) with traveling wave lag & individual leaflet flutter!
    private static func drawFernFrond(
        in ctx: inout GraphicsContext,
        origin: CGPoint,
        baseAngleDeg: Double,
        length: CGFloat,
        leaflets: Int,
        restCurve: Double,
        t: Double,
        windDelay: Double,
        windDir: Double,
        isShadow: Bool
    ) {
        let rad0 = baseAngleDeg * .pi / 180.0
        let steps = 28
        let ds = length / CGFloat(steps)
        var stemPts: [CGPoint] = [origin]
        var stemAngs: [Double] = [rad0]
        var stemPath = Path()
        stemPath.move(to: origin)

        var cur = origin
        for i in 1...steps {
            let f = Double(i) / Double(steps)
            // Slow, languid elastic wave traveling gently from anchored root (f=0) -> tip (f=1)
            let gust = organicGust(t: t - f * 0.85, delay: windDelay)
            let shadowMul = isShadow ? 1.12 : 1.0
            let elasticFlex = windDir * gust * 0.19 * shadowMul * pow(f, 1.95)
            let ang = rad0 + restCurve * pow(f, 1.35) + elasticFlex
            cur = CGPoint(x: cur.x + CGFloat(cos(ang)) * ds, y: cur.y + CGFloat(sin(ang)) * ds)
            stemPts.append(cur)
            stemAngs.append(ang)
            stemPath.addLine(to: cur)
        }

        let fillCol = isShadow ? Color(red: 0.01, green: 0.05, blue: 0.045).opacity(0.34) : CyberTheme.celadon.opacity(0.105)
        let strokeCol = isShadow ? Color.clear : CyberTheme.celadon.opacity(0.145)
        ctx.stroke(stemPath, with: .color(isShadow ? fillCol : CyberTheme.celadon.opacity(0.18)), lineWidth: isShadow ? 2.2 : 0.9)

        for k in 1...leaflets {
            let f = 0.14 + 0.80 * (Double(k) / (Double(leaflets) + 0.5))
            let idx = min(steps - 1, Int(f * Double(steps)))
            let p0 = stemPts[idx]
            let tang = stemAngs[idx]
            let localGust = organicGust(t: t - f * 0.92, delay: windDelay)
            let env = pow(sin(f * .pi), 0.75)
            let llen = length * 0.24 * CGFloat(0.45 + 0.85 * env)
            let lw = max(2.8, llen * 0.24)

            for side in [-1.0, 1.0] {
                // Whisper-slow secondary leaflet breath (zero jitter!)
                let flutter = (0.032 * sin(t * 0.72 - f * 3.2 + side * 0.7) + 0.03 * windDir) * (0.35 + 0.65 * abs(localGust)) * f
                let lang = tang + side * (0.68 - 0.16 * f) + flutter
                let ex = p0.x + CGFloat(cos(lang)) * llen
                let ey = p0.y + CGFloat(sin(lang)) * llen
                let mx = (p0.x + ex) * 0.5
                let my = (p0.y + ey) * 0.5
                let nx = CGFloat(-sin(lang)) * lw
                let ny = CGFloat( cos(lang)) * lw

                var leaf = Path()
                leaf.move(to: p0)
                leaf.addQuadCurve(to: CGPoint(x: ex, y: ey), control: CGPoint(x: mx + nx, y: my + ny))
                leaf.addQuadCurve(to: p0, control: CGPoint(x: mx - nx * 0.7, y: my - ny * 0.7))
                leaf.closeSubpath()

                ctx.fill(leaf, with: .color(fillCol))
                if !isShadow {
                    ctx.stroke(leaf, with: .color(strokeCol), lineWidth: 0.6)
                    var vein = Path()
                    vein.move(to: p0); vein.addLine(to: CGPoint(x: ex, y: ey))
                    ctx.stroke(vein, with: .color(CyberTheme.pearl.opacity(0.10)), lineWidth: 0.5)
                }
            }
        }
    }

    /// Ginkgo leaf naturally anchored to the screen edge by a flexible curved petiole stem (zero detached bobbing!).
    private static func drawAnchoredGinkgo(
        in ctx: inout GraphicsContext,
        anchor: CGPoint,
        stemLen: CGFloat,
        baseAngleDeg: Double,
        scale: CGFloat,
        t: Double,
        windDelay: Double,
        windDir: Double
    ) {
        let rad0 = baseAngleDeg * .pi / 180.0
        let gust = organicGust(t: t, delay: windDelay)
        let tipFlex = windDir * gust * 0.13
        let mid = CGPoint(
            x: anchor.x + CGFloat(cos(rad0 + tipFlex * 0.35)) * stemLen * 0.55,
            y: anchor.y + CGFloat(sin(rad0 + tipFlex * 0.35)) * stemLen * 0.55
        )
        let center = CGPoint(
            x: anchor.x + CGFloat(cos(rad0 + tipFlex)) * stemLen,
            y: anchor.y + CGFloat(sin(rad0 + tipFlex)) * stemLen
        )
        // Curved petiole twig from edge anchor -> leaf base
        var petiole = Path()
        petiole.move(to: anchor)
        petiole.addQuadCurve(to: center, control: mid)
        ctx.stroke(petiole, with: .color(CyberTheme.celadon.opacity(0.16)), lineWidth: 0.9)

        let leafRad = rad0 + tipFlex * 1.45
        let steps = 18
        var pts: [CGPoint] = [center]
        var fan = Path()
        fan.move(to: center)
        for i in 0...steps {
            let f = Double(i) / Double(steps)
            let a = leafRad + (f - 0.5) * 1.45
            let notch = 1.0 - 0.18 * exp(-pow((f - 0.5) / 0.08, 2.0))
            let r = scale * CGFloat(notch * (0.94 + 0.06 * sin(f * .pi * 6.0)))
            let pt = CGPoint(x: center.x + CGFloat(cos(a)) * r, y: center.y + CGFloat(sin(a)) * r)
            pts.append(pt)
            fan.addLine(to: pt)
        }
        fan.closeSubpath()
        ctx.fill(fan, with: .color(CyberTheme.celadon.opacity(0.095)))
        ctx.stroke(fan, with: .color(CyberTheme.celadon.opacity(0.16)), lineWidth: 0.7)

        var veins = Path()
        for i in stride(from: 2, to: pts.count - 1, by: 3) {
            veins.move(to: center); veins.addLine(to: pts[i])
        }
        ctx.stroke(veins, with: .color(CyberTheme.pearl.opacity(0.11)), lineWidth: 0.55)
    }
}

// ============================================================================
// KINETIC 360° SATICON DEFLECTION ASTROLABE + SEGMENTED PHOSPHOR PLUME
// Counter-rotating outer degree ring + living electron-beam meridian arcs!
// ============================================================================
struct SaticonAstrolabeView: View {
    let isLive: Bool
    let isRecording: Bool
    let accent: Color
    var audioLevel: CGFloat = 0.0
    var vortexIntensity: CGFloat = 0.0 // 0 = calm idle, 1 = Black-Hole tab-collapse singularity burst!

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24.0)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let v = min(max(Double(vortexIntensity), 0.0), 1.0)
            let phase = t * (isLive || isRecording ? 0.42 : 0.16) + v * 3.4
            let ringRot = -t * 0.055 - v * 2.8 // Accelerates smoothly into singularity vortex during tab switches!
            let voiceBoost = min(max(audioLevel, 0.0), 1.0)
            let plumePulse = (0.85 + 0.15 * sin(t * 1.1)) + Double(voiceBoost) * 0.52 + v * 0.65

            Canvas { ctx, size in
                let c = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
                let r = min(size.width, size.height) * (0.38 + 0.025 * voiceBoost - 0.04 * CGFloat(v))

                // Black-Hole Event-Horizon Gravitational Shockwave Ring during tab collapse/re-expansion!
                if v > 0.02 {
                    let horizonR = r * (1.22 + 0.45 * CGFloat(v))
                    ctx.stroke(
                        Path(ellipseIn: CGRect(x: c.x - horizonR, y: c.y - horizonR, width: horizonR * 2, height: horizonR * 2)),
                        with: .color(CyberTheme.mint.opacity(0.68 * v)),
                        lineWidth: 1.6
                    )
                    ctx.fill(
                        Path(ellipseIn: CGRect(x: c.x - r * 0.9, y: c.y - r * 0.9, width: r * 1.8, height: r * 1.8)),
                        with: .radialGradient(
                            Gradient(colors: [CyberTheme.voidBg.opacity(0.85 * v), CyberTheme.mint.opacity(0.28 * v), .clear]),
                            center: c, startRadius: 2, endRadius: r * 0.95
                        )
                    )
                }

                // Counter-rotating 360° graduated degree ring (36 ticks!)
                let rOut = r * 1.18
                ctx.stroke(Path(ellipseIn: CGRect(x: c.x - rOut, y: c.y - rOut, width: rOut * 2, height: rOut * 2)),
                           with: .color(CyberTheme.pearl.opacity(0.22)), lineWidth: 0.75)
                for deg in stride(from: 0, to: 360, by: 10) {
                    let rad = Double(deg) * .pi / 180.0 + ringRot
                    let len: CGFloat = (deg % 30 == 0) ? 5.5 : 2.6
                    var tk = Path()
                    tk.move(to: CGPoint(x: c.x + CGFloat(cos(rad)) * rOut, y: c.y + CGFloat(sin(rad)) * rOut))
                    tk.addLine(to: CGPoint(x: c.x + CGFloat(cos(rad)) * (rOut + len), y: c.y + CGFloat(sin(rad)) * (rOut + len)))
                    ctx.stroke(tk, with: .color(deg % 90 == 0 ? CyberTheme.copper.opacity(0.74) : CyberTheme.celadon.opacity(0.30)), lineWidth: 0.8)
                }

                // Gently breathing segmented phosphor deflection plume arching on left rim
                let segs = 16
                for i in 0..<segs {
                    let f = CGFloat(i) / CGFloat(segs - 1)
                    let arch = sin(f * .pi)
                    let yy = c.y - r * 1.05 + f * (r * 2.1)
                    let sw = max(3.0, (0.15 + 0.78 * arch) * r * 0.46 * CGFloat(plumePulse))
                    let xx = c.x - r * 0.96 - sw * 0.4 - 10 * (f - 0.5)
                    ctx.fill(Path(CGRect(x: xx, y: yy, width: sw, height: 1.8)),
                             with: .color(CyberTheme.celadon.opacity((0.12 + 0.44 * Double(arch)) * plumePulse)))
                }

                // Copper precision tube ring + jade inner target
                ctx.stroke(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)),
                           with: .color(CyberTheme.copper.opacity(0.84)), lineWidth: 1.0)
                let r2 = r * 0.64
                ctx.stroke(Path(ellipseIn: CGRect(x: c.x - r2, y: c.y - r2, width: r2 * 2, height: r2 * 2)),
                           with: .color(accent.opacity(0.62)), lineWidth: 0.85)

                // 3 rotating electron-beam meridian projection arcs
                for i in 0..<3 {
                    let ang = phase + Double(i) * (.pi / 3.0)
                    let rx = max(5.0, CGFloat(abs(cos(ang))) * r)
                    ctx.stroke(Path(ellipseIn: CGRect(x: c.x - rx, y: c.y - r, width: rx * 2, height: r * 2)),
                               with: .color(accent.opacity(0.36)), lineWidth: 0.75)
                }

                // Subtle latitude scan lines
                for frac in [-0.42, 0.0, 0.42] {
                    let yy = c.y + CGFloat(frac) * r
                    let hw = CGFloat(sqrt(max(0.0, 1.0 - frac * frac))) * r
                    var lat = Path()
                    lat.move(to: CGPoint(x: c.x - hw, y: yy))
                    lat.addLine(to: CGPoint(x: c.x + hw, y: yy))
                    ctx.stroke(lat, with: .color(CyberTheme.pearl.opacity(0.20)), lineWidth: 0.65)
                }

                // Active 4:3 Saticon raster frame inside tube circle
                let bw = r * 0.86
                let bh = bw * 0.75
                ctx.stroke(Path(CGRect(x: c.x - bw * 0.5, y: c.y - bh * 0.5, width: bw, height: bh)),
                           with: .color(CyberTheme.copperGlow.opacity(0.82)), lineWidth: 0.9)

                // Glowing live electron beam center
                let dotR: CGFloat = isRecording ? 3.5 : 2.6
                let dotCol = isRecording ? CyberTheme.tally : (isLive ? CyberTheme.mint : CyberTheme.copper)
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - dotR, y: c.y - dotR, width: dotR * 2, height: dotR * 2)),
                         with: .color(dotCol))
                ctx.stroke(Path(ellipseIn: CGRect(x: c.x - dotR * 2.1, y: c.y - dotR * 2.1, width: dotR * 4.2, height: dotR * 4.2)),
                           with: .color(dotCol.opacity(0.45)), lineWidth: 0.8)
            }
        }
        .allowsHitTesting(false)
    }
}

/// Kinetic Diamond Spine Node — pure CoreAnimation GPU-composited breathing & echo halo
/// (eliminates 7 simultaneous main-thread TimelineView timers for 0% idle CPU & 120 Hz ProMotion smoothness!)
struct LivingDiamondNode: View {
    let selected: Bool
    let accent: Color
    var phaseOffset: Double = 0.0

    @State private var breathe: Bool = false
    @State private var echoExpand: Bool = false

    var body: some View {
        ZStack {
            if selected {
                DiamondShape()
                    .stroke(accent.opacity(echoExpand ? 0.0 : 0.72), lineWidth: 1.1)
                    .frame(width: 12, height: 12)
                    .scaleEffect(echoExpand ? 2.3 : 1.0)
                    .onAppear {
                        echoExpand = false
                        withAnimation(.easeOut(duration: 2.1).repeatForever(autoreverses: false)) {
                            echoExpand = true
                        }
                    }
                    .onDisappear { echoExpand = false }
            }
            DiamondShape()
                .fill(selected ? accent : CyberTheme.deepInk)
                .frame(width: selected ? 12.5 : 8.5, height: selected ? 12.5 : 8.5)
                .overlay(
                    DiamondShape().stroke(selected ? CyberTheme.pearl : CyberTheme.copper.opacity(0.92), lineWidth: 1.05)
                )
                .scaleEffect(selected ? (breathe ? 1.10 : 0.94) : (breathe ? 1.06 : 0.95))
                .rotationEffect(.degrees(selected ? 0 : (breathe ? 6.0 : -6.0)))
        }
        .frame(width: 24, height: 24)
        .onAppear {
            let delay = (phaseOffset.truncatingRemainder(dividingBy: 2.4)) * 0.25
            withAnimation(.easeInOut(duration: 2.4).delay(delay).repeatForever(autoreverses: true)) {
                breathe = true
            }
        }
    }
}

/// Razor-sleek draggable copper split handle (`⋮` in Landscape / `⋯` in Portrait) for resizing Web vs Saticon!
struct CopperSplitHandle: View {
    let isVertical: Bool
    let isDragging: Bool

    var body: some View {
        ZStack {
            if isVertical {
                Rectangle()
                    .fill(isDragging ? CyberTheme.mint.opacity(0.65) : CyberTheme.copperDim)
                    .frame(width: 1, height: 64)
                VStack(spacing: 4) {
                    Circle().fill(isDragging ? CyberTheme.mint : CyberTheme.copperGlow).frame(width: 2.5, height: 2.5)
                    DiamondShape().fill(isDragging ? CyberTheme.mint : CyberTheme.copper).frame(width: 6, height: 6)
                    Circle().fill(isDragging ? CyberTheme.mint : CyberTheme.copperGlow).frame(width: 2.5, height: 2.5)
                }
            } else {
                Rectangle()
                    .fill(isDragging ? CyberTheme.mint.opacity(0.65) : CyberTheme.copperDim)
                    .frame(width: 68, height: 1)
                HStack(spacing: 5) {
                    Circle().fill(isDragging ? CyberTheme.mint : CyberTheme.copperGlow).frame(width: 2.5, height: 2.5)
                    DiamondShape().fill(isDragging ? CyberTheme.mint : CyberTheme.copper).frame(width: 6, height: 6)
                    Circle().fill(isDragging ? CyberTheme.mint : CyberTheme.copperGlow).frame(width: 2.5, height: 2.5)
                }
            }
        }
        .frame(width: isVertical ? 16 : 90, height: isVertical ? 96 : 16)
        .contentShape(Rectangle())
    }
}

/// Delicate optical carrier pulse gliding slowly along the spine thread (100% GPU CoreAnimation — zero TimelineView!)
struct SpineCarrierThread: View {
    let isVertical: Bool
    @State private var sweep: Bool = false

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: isVertical ? .top : .leading) {
                Rectangle()
                    .fill(CyberTheme.celadon.opacity(0.28))
                    .frame(width: isVertical ? 1 : nil, height: isVertical ? nil : 1)

                if isVertical {
                    LinearGradient(colors: [.clear, CyberTheme.mint.opacity(0.75), .clear], startPoint: .top, endPoint: .bottom)
                        .frame(width: 1.8, height: 34)
                        .offset(y: sweep ? max(0, geo.size.height - 34) : 0)
                } else {
                    LinearGradient(colors: [.clear, CyberTheme.mint.opacity(0.75), .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: 42, height: 1.8)
                        .offset(x: sweep ? max(0, geo.size.width - 42) : 0)
                }
            }
            .onAppear {
                withAnimation(.linear(duration: 5.2).repeatForever(autoreverses: false)) {
                    sweep = true
                }
            }
        }
        .allowsHitTesting(false)
    }
}

// ============================================================================
// DELICATE VIEWFINDER CORNER REGISTRATION BRACKETS (⌜ ⌝ ⌞ ⌟)
// ============================================================================
struct ViewfinderBracketsOverlay: View {
    let isTallyActive: Bool

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            let c = isTallyActive ? CyberTheme.tally : CyberTheme.copper
            let L: CGFloat = 16
            let g: CGFloat = 3

            ZStack {
                Rectangle()
                    .stroke(c.opacity(isTallyActive ? 0.82 : 0.45), lineWidth: 1)

                Path { p in
                    // Top-Left
                    p.move(to: CGPoint(x: -g, y: -g + L)); p.addLine(to: CGPoint(x: -g, y: -g)); p.addLine(to: CGPoint(x: -g + L, y: -g))
                    // Top-Right
                    p.move(to: CGPoint(x: w + g - L, y: -g)); p.addLine(to: CGPoint(x: w + g, y: -g)); p.addLine(to: CGPoint(x: w + g, y: -g + L))
                    // Bottom-Left
                    p.move(to: CGPoint(x: -g, y: h + g - L)); p.addLine(to: CGPoint(x: -g, y: h + g)); p.addLine(to: CGPoint(x: -g + L, y: h + g))
                    // Bottom-Right
                    p.move(to: CGPoint(x: w + g - L, y: h + g)); p.addLine(to: CGPoint(x: w + g, y: h + g)); p.addLine(to: CGPoint(x: w + g, y: h + g - L))
                }
                .stroke(c, lineWidth: isTallyActive ? 2.0 : 1.25)
            }
        }
        .allowsHitTesting(false)
    }
}

// ============================================================================
// 45° CHAMFERED FROSTED MICA GLASS BLADE
// ============================================================================
struct ChamferedGlassBlade<Content: View>: View {
    let code: String
    let title: String
    let accent: Color
    var onClose: (() -> Void)? = nil
    @ViewBuilder let content: () -> Content

    var body: some View {
        let shape = ChamferedBladeShape(notch: 14)

        VStack(spacing: 0) {
            // Micro-scanline architectural titlebar with diagonal left bar & corner diamond
            HStack(spacing: 8) {
                Rectangle()
                    .fill(accent)
                    .frame(width: 4, height: 22)

                VStack(alignment: .leading, spacing: 1) {
                    Text(code)
                        .font(.system(size: 8.5, weight: .heavy, design: .monospaced))
                        .tracking(1.1)
                        .foregroundColor(accent)
                    Text(title)
                        .font(.system(size: 11.5, weight: .semibold))
                        .tracking(0.5)
                        .foregroundColor(CyberTheme.ink)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                DiamondShape()
                    .fill(CyberTheme.copperGlow.opacity(0.85))
                    .frame(width: 6, height: 6)

                if let close = onClose {
                    Button(action: close) {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundColor(CyberTheme.inkDim)
                            .frame(width: 20, height: 20)
                            .background(CyberTheme.voidBg.opacity(0.55))
                            .overlay(Rectangle().stroke(CyberTheme.copperDim, lineWidth: 0.75))
                    }
                    .padding(.trailing, 8)
                }
            }
            .padding(.leading, 4)
            .padding(.vertical, 6)
            .background(
                ZStack {
                    CyberTheme.headerBg
                    VStack(spacing: 2.5) {
                        ForEach(0..<6, id: \.self) { _ in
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
                shape.fill(.ultraThinMaterial)
                shape.fill(CyberTheme.glass)
                // Micro-dot architectural paper texture inside glass blade
                Canvas { ctx, sz in
                    var dots = Path()
                    var yy: CGFloat = 42
                    while yy < sz.height - 10 {
                        var xx: CGFloat = 12
                        while xx < sz.width - 10 {
                            dots.addRect(CGRect(x: xx, y: yy, width: 1, height: 1))
                            xx += 16
                        }
                        yy += 16
                    }
                    ctx.fill(dots, with: .color(CyberTheme.celadon.opacity(0.11)))
                }
                .allowsHitTesting(false)
                Image(uiImage: OpticalGrainCache.tileImage)
                    .resizable(resizingMode: .tile)
                    .blendMode(.overlay)
                    .opacity(0.065)
                    .allowsHitTesting(false)
            }
            .clipShape(shape)
        )
        .overlay(shape.stroke(CyberTheme.copper.opacity(0.90), lineWidth: 1.0))
        .shadow(color: CyberTheme.jade.opacity(0.10), radius: 10, x: 0, y: 0)
    }
}

// ============================================================================
// CUSTOM SCULPTED 20-SEGMENT TOUCH-DRAGGABLE OPTICAL PLASMA METER
// (Replaces every generic iOS slider!)
// ============================================================================
struct SegmentedPlasmaMeter: View {
    let label: String
    @Binding var value: Float
    let range: ClosedRange<Float>
    let pct: Bool
    var signed: Bool = false
    var suffix: String = ""
    let accent: Color
    let isNoteActive: Bool
    let onInspect: () -> Void

    private let segments = 20

    private var fraction: Double {
        let span = max(1e-5, range.upperBound - range.lowerBound)
        return Double(min(max((value - range.lowerBound) / span, 0), 1))
    }

    private var formattedValue: String {
        if pct {
            let p = Int(round(value * 100))
            return (signed && p > 0 ? "+" : "") + "\(p)%"
        }
        return (signed && value > 0 ? "+" : "") + String(format: "%.2f", value) + suffix
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Text(label)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(CyberTheme.ink.opacity(0.92))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(formattedValue)
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundColor(accent)
                SpecQuestionBadge(active: isNoteActive, action: onInspect)
            }

            // Touch-draggable 20-segment phosphor meter!
            GeometryReader { geo in
                let lit = Int(round(fraction * Double(segments)))
                VStack(spacing: 3) {
                    HStack(spacing: 2.5) {
                        ForEach(0..<segments, id: \.self) { i in
                            let isLit = (i < lit)
                            let isLead = (i == lit - 1 && lit > 0)
                            let isHot = (i >= lit - 4 && isLit)
                            Rectangle()
                                .fill(isLead ? CyberTheme.pearl : (isLit ? accent.opacity(isHot ? 0.92 : 0.65) : CyberTheme.pearl.opacity(0.14)))
                                .frame(maxWidth: .infinity)
                                .frame(height: isLit ? 9.5 : 5.5)
                        }
                    }
                    .frame(height: 11, alignment: .center)

                    Rectangle().fill(CyberTheme.pearl.opacity(0.16)).frame(height: 0.6)
                }
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 6)
                        .onChanged { g in
                            // Only scrub when dragging horizontally so vertical menu scrolling never fights sliders!
                            guard abs(g.translation.width) >= abs(g.translation.height) * 0.75 else { return }
                            let f = min(max(g.location.x / max(1, geo.size.width), 0), 1)
                            let next = range.lowerBound + Float(f) * (range.upperBound - range.lowerBound)
                            value = next
                        }
                )
                .onTapGesture(coordinateSpace: .local) { loc in
                    let f = min(max(loc.x / max(1, geo.size.width), 0), 1)
                    value = range.lowerBound + Float(f) * (range.upperBound - range.lowerBound)
                }
            }
            .frame(height: 18)
        }
    }
}

/// Custom Sculpted Architectural Switch (`[ ON ]` / `[ — ]`) — zero default iOS green toggles!
struct ArchitecturalSwitch: View {
    let label: String
    @Binding var isOn: Bool
    let isNoteActive: Bool
    let onInspect: () -> Void

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                Text(label)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(CyberTheme.ink.opacity(0.92))
                    .lineLimit(1)
                Spacer(minLength: 4)
                SpecQuestionBadge(active: isNoteActive, action: onInspect)
                Button(action: { isOn.toggle() }) {
                    Text(isOn ? "[ ON ]" : "[ — ]")
                        .font(.system(size: 10, weight: .heavy, design: .monospaced))
                        .foregroundColor(isOn ? CyberTheme.mint : CyberTheme.inkDim)
                        .padding(.horizontal, 5).padding(.vertical, 2)
                        .background(isOn ? CyberTheme.mint.opacity(0.14) : Color.clear)
                        .overlay(Rectangle().stroke(isOn ? CyberTheme.mint.opacity(0.65) : CyberTheme.celadon.opacity(0.20), lineWidth: 0.75))
                }
            }
            Rectangle().fill(CyberTheme.celadon.opacity(0.14)).frame(height: 0.6)
        }
    }
}

/// Live 20-Segment Botanical Plasma Audio Peak & Gain-Reduction Meter (dBFS).
struct BroadcastVUMeterBar: View {
    let label: String
    let dbValue: Float
    let minDb: Float
    let maxDb: Float
    var isGainReduction: Bool = false

    private let segments = 20

    private var litCount: Int {
        if isGainReduction {
            let frac = min(max(dbValue / 18.0, 0), 1)
            return Int(round(frac * Float(segments)))
        }
        let span = max(1.0, maxDb - minDb)
        let frac = min(max((dbValue - minDb) / span, 0), 1)
        return Int(round(frac * Float(segments)))
    }

    var body: some View {
        HStack(spacing: 6) {
            Text(label)
                .font(.system(size: 8.5, weight: .heavy, design: .monospaced))
                .foregroundColor(CyberTheme.inkDim)
                .frame(width: 26, alignment: .leading)

            HStack(spacing: 2) {
                ForEach(0..<segments, id: \.self) { i in
                    let isLit: Bool = isGainReduction ? (i >= segments - litCount) : (i < litCount)
                    let segCol: Color = {
                        if isGainReduction { return CyberTheme.copper }
                        if i >= 17 { return CyberTheme.tally }
                        if i >= 13 { return CyberTheme.copperGlow }
                        return CyberTheme.mint
                    }()
                    Rectangle()
                        .fill(isLit ? segCol : CyberTheme.pearl.opacity(0.12))
                        .frame(maxWidth: .infinity)
                        .frame(height: isLit ? 8 : 5)
                }
            }
            .frame(height: 9)

            Text(isGainReduction
                 ? (dbValue > 0.2 ? String(format: "-%.1fdB", dbValue) : "0.0dB")
                 : (dbValue <= minDb + 0.5 ? "-∞" : String(format: "%.0fdB", dbValue)))
                .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                .foregroundColor(isGainReduction ? CyberTheme.copper : (dbValue > -3.0 ? CyberTheme.tally : CyberTheme.celadon))
                .frame(width: 38, alignment: .trailing)
        }
    }
}

struct SpecQuestionBadge: View {
    let active: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text("?")
                .font(.system(size: 9, weight: .black, design: .monospaced))
                .foregroundColor(active ? CyberTheme.deepInk : CyberTheme.jade)
                .frame(width: 15, height: 15)
                .background(active ? CyberTheme.jade : CyberTheme.voidBg.opacity(0.55))
                .overlay(Rectangle().stroke(CyberTheme.jade.opacity(0.75), lineWidth: 0.75))
        }
    }
}

// ============================================================================
// TASTEFUL NON-BLOCKY BOTANICAL SCROLL VIEW (Slender Scrubbable Optical Rail!)
// Ultra-thin 1.5pt celadon hairline track + glowing copper-amber diamond-tipped
// indicator thumb. Both follows native scrolling AND lets you drag smoothly
// along the right edge to scrub through menu options effortlessly!
// ============================================================================
private struct ScrollOffsetKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

private struct ScrollContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 1
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

struct BotanicalScrollView<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @State private var viewportH: CGFloat = 1
    @State private var contentH: CGFloat = 1
    @State private var offsetY: CGFloat = 0
    @State private var isScrubbing: Bool = false

    private var scrollableDistance: CGFloat {
        max(0, contentH - viewportH)
    }

    private var scrollFraction: CGFloat {
        guard scrollableDistance > 2 else { return 0 }
        return min(max(-offsetY / scrollableDistance, 0), 1)
    }

    var body: some View {
        GeometryReader { outerGeo in
            ScrollViewReader { proxy in
                HStack(spacing: 0) {
                    ScrollView(.vertical, showsIndicators: false) {
                        content()
                            .id("botanical_scroll_body")
                            .background(
                                GeometryReader { innerGeo in
                                    Color.clear
                                        .preference(
                                            key: ScrollOffsetKey.self,
                                            value: innerGeo.frame(in: .named("botanicalScroll")).minY
                                        )
                                        .preference(
                                            key: ScrollContentHeightKey.self,
                                            value: innerGeo.size.height
                                        )
                                }
                            )
                    }
                    .coordinateSpace(name: "botanicalScroll")
                    .onPreferenceChange(ScrollOffsetKey.self) { val in
                        if !isScrubbing { offsetY = val }
                    }
                    .onPreferenceChange(ScrollContentHeightKey.self) { val in
                        contentH = max(1, val)
                    }

                    // Tasteful non-blocky optical scroll rail (only visible when content overflows!)
                    if scrollableDistance > 8 {
                        GeometryReader { trackGeo in
                            let th = max(24, trackGeo.size.height - 16)
                            let thumbFrac = min(max(viewportH / max(1, contentH), 0.14), 0.72)
                            let thumbH = max(18, th * thumbFrac)
                            let travel = max(0, th - thumbH)
                            let thumbY = 8 + travel * scrollFraction

                            ZStack(alignment: .top) {
                                // Razor-thin 1.5pt celadon hairline track
                                Rectangle()
                                    .fill(CyberTheme.celadon.opacity(0.20))
                                    .frame(width: 1.5, height: th)
                                    .offset(y: 8)

                                // Delicate glowing copper/mint hairline thumb with top & bottom micro-diamonds
                                VStack(spacing: 0) {
                                    DiamondShape()
                                        .fill(isScrubbing ? CyberTheme.mint : CyberTheme.copperGlow)
                                        .frame(width: 5, height: 5)
                                    Rectangle()
                                        .fill(isScrubbing ? CyberTheme.mint : CyberTheme.copper)
                                        .frame(width: 2.2, height: max(8, thumbH - 10))
                                    DiamondShape()
                                        .fill(isScrubbing ? CyberTheme.mint : CyberTheme.copperGlow)
                                        .frame(width: 5, height: 5)
                                }
                                .offset(y: thumbY)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .contentShape(Rectangle())
                            .gesture(
                                DragGesture(minimumDistance: 0)
                                    .onChanged { g in
                                        isScrubbing = true
                                        let frac = min(max((g.location.y - 8) / max(1, th), 0), 1)
                                        offsetY = -frac * scrollableDistance
                                        proxy.scrollTo("botanical_scroll_body", anchor: UnitPoint(x: 0.5, y: frac))
                                    }
                                    .onEnded { _ in
                                        isScrubbing = false
                                    }
                            )
                        }
                        .frame(width: 18)
                    }
                }
            }
            .onAppear { viewportH = max(1, outerGeo.size.height) }
            .onChange(of: outerGeo.size.height) { _, newH in viewportH = max(1, newH) }
        }
    }
}

// ============================================================================
// OPPOSITE-SIDE EDITORIAL SPECIFICATION PLATE + VECTOR SIGNAL-FLOW DIAGRAM
// ============================================================================
struct EditorialSpecPlate: View {
    let note: FieldNote
    let onDismiss: () -> Void

    var body: some View {
        ChamferedGlassBlade(code: note.code, title: note.title, accent: CyberTheme.jade, onClose: onDismiss) {
            BotanicalScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    // Mini 3-Node Vector Signal-Flow Schematic (2002 Japanese hardware manual charm!)
                    HStack(spacing: 0) {
                        ForEach(0..<min(3, note.nodes.count), id: \.self) { idx in
                            let col: Color = (idx == 0) ? CyberTheme.copper : (idx == 1 ? CyberTheme.jade : CyberTheme.mint)
                            VStack(spacing: 4) {
                                ZStack {
                                    Circle()
                                        .stroke(col.opacity(0.88), lineWidth: 1)
                                        .frame(width: 26, height: 26)
                                    Text(idx < note.symbols.count ? note.symbols[idx] : "◆")
                                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                                        .foregroundColor(col)
                                }
                                Text(note.nodes[idx])
                                    .font(.system(size: 7.5, weight: .heavy, design: .monospaced))
                                    .foregroundColor(col)
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity)

                            if idx < 2 {
                                Rectangle()
                                    .fill(CyberTheme.pearl.opacity(0.45))
                                    .frame(height: 1)
                                    .frame(maxWidth: 16)
                                    .offset(y: -7)
                            }
                        }
                    }
                    .padding(.vertical, 8)
                    .padding(.horizontal, 6)
                    .background(CyberTheme.voidBg.opacity(0.58))
                    .overlay(Rectangle().stroke(CyberTheme.celadon.opacity(0.24), lineWidth: 0.75))

                    Text(note.summary)
                        .font(.system(size: 11, weight: .regular))
                        .foregroundColor(CyberTheme.ink.opacity(0.94))
                        .fixedSize(horizontal: false, vertical: true)
                        .lineSpacing(2.2)

                    Rectangle().fill(CyberTheme.copperDim).frame(height: 0.75)

                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(note.bullets.enumerated()), id: \.offset) { idx, line in
                            HStack(alignment: .top, spacing: 6) {
                                DiamondShape()
                                    .fill(idx == 0 ? CyberTheme.mint : CyberTheme.copper)
                                    .frame(width: 5, height: 5)
                                    .padding(.top, 4)
                                Text(line)
                                    .font(.system(size: 9.5, design: .monospaced))
                                    .foregroundColor(idx == 0 ? CyberTheme.mint : CyberTheme.inkDim)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }

                    Spacer(minLength: 4)

                    Text("VK-C830  →  VRD-MC3  →  A19 PRO")
                        .font(.system(size: 8, design: .monospaced))
                        .foregroundColor(CyberTheme.celadon.opacity(0.42))
                }
                .padding(10)
            }
        }
    }
}

// ============================================================================
// OLD-SCHOOL CORNER-STRETCHING CRT STATIC TAB REVEAL
// Until streaming begins (revealProgress == 0), renders NOTHING — zero empty
// box, zero brackets, pure botanical conservatory! When triggered, stretches
// outward from the top-left corner with classic 2002 OS wireframe zoom echoes
// filled with animated broadcast CRT static snow, then locks into live Saticon!
// ============================================================================
struct CRTStaticCornerRevealView<Content: View>: View {
    let revealProgress: CGFloat
    let hasVideoSignal: Bool
    let isTallyActive: Bool
    @ViewBuilder let content: () -> Content

    private static func cornerScale(_ p: CGFloat) -> (sx: CGFloat, sy: CGFloat) {
        let clamped = min(max(p, 0), 1)
        let ux = min(max(clamped / 0.44, 0), 1)
        let sx = 0.025 + 0.975 * (1.0 - pow(1.0 - ux, 3.2))
        let uy = min(max((clamped - 0.08) / 0.48, 0), 1)
        let sy = 0.025 + 0.975 * (1.0 - pow(1.0 - uy, 2.8))
        return (sx, sy)
    }

    var body: some View {
        let p = min(max(revealProgress, 0), 1)
        if p <= 0.002 {
            // Completely absent until streaming starts — ZERO empty box or screen!
            Color.clear
                .allowsHitTesting(false)
        } else {
            let (sx, sy) = Self.cornerScale(p)
            let lockU = min(max((p - 0.46) / 0.52, 0), 1)
            let staticMix: Double = hasVideoSignal ? pow(1.0 - Double(lockU), 1.55) : 1.0
            let needsAnimation = (p < 0.998) || !hasVideoSignal

            GeometryReader { geo in
                let w = geo.size.width
                let h = geo.size.height
                let curW = max(4, w * sx)
                let curH = max(4, h * sy)

                ZStack(alignment: .topLeading) {
                    // Retro 1998-2002 OS zoom-rect wireframe echo trails shooting out of top-left corner!
                    if p < 0.58 {
                        ForEach(1...2, id: \.self) { echo in
                            let er = max(0.005, p - CGFloat(echo) * 0.075)
                            let es = Self.cornerScale(er)
                            let fade = Double(1.0 - p / 0.58) * (echo == 1 ? 0.72 : 0.38)
                            Rectangle()
                                .stroke(echo == 1 ? CyberTheme.celadon.opacity(fade) : CyberTheme.copper.opacity(fade), lineWidth: 1.2)
                                .frame(width: max(4, w * es.sx), height: max(4, h * es.sy))
                                .allowsHitTesting(false)
                        }
                    }

                    // Expanding 4:3 CRT Window anchored to top-left corner!
                    ZStack {
                        if hasVideoSignal {
                            content()
                                .opacity(p < 0.42 ? 0.0 : Double(min(1.0, (p - 0.36) / 0.42)))
                        } else {
                            Color(red: 0.02, green: 0.04, blue: 0.04)
                        }

                        // Animated Analog Broadcast CRT Static Snow + Tracking Lock Scan-Band
                        if needsAnimation && staticMix > 0.008 {
                            CRTStaticNoiseOverlay(
                                intensity: staticMix,
                                lockProgress: hasVideoSignal ? Double(lockU) : -1.0,
                                showWaitingTag: !hasVideoSignal && p > 0.72
                            )
                            .allowsHitTesting(false)
                        }
                    }
                    .frame(width: curW, height: curH)
                    .background(Color.black)
                    .clipped()
                    .overlay(
                        Rectangle()
                            .stroke(
                                p < 0.65
                                    ? CyberTheme.celadon.opacity(0.85)
                                    : (isTallyActive ? CyberTheme.tally.opacity(0.65) : CyberTheme.copper.opacity(0.45)),
                                lineWidth: p < 0.65 ? 1.5 : 0.9
                            )
                    )
                    .overlay(
                        ViewfinderBracketsOverlay(isTallyActive: isTallyActive)
                            .opacity(Double(min(1.0, max(0.0, (p - 0.32) / 0.38))))
                    )
                }
            }
        }
    }
}

/// Fast 30fps procedural CRT broadcast static snow + analog horizontal sync tracking bar!
private struct CRTStaticNoiseOverlay: View {
    let intensity: Double
    let lockProgress: Double   // 0..1 sweeps tracking bar down; -1 = pure standby static
    let showWaitingTag: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
            let tick = UInt64(timeline.date.timeIntervalSinceReferenceDate * 30.0)
            let t = timeline.date.timeIntervalSinceReferenceDate

            ZStack(alignment: .bottomLeading) {
                Canvas { ctx, size in
                    let w = size.width
                    let h = size.height
                    guard w > 2, h > 2 else { return }

                    // Deep CRT phosphor base
                    ctx.fill(
                        Path(CGRect(origin: .zero, size: size)),
                        with: .color(Color(red: 0.04, green: 0.07, blue: 0.07).opacity(intensity * 0.96))
                    )

                    // Deterministic fast xorshift64 per frame for crisp analog snow blocks & horizontal RF streaks!
                    var rng: UInt64 = (tick &* 6364136223846793005) ^ 0x5A71C083_1983BEEF
                    func nextRand() -> Double {
                        rng ^= rng << 13
                        rng ^= rng >> 7
                        rng ^= rng << 17
                        return Double(rng & 0xFFFF) / 65535.0
                    }

                    // 1. Horizontal broadcast static raster bands (fast & ultra-authentic!)
                    let rows = min(72, max(16, Int(h / 4.0)))
                    let rowH = h / CGFloat(rows)
                    for r in 0..<rows {
                        let y = CGFloat(r) * rowH
                        let rf = nextRand()
                        let roll = 0.78 + 0.22 * sin(Double(r) * 0.14 - t * 8.5)
                        let bandBright = (0.12 + rf * 0.42) * roll * intensity
                        ctx.fill(
                            Path(CGRect(x: 0, y: y, width: w, height: max(1.0, rowH * 0.72))),
                            with: .color(Color(red: 0.76, green: 0.95, blue: 0.89).opacity(bandBright * 0.58))
                        )

                        // 4 crisp phosphor snow dashes per scanline
                        for _ in 0..<4 {
                            let sx = CGFloat(nextRand()) * w
                            let sw = CGFloat(3.0 + nextRand() * 18.0)
                            let sb = nextRand()
                            let col = sb > 0.35
                                ? Color(red: 0.88, green: 0.99, blue: 0.95).opacity(sb * intensity * 0.82)
                                : Color.black.opacity((1.0 - sb) * intensity * 0.75)
                            ctx.fill(Path(CGRect(x: sx, y: y, width: sw, height: max(1.2, rowH * 0.65))), with: .color(col))
                        }
                    }

                    // 2. Sweeping horizontal analog tracking-lock scan band during static -> live transition!
                    if lockProgress > 0.01 && lockProgress < 0.98 {
                        let bandY = CGFloat(lockProgress) * h
                        let bandH = max(14.0, h * 0.08)
                        let bandFade = (1.0 - lockProgress * 0.55)
                        ctx.fill(
                            Path(CGRect(x: 0, y: bandY - bandH * 0.5, width: w, height: bandH)),
                            with: .linearGradient(
                                Gradient(colors: [
                                    .clear,
                                    CyberTheme.celadon.opacity(0.62 * bandFade),
                                    Color.white.opacity(0.75 * bandFade),
                                    CyberTheme.celadon.opacity(0.42 * bandFade),
                                    .clear
                                ]),
                                startPoint: CGPoint(x: 0, y: bandY - bandH * 0.5),
                                endPoint: CGPoint(x: 0, y: bandY + bandH * 0.5)
                            )
                        )
                    }
                }

                // Tiled optical film grain shimmer on top of static for true 1983 snow texture
                Image(uiImage: OpticalGrainCache.tileImage)
                    .resizable(resizingMode: .tile)
                    .opacity(intensity * 0.42)
                    .blendMode(.overlay)

                if showWaitingTag {
                    HStack(spacing: 5) {
                        DiamondShape().fill(CyberTheme.copperGlow).frame(width: 5, height: 5)
                        Text("TUNING // WAITING FOR SATICON SIGNAL")
                            .font(.system(size: 8.5, weight: .heavy, design: .monospaced))
                            .foregroundColor(CyberTheme.pearl.opacity(0.88))
                    }
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(CyberTheme.voidBg.opacity(0.72))
                    .overlay(Rectangle().stroke(CyberTheme.copperDim, lineWidth: 0.75))
                    .padding(10)
                }
            }
        }
    }
}
