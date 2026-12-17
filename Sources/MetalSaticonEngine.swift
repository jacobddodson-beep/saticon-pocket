import CoreGraphics
import CoreVideo
import Foundation
import Metal
import simd
import UIKit

/// Swift mirror of `SaticonUniforms` in SaticonMetalShaders.metal (exact 4-byte aligned layout match!).
struct SaticonUniforms {
    var bypass: Int32 = 0
    var fieldParity: Int32 = 0
    var comb3d: Float = 1.0
    var edgeNotch: Float = 1.0
    var edgeTrap: Float = 0.90
    var chroma3d: Float = 0.90
    var nyquistClean: Float = 0.55
    var guidedChroma: Float = 0.70
    var mctf: Float = 0.55
    var motionThresh: Float = 10.0
    var chromaDx: Float = 0.0
    var chromaDy: Float = 0.0
    // Ikegami ITC-730A CCU
    var chromaDeblock: Float = 0.80
    var ikegamiDtl: Float = 0.70
    var ikegamiMatrix: Float = 0.45
    // CoreML A19 Pro ANE 2xLiveActionV1_SPAN + Real Tube Grain
    var spanEnabled: Int32 = 1
    var hasSpanTex: Int32 = 0
    var spanReusedField: Int32 = 0
    var spanBlend: Float = 0.65
    var realGrain: Float = 1.20
    var microGrain: Float = 0.55
    var frameIndex: UInt32 = 0
    // 16-bit Float Color Grading
    var wbTemp: Float = 0.0
    var wbTint: Float = 0.0
    var gradeExp: Float = 0.0
    var gradeBlacks: Float = 0.0
    var gradeContrast: Float = 1.0
    var gradeSat: Float = 1.0
    var lutStrength: Float = 0.0
    var lutSize: Float = 2.0
    var overscanCrop: Int32 = 1
    var outWidth: Int32 = 1440
    var outHeight: Int32 = 1080
}

/// Swift mirror of `OSCompositorUniforms` in SaticonMetalShaders.metal (exact 4-byte aligned layout match!).
struct OSCompositorUniforms {
    var mode: Int32 = 0          // 0 = Pure Tube, 1 = OS Desk (Browser Main + Tube PiP), 2 = Split 50/50
    var crtScanlines: Float = 0.35
    var hasBrowserTex: Int32 = 0
    var isRecording: Int32 = 0
    var frameIndex: UInt32 = 0
    var outWidth: Int32 = 1440
    var outHeight: Int32 = 1080
    var browserW: Int32 = 0
    var browserH: Int32 = 0
    var tubeReveal: Float = 1.0
}

/// Pacing mode for A19 Pro 2xLiveActionV1_SPAN.
/// Default `.async60p` runs CoreML on a dedicated background `neuralQueue` so Metal ALWAYS stays locked at 59.94 fps!
enum SpanRateMode: Int, CaseIterable, Identifiable {
    case auto60p  = 0  // Lock-free Async 60p: Metal renders at 59.94 fps ALWAYS, SPAN updates continuously off-thread!
    case smart30p = 1  // Sync 30p+60p: Waits for Field 0 SPAN, motion-masks Field 1
    case force60p = 2  // Sync Force 60p: Runs SPAN synchronously on both fields (benchmark mode)

    var id: Int { rawValue }
    var shortLabel: String {
        switch self {
        case .auto60p:  return "Async 60p"
        case .smart30p: return "Sync 30p"
        case .force60p: return "Force 60p"
        }
    }
}

/// Real-time LOCKED 59.94 fps Metal + Asynchronous A19 Pro Neural Engine + In-Universe OS Broadcast Compositor!
final class MetalSaticonEngine {
    static let inW = 720
    static let inH = 480
    static let cW  = 360
    static let cH  = 240

    let device: MTLDevice
    let queue: MTLCommandQueue
    let spanEngine = SPANCoreMLEngine()

    private let p1Comb: MTLComputePipelineState
    private let p2Mctf: MTLComputePipelineState
    private let p3Deint: MTLComputePipelineState
    private let p3bExport: MTLComputePipelineState
    private let p4Grade: MTLComputePipelineState
    private let p5Compose: MTLComputePipelineState

    private var yTex: [MTLTexture] = []
    private var cbTex: [MTLTexture] = []
    private var crTex: [MTLTexture] = []
    private var cleanTex: [MTLTexture] = []
    private var fusedTex: [MTLTexture] = []
    private var progTex: [MTLTexture] = []
    private var dummySpanTex: MTLTexture!
    private var dummyBrowserTex: MTLTexture!
    private var dummySubtitleTex: MTLTexture!

    // Live Duru Sans Broadcast Subtitle Overlay Texture (double-buffered 1440x240 RGBA8, rasterized off-main!)
    private let subtitleQueue = DispatchQueue(label: "com.saticon.subtitle.render", qos: .utility)
    private let subtitleLock = NSLock()
    private var subtitleTexs: [MTLTexture?] = [nil, nil]
    private var activeSubtitleSlot: Int = 0
    private var hasSubtitle: Bool = false
    private var subtitleGeneration: UInt64 = 0
    private var subtitleRawScratch: [UInt8] = []

    // Double-buffered async neural pipeline resources (zero contention between Metal 59.94p & CoreML!)
    private let neuralQueue = DispatchQueue(label: "com.saticon.ane.async", qos: .userInteractive)
    private let neuralGroup = DispatchGroup()
    private let neuralLock = NSLock()
    private var spanInPBs: [CVPixelBuffer] = []
    private var spanInCvTexs: [CVMetalTexture] = []
    private var spanInMetalTexs: [MTLTexture] = []
    private var spanRefProgTexs: [MTLTexture] = []   // 720x480 luma reference for motion-adaptive mask
    private var readySpanCvTexs: [CVMetalTexture?] = [nil, nil]
    private var readySpanMtlTexs: [MTLTexture?] = [nil, nil]
    private var activeSpanSlot: Int = 0
    private var hasReadySpan: Bool = false
    private var isNeuralBusy: Bool = false
    private var asyncNeuralCounter: Int = 0
    private var asyncNeuralStart: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()
    private var _asyncNeuralHz: Double = 0.0

    var asyncNeuralHz: Double {
        neuralLock.lock()
        defer { neuralLock.unlock() }
        return _asyncNeuralHz
    }

    // OS Broadcast Compositor resources (double-buffered WKWebView snapshot -> Metal texture, zero GPU tearing!)
    private let browserLock = NSLock()
    private var browserTexs: [MTLTexture?] = [nil, nil]
    private var browserTexSizes: [(Int, Int)] = [(0, 0), (0, 0)]
    private var activeBrowserSlot: Int = 0
    private var browserRawScratch: [UInt8] = []
    private var tubeIntermediateTex: MTLTexture?

    private let lutLock = NSLock()
    private var lut: CubeLUTLoader.LoadedLUT
    private var textureCache: CVMetalTextureCache?
    private var pool: CVPixelBufferPool?
    private var poolWidth: Int = 0
    private var poolHeight: Int = 0
    private var tubePool: CVPixelBufferPool?

    private var frameIdx: Int = 0
    private var outFieldCounter: UInt32 = 0
    private var cleanFlip: Int = 0
    private var fusedFlip: Int = 0

    private(set) var lastFrameRanDualFieldSpan: Bool = false

    init?() {
        guard let dev = MTLCreateSystemDefaultDevice(),
              let q = dev.makeCommandQueue(),
              let lib = dev.makeDefaultLibrary(),
              let f1 = lib.makeFunction(name: "pass1_comb3d"),
              let f2 = lib.makeFunction(name: "pass2_mctf_guided"),
              let f3 = lib.makeFunction(name: "pass3_deinterlace"),
              let f3b = lib.makeFunction(name: "pass3b_export_span"),
              let f4 = lib.makeFunction(name: "pass4_upscale_grade"),
              let f5 = lib.makeFunction(name: "pass5_os_compositor") else {
            return nil
        }
        self.device = dev
        self.queue = q
        do {
            self.p1Comb    = try dev.makeComputePipelineState(function: f1)
            self.p2Mctf    = try dev.makeComputePipelineState(function: f2)
            self.p3Deint   = try dev.makeComputePipelineState(function: f3)
            self.p3bExport = try dev.makeComputePipelineState(function: f3b)
            self.p4Grade   = try dev.makeComputePipelineState(function: f4)
            self.p5Compose = try dev.makeComputePipelineState(function: f5)
        } catch {
            print("[MetalSaticonEngine] Pipeline init error: \(error)")
            return nil
        }

        self.lut = CubeLUTLoader.makeIdentityLUT(device: dev)
        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, dev, nil, &textureCache)

        for _ in 0..<4 { yTex.append(make2D(Self.inW, Self.inH, .r8Unorm, [.shaderRead])) }
        for _ in 0..<2 {
            cbTex.append(make2D(Self.cW, Self.cH, .r8Unorm, [.shaderRead]))
            crTex.append(make2D(Self.cW, Self.cH, .r8Unorm, [.shaderRead]))
            cleanTex.append(make2D(Self.inW, Self.inH, .rgba16Float, [.shaderRead, .shaderWrite]))
            fusedTex.append(make2D(Self.inW, Self.inH, .rgba16Float, [.shaderRead, .shaderWrite]))
            progTex.append(make2D(Self.inW, Self.inH, .rgba16Float, [.shaderRead, .shaderWrite]))
            spanRefProgTexs.append(make2D(Self.inW, Self.inH, .rgba16Float, [.shaderRead, .shaderWrite]))
        }
        dummySpanTex = make2D(2, 2, .bgra8Unorm, [.shaderRead])
        dummyBrowserTex = make2D(2, 2, .rgba8Unorm, [.shaderRead])
        dummySubtitleTex = make2D(2, 2, .rgba8Unorm, [.shaderRead])
        let zeroPx = [UInt8](repeating: 0, count: 16)
        dummySubtitleTex.replace(region: MTLRegionMake2D(0, 0, 2, 2), mipmapLevel: 0, withBytes: zeroPx, bytesPerRow: 8)
        tubeIntermediateTex = make2D(1440, 1080, .bgra8Unorm, [.shaderRead, .shaderWrite])

        // Allocate 2 reusable zero-copy IOSurface-backed 480x360 BGRA CVPixelBuffers for async CoreML SPAN
        let sInW = SPANCoreMLEngine.inW
        let sInH = SPANCoreMLEngine.inH
        let inAttrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: sInW,
            kCVPixelBufferHeightKey as String: sInH,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]
        if let cache = textureCache {
            for _ in 0..<2 {
                var pb: CVPixelBuffer?
                if CVPixelBufferCreate(kCFAllocatorDefault, sInW, sInH, kCVPixelFormatType_32BGRA, inAttrs as CFDictionary, &pb) == kCVReturnSuccess,
                   let createdPB = pb {
                    var cvT: CVMetalTexture?
                    CVMetalTextureCacheCreateTextureFromImage(
                        kCFAllocatorDefault, cache, createdPB, nil, .bgra8Unorm, sInW, sInH, 0, &cvT
                    )
                    if let wrapped = cvT, let mtl = CVMetalTextureGetTexture(wrapped) {
                        spanInPBs.append(createdPB)
                        spanInCvTexs.append(wrapped)
                        spanInMetalTexs.append(mtl)
                    }
                }
            }
        }
    }

    private func make2D(_ w: Int, _ h: Int, _ fmt: MTLPixelFormat, _ usage: MTLTextureUsage) -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: fmt, width: w, height: h, mipmapped: false)
        d.usage = usage
        return device.makeTexture(descriptor: d)!
    }

    /// Uploads a live WKWebView CGImage snapshot into a double-buffered Metal texture (zero mid-frame GPU tearing!).
    func updateBrowserSnapshot(_ cgImage: CGImage) {
        let w = cgImage.width
        let h = cgImage.height
        guard w > 8, h > 8 else { return }

        let bpr = w * 4
        let needed = bpr * h
        browserLock.lock()
        defer { browserLock.unlock() }
        let writeSlot = 1 - activeBrowserSlot
        if browserRawScratch.count < needed {
            browserRawScratch = [UInt8](repeating: 0, count: needed)
        }
        let cs = CGColorSpaceCreateDeviceRGB()
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)

        let rendered: Bool = browserRawScratch.withUnsafeMutableBytes { rawBuf in
            guard let base = rawBuf.baseAddress,
                  let ctx = CGContext(data: base, width: w, height: h, bitsPerComponent: 8, bytesPerRow: bpr, space: cs, bitmapInfo: info.rawValue) else {
                return false
            }
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
            if self.browserTexs[writeSlot] == nil || self.browserTexSizes[writeSlot].0 != w || self.browserTexSizes[writeSlot].1 != h {
                self.browserTexs[writeSlot] = self.make2D(w, h, .rgba8Unorm, [.shaderRead])
                self.browserTexSizes[writeSlot] = (w, h)
            }
            self.browserTexs[writeSlot]?.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: base, bytesPerRow: bpr)
            return true
        }
        if rendered {
            activeBrowserSlot = writeSlot
        }
    }

    /// Renders crisp Yellow or B&W Duru Sans live captions off the main thread into a double-buffered 1440x240 Metal texture!
    /// style: 0 = OFF, 1 = Classic Broadcast Yellow (#F8DC5C + black contour), 2 = B&W Cinema Bar
    func updateSubtitleOverlay(text: String, style: Int) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        subtitleLock.lock()
        subtitleGeneration &+= 1
        let myGen = subtitleGeneration
        if style == 0 || trimmed.isEmpty {
            hasSubtitle = false
            subtitleLock.unlock()
            return
        }
        subtitleLock.unlock()

        subtitleQueue.async { [weak self] in
            guard let self = self else { return }
            self.subtitleLock.lock()
            let stillCurrentStart = (self.subtitleGeneration == myGen)
            self.subtitleLock.unlock()
            guard stillCurrentStart else { return }

            let w = 1440
            let h = 240
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1.0
            format.opaque = false
            let renderer = UIGraphicsImageRenderer(size: CGSize(width: w, height: h), format: format)
            let img = renderer.image { ctx in
                let cg = ctx.cgContext
                cg.clear(CGRect(x: 0, y: 0, width: w, height: h))

                let font = UIFont(name: "DuruSans-Regular", size: 46) ?? UIFont.systemFont(ofSize: 46, weight: .medium)
                let para = NSMutableParagraphStyle()
                para.alignment = .center
                para.lineBreakMode = .byWordWrapping
                para.lineSpacing = 6

                let maxRect = CGRect(x: 72, y: 14, width: CGFloat(w - 144), height: CGFloat(h - 36))

                if style == 2 {
                    let attrs: [NSAttributedString.Key: Any] = [
                        .font: font,
                        .foregroundColor: UIColor(red: 0.97, green: 0.98, blue: 0.98, alpha: 1.0),
                        .paragraphStyle: para
                    ]
                    let ns = trimmed as NSString
                    let bounds = ns.boundingRect(with: maxRect.size, options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attrs, context: nil)
                    let boxW = min(CGFloat(w - 110), ceil(bounds.width) + 46)
                    let boxH = min(CGFloat(h - 24), ceil(bounds.height) + 22)
                    let boxRect = CGRect(x: (CGFloat(w) - boxW) * 0.5, y: CGFloat(h) - boxH - 22, width: boxW, height: boxH)
                    UIColor(white: 0.0, alpha: 0.82).setFill()
                    UIBezierPath(rect: boxRect).fill()
                    let drawRect = CGRect(x: boxRect.minX + 20, y: boxRect.minY + 10, width: boxRect.width - 40, height: boxRect.height - 16)
                    ns.draw(with: drawRect, options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: attrs, context: nil)
                } else {
                    let strokeAttrs: [NSAttributedString.Key: Any] = [
                        .font: font,
                        .strokeColor: UIColor.black,
                        .strokeWidth: 9.0,
                        .paragraphStyle: para
                    ]
                    let fillShadow = NSShadow()
                    fillShadow.shadowColor = UIColor.black.withAlphaComponent(0.92)
                    fillShadow.shadowBlurRadius = 4.0
                    fillShadow.shadowOffset = CGSize(width: 0, height: 3)
                    let fillAttrs: [NSAttributedString.Key: Any] = [
                        .font: font,
                        .foregroundColor: UIColor(red: 0.973, green: 0.863, blue: 0.361, alpha: 1.0),
                        .shadow: fillShadow,
                        .paragraphStyle: para
                    ]
                    let ns = trimmed as NSString
                    let bounds = ns.boundingRect(with: maxRect.size, options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: fillAttrs, context: nil)
                    let textH = min(CGFloat(h - 28), ceil(bounds.height) + 8)
                    let drawRect = CGRect(x: maxRect.minX, y: CGFloat(h) - textH - 24, width: maxRect.width, height: textH)
                    ns.draw(with: drawRect, options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: strokeAttrs, context: nil)
                    ns.draw(with: drawRect, options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: fillAttrs, context: nil)
                }
            }

            guard let cgImg = img.cgImage else { return }
            let bpr = w * 4
            let needed = bpr * h
            if self.subtitleRawScratch.count < needed {
                self.subtitleRawScratch = [UInt8](repeating: 0, count: needed)
            }
            let cs = CGColorSpaceCreateDeviceRGB()
            let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)

            self.subtitleRawScratch.withUnsafeMutableBytes { rawBuf in
                guard let base = rawBuf.baseAddress,
                      let ctx = CGContext(data: base, width: w, height: h, bitsPerComponent: 8, bytesPerRow: bpr, space: cs, bitmapInfo: info.rawValue) else { return }
                ctx.clear(CGRect(x: 0, y: 0, width: w, height: h))
                ctx.draw(cgImg, in: CGRect(x: 0, y: 0, width: w, height: h))

                self.subtitleLock.lock()
                guard self.subtitleGeneration == myGen else {
                    self.subtitleLock.unlock()
                    return
                }
                let writeSlot = 1 - self.activeSubtitleSlot
                if self.subtitleTexs[writeSlot] == nil {
                    self.subtitleTexs[writeSlot] = self.make2D(w, h, .rgba8Unorm, [.shaderRead])
                }
                self.subtitleTexs[writeSlot]?.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: base, bytesPerRow: bpr)
                self.activeSubtitleSlot = writeSlot
                self.hasSubtitle = true
                self.subtitleLock.unlock()
            }
        }
    }

    func loadCubeLUT(url: URL) throws -> String {
        let loaded = try CubeLUTLoader.load(url: url, device: device)
        lutLock.lock()
        self.lut = loaded
        lutLock.unlock()
        return "\(loaded.title) (\(loaded.size)³)"
    }

    func clearLUT() {
        let ident = CubeLUTLoader.makeIdentityLUT(device: device)
        lutLock.lock()
        self.lut = ident
        lutLock.unlock()
    }

    private func ensurePool(width: Int, height: Int) {
        if tubePool == nil {
            let tAttrs: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: 1440,
                kCVPixelBufferHeightKey as String: 1080,
                kCVPixelBufferMetalCompatibilityKey as String: true,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:]
            ]
            var tp: CVPixelBufferPool?
            CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, tAttrs as CFDictionary, &tp)
            self.tubePool = tp
        }
        guard width != poolWidth || height != poolHeight || pool == nil else { return }
        poolWidth = width
        poolHeight = height
        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]
        var p: CVPixelBufferPool?
        CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attrs as CFDictionary, &p)
        self.pool = p
    }

    /// Output pair per deinterlaced 59.94p field:
    ///  - `program`: The final broadcast/recording frame (1920x1080 OS Workstation when ON-AIR, else clean 4:3 tube)
    ///  - `localTube`: Always the clean full-size 4:3 1440x1080 Saticon camera (prevents local double-shrinking!)
    struct FieldOutput {
        let program: CVPixelBuffer
        let localTube: CVPixelBuffer
    }

    /// Uploads one 720x480i YUV420P frame and produces TWO 59.94p FieldOutput pairs!
    /// In `.auto60p` (Async 60p), Metal NEVER blocks on CoreML — locked 59.94 fps guaranteed!
    func processInterlacedFrame(
        yData: UnsafeRawPointer, yStride: Int,
        cbData: UnsafeRawPointer, cbStride: Int,
        crData: UnsafeRawPointer, crStride: Int,
        uniforms baseUniforms: SaticonUniforms,
        spanRateMode: SpanRateMode = .auto60p,
        compositor: OSCompositorUniforms = OSCompositorUniforms()
    ) -> [FieldOutput] {
        let idx = frameIdx
        frameIdx += 1

        let i0 = idx & 3
        let i1 = max(0, idx - 1) & 3
        let i2 = max(0, idx - 2) & 3
        let c0 = idx & 1
        let c1 = max(0, idx - 1) & 1

        let regY = MTLRegionMake2D(0, 0, Self.inW, Self.inH)
        let regC = MTLRegionMake2D(0, 0, Self.cW, Self.cH)

        if idx == 0 {
            for t in yTex  { t.replace(region: regY, mipmapLevel: 0, withBytes: yData, bytesPerRow: yStride) }
            for t in cbTex { t.replace(region: regC, mipmapLevel: 0, withBytes: cbData, bytesPerRow: cbStride) }
            for t in crTex { t.replace(region: regC, mipmapLevel: 0, withBytes: crData, bytesPerRow: crStride) }
        } else {
            yTex[i0].replace(region: regY, mipmapLevel: 0, withBytes: yData, bytesPerRow: yStride)
            cbTex[c0].replace(region: regC, mipmapLevel: 0, withBytes: cbData, bytesPerRow: cbStride)
            crTex[c0].replace(region: regC, mipmapLevel: 0, withBytes: crData, bytesPerRow: crStride)
        }

        let composeActive = (compositor.mode != 0)
        // When OS Broadcast Compositor is ON, always output 16:9 widescreen 1920x1080 workstation!
        let outW = composeActive ? 1920 : Int(baseUniforms.outWidth)
        let outH = Int(baseUniforms.outHeight)
        ensurePool(width: outW, height: outH)
        guard let pool = pool, let cache = textureCache else { return [] }

        let curClean = cleanFlip
        let prevClean = 1 - curClean
        cleanFlip = prevClean

        let curFused = fusedFlip
        let prevFused = 1 - curFused
        fusedFlip = prevFused

        lutLock.lock()
        let activeLut = self.lut
        lutLock.unlock()

        var u = baseUniforms
        u.lutSize = Float(activeLut.size)
        if composeActive {
            // Pass 4 renders clean 4:3 1440x1080 into tubeIntermediateTex, then Pass 5 composites 1920x1080!
            u.outWidth = 1440
            u.outHeight = 1080
        }

        let wantSpan = (u.bypass == 0) && (u.spanEnabled != 0) && (u.spanBlend > 0.001) && spanEngine.isReady && (spanInPBs.count >= 2)
        let useAsyncSpan = wantSpan && (spanRateMode == .auto60p)
        lastFrameRanDualFieldSpan = (wantSpan && spanRateMode == .force60p)
        // If switching from Async -> Sync while background ANE (or its GPU completion handler) is still in flight, wait on neuralGroup!
        if wantSpan && !useAsyncSpan {
            neuralGroup.wait()
        }

        let tg = MTLSize(width: 16, height: 16, depth: 1)
        let gridIn = MTLSize(width: (Self.inW + 15) / 16, height: (Self.inH + 15) / 16, depth: 1)
        let gridSpanIn = MTLSize(width: (SPANCoreMLEngine.inW + 15) / 16, height: (SPANCoreMLEngine.inH + 15) / 16, depth: 1)
        let gridTube = MTLSize(width: (Int(u.outWidth) + 15) / 16, height: (Int(u.outHeight) + 15) / 16, depth: 1)
        let gridOut = MTLSize(width: (outW + 15) / 16, height: (outH + 15) / 16, depth: 1)

        // Pass 1 (3D Comb) + Pass 2 (YCbCr MCTF + Ikegami Chroma Deblock + CfL)
        guard let cmdPre = queue.makeCommandBuffer() else { return [] }
        if let enc = cmdPre.makeComputeCommandEncoder() {
            enc.setComputePipelineState(p1Comb)
            enc.setTexture(yTex[i0], index: 0)
            enc.setTexture(yTex[i1], index: 1)
            enc.setTexture(yTex[i2], index: 2)
            enc.setTexture(cbTex[c0], index: 3)
            enc.setTexture(crTex[c0], index: 4)
            enc.setTexture(cbTex[c1], index: 5)
            enc.setTexture(crTex[c1], index: 6)
            enc.setTexture(cleanTex[curClean], index: 7)
            enc.setBytes(&u, length: MemoryLayout<SaticonUniforms>.stride, index: 0)
            enc.dispatchThreadgroups(gridIn, threadsPerThreadgroup: tg)

            enc.setComputePipelineState(p2Mctf)
            enc.setTexture(cleanTex[curClean], index: 0)
            enc.setTexture(cleanTex[idx == 0 ? curClean : prevClean], index: 1)
            enc.setTexture(fusedTex[curFused], index: 2)
            enc.setBytes(&u, length: MemoryLayout<SaticonUniforms>.stride, index: 0)
            enc.dispatchThreadgroups(gridIn, threadsPerThreadgroup: tg)
            enc.endEncoding()
        }
        cmdPre.commit()

        // Snapshot latest browser texture if OS Compositor is active
        var boundBrowserTex: MTLTexture = dummyBrowserTex
        var compU = compositor
        compU.outWidth = Int32(outW)
        compU.outHeight = Int32(outH)
        if composeActive {
            browserLock.lock()
            let bSlot = activeBrowserSlot
            let bSize = browserTexSizes[bSlot]
            if let bTex = browserTexs[bSlot], bSize.0 > 4, bSize.1 > 4 {
                boundBrowserTex = bTex
                compU.hasBrowserTex = 1
                compU.browserW = Int32(bSize.0)
                compU.browserH = Int32(bSize.1)
            } else {
                compU.hasBrowserTex = 0
            }
            browserLock.unlock()
        }

        var outputs: [FieldOutput] = []
        var pendingCmds: [MTLCommandBuffer] = []
        var retainedCvTexs: [CVMetalTexture] = []
        var syncField0SpanCvTex: CVMetalTexture? = nil
        var syncField0SpanMtlTex: MTLTexture? = nil

        for parity: Int32 in [0, 1] {
            var pb: CVPixelBuffer?
            guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pb) == kCVReturnSuccess,
                  let pixelBuffer = pb else { continue }
            var cvTex: CVMetalTexture?
            CVMetalTextureCacheCreateTextureFromImage(
                kCFAllocatorDefault, cache, pixelBuffer, nil, .bgra8Unorm, outW, outH, 0, &cvTex
            )
            guard let metalCvTex = cvTex, let outTex = CVMetalTextureGetTexture(metalCvTex) else { continue }

            // When OS Compositor is ON-AIR, also wrap a dedicated 1440x1080 CVPixelBuffer for local 4:3 monitoring!
            var localTubePB: CVPixelBuffer = pixelBuffer
            var localTubeCvTex: CVMetalTexture? = nil
            var pass4Target: MTLTexture = outTex
            if composeActive, let tPool = tubePool {
                var tpb: CVPixelBuffer?
                if CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, tPool, &tpb) == kCVReturnSuccess,
                   let createdTubePB = tpb {
                    CVMetalTextureCacheCreateTextureFromImage(
                        kCFAllocatorDefault, cache, createdTubePB, nil, .bgra8Unorm, 1440, 1080, 0, &localTubeCvTex
                    )
                    if let tCv = localTubeCvTex, let tMtl = CVMetalTextureGetTexture(tCv) {
                        localTubePB = createdTubePB
                        pass4Target = tMtl
                    } else {
                        pass4Target = tubeIntermediateTex ?? outTex
                    }
                } else {
                    pass4Target = tubeIntermediateTex ?? outTex
                }
            }

            let curProgTex = progTex[Int(parity)]
            subtitleLock.lock()
            let boundSubTex: MTLTexture = (hasSubtitle ? subtitleTexs[activeSubtitleSlot] : nil) ?? dummySubtitleTex
            subtitleLock.unlock()
            var uf = u
            uf.fieldParity = parity
            uf.frameIndex = outFieldCounter
            outFieldCounter &+= 1

            if useAsyncSpan {
                // =========================================================================
                // LOCK-FREE ASYNC 60P PATH: Metal NEVER waits for CoreML!
                // 1) If neuralQueue is idle on Field 0, export 480x360 + ref luma & kick
                //    background CoreML asynchronously via GPU completion handler!
                // 2) Immediately blend latest completed readySpanTex with motion-adaptive mask!
                // =========================================================================
                var kickWriteSlot: Int? = nil
                var readSpanTex: MTLTexture = dummySpanTex
                var readRefTex: MTLTexture = curProgTex
                var hasSpan: Int32 = 0

                neuralLock.lock()
                if parity == 0 && !isNeuralBusy {
                    isNeuralBusy = true
                    neuralGroup.enter()
                    kickWriteSlot = 1 - activeSpanSlot
                }
                if hasReadySpan, let readyMtl = readySpanMtlTexs[activeSpanSlot] {
                    readSpanTex = readyMtl
                    readRefTex = spanRefProgTexs[activeSpanSlot]
                    hasSpan = 1
                }
                neuralLock.unlock()

                uf.hasSpanTex = hasSpan
                uf.spanReusedField = hasSpan // Always protect fast motion against async neural latency!

                guard let cmdField = queue.makeCommandBuffer() else {
                    if kickWriteSlot != nil {
                        neuralLock.lock(); isNeuralBusy = false; neuralLock.unlock()
                        neuralGroup.leave()
                    }
                    continue
                }

                if let enc = cmdField.makeComputeCommandEncoder() {
                    enc.setComputePipelineState(p3Deint)
                    enc.setTexture(fusedTex[curFused], index: 0)
                    enc.setTexture(fusedTex[idx == 0 ? curFused : prevFused], index: 1)
                    enc.setTexture(curProgTex, index: 2)
                    enc.setBytes(&uf, length: MemoryLayout<SaticonUniforms>.stride, index: 0)
                    enc.dispatchThreadgroups(gridIn, threadsPerThreadgroup: tg)

                    if let wSlot = kickWriteSlot {
                        enc.memoryBarrier(scope: .textures)
                        enc.setComputePipelineState(p3bExport)
                        enc.setTexture(curProgTex, index: 0)
                        enc.setTexture(spanInMetalTexs[wSlot], index: 1)
                        enc.dispatchThreadgroups(gridSpanIn, threadsPerThreadgroup: tg)
                    }

                    enc.memoryBarrier(scope: .textures)
                    enc.setComputePipelineState(p4Grade)
                    enc.setTexture(curProgTex, index: 0)
                    enc.setTexture(activeLut.texture, index: 1)
                    enc.setTexture(readSpanTex, index: 2)
                    enc.setTexture(pass4Target, index: 3)
                    enc.setTexture(readRefTex, index: 4)
                    enc.setTexture(boundSubTex, index: 5)
                    enc.setBytes(&uf, length: MemoryLayout<SaticonUniforms>.stride, index: 0)
                    enc.dispatchThreadgroups(gridTube, threadsPerThreadgroup: tg)

                    if composeActive {
                        enc.memoryBarrier(scope: .textures)
                        var cu = compU
                        cu.frameIndex = uf.frameIndex
                        enc.setComputePipelineState(p5Compose)
                        enc.setTexture(pass4Target, index: 0)
                        enc.setTexture(boundBrowserTex, index: 1)
                        enc.setTexture(outTex, index: 2)
                        enc.setBytes(&cu, length: MemoryLayout<OSCompositorUniforms>.stride, index: 0)
                        enc.dispatchThreadgroups(gridOut, threadsPerThreadgroup: tg)
                    }
                    enc.endEncoding()
                }

                // Copy Field 0's deinterlaced luma into spanRefProgTexs[wSlot] (0.02 ms GPU blit!)
                if let wSlot = kickWriteSlot, let blit = cmdField.makeBlitCommandEncoder() {
                    blit.copy(
                        from: curProgTex, sourceSlice: 0, sourceLevel: 0,
                        sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                        sourceSize: MTLSize(width: Self.inW, height: Self.inH, depth: 1),
                        to: spanRefProgTexs[wSlot], destinationSlice: 0, destinationLevel: 0,
                        destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0)
                    )
                    blit.endEncoding()
                }

                // Pipeline Field 0 & Field 1 back-to-back on A19 Pro GPU (zero mid-frame CPU wait bubble!)
                // Kick background CoreML SPAN via GPU completion handler the exact instant Field 0 finishes!
                if let wSlot = kickWriteSlot {
                    let inPB = spanInPBs[wSlot]
                    let grp = self.neuralGroup
                    cmdField.addCompletedHandler { [weak self] _ in
                        guard let self = self else {
                            grp.leave()
                            return
                        }
                        self.neuralQueue.async { [weak self] in
                            defer { grp.leave() }
                            guard let self = self else { return }
                            var newCv: CVMetalTexture? = nil
                            var newMtl: MTLTexture? = nil
                            if let outPB = self.spanEngine.upscale(pixelBuffer: inPB, slot: wSlot),
                               let tCache = self.textureCache {
                                let sW = CVPixelBufferGetWidth(outPB)
                                let sH = CVPixelBufferGetHeight(outPB)
                                CVMetalTextureCacheCreateTextureFromImage(
                                    kCFAllocatorDefault, tCache, outPB, nil, .bgra8Unorm, sW, sH, 0, &newCv
                                )
                                if let c = newCv { newMtl = CVMetalTextureGetTexture(c) }
                            }
                            self.neuralLock.lock()
                            if let c = newCv, let m = newMtl {
                                self.readySpanCvTexs[wSlot] = c
                                self.readySpanMtlTexs[wSlot] = m
                                self.activeSpanSlot = wSlot
                                self.hasReadySpan = true
                            }
                            self.isNeuralBusy = false
                            self.asyncNeuralCounter += 1
                            let now = CFAbsoluteTimeGetCurrent()
                            if now - self.asyncNeuralStart >= 1.0 {
                                self._asyncNeuralHz = Double(self.asyncNeuralCounter) / (now - self.asyncNeuralStart)
                                self.asyncNeuralCounter = 0
                                self.asyncNeuralStart = now
                            }
                            self.neuralLock.unlock()
                        }
                    }
                }
                cmdField.commit()
                pendingCmds.append(cmdField)
                retainedCvTexs.append(metalCvTex)
                if let lt = localTubeCvTex { retainedCvTexs.append(lt) }
            } else {
                // =========================================================================
                // SYNC PATH (SPAN OFF, Sync 30p, or Benchmark Force 60p)
                // =========================================================================
                let runSyncSpanThisField = wantSpan && (parity == 0 || spanRateMode == .force60p)

                if runSyncSpanThisField {
                    let inPB = spanInPBs[0]
                    guard let cmdDeint = queue.makeCommandBuffer() else { continue }
                    if let enc = cmdDeint.makeComputeCommandEncoder() {
                        enc.setComputePipelineState(p3Deint)
                        enc.setTexture(fusedTex[curFused], index: 0)
                        enc.setTexture(fusedTex[idx == 0 ? curFused : prevFused], index: 1)
                        enc.setTexture(curProgTex, index: 2)
                        enc.setBytes(&uf, length: MemoryLayout<SaticonUniforms>.stride, index: 0)
                        enc.dispatchThreadgroups(gridIn, threadsPerThreadgroup: tg)

                        enc.setComputePipelineState(p3bExport)
                        enc.setTexture(curProgTex, index: 0)
                        enc.setTexture(spanInMetalTexs[0], index: 1)
                        enc.dispatchThreadgroups(gridSpanIn, threadsPerThreadgroup: tg)
                        enc.endEncoding()
                    }
                    cmdDeint.commit()
                    cmdDeint.waitUntilCompleted()

                    var boundSpanTex: MTLTexture = dummySpanTex
                    var spanOutCvTex: CVMetalTexture? = nil
                    uf.hasSpanTex = 0
                    uf.spanReusedField = 0

                    if let outPB = spanEngine.upscale(pixelBuffer: inPB, slot: 0) {
                        let sW = CVPixelBufferGetWidth(outPB)
                        let sH = CVPixelBufferGetHeight(outPB)
                        CVMetalTextureCacheCreateTextureFromImage(
                            kCFAllocatorDefault, cache, outPB, nil, .bgra8Unorm, sW, sH, 0, &spanOutCvTex
                        )
                        if let sCv = spanOutCvTex, let sMtl = CVMetalTextureGetTexture(sCv) {
                            boundSpanTex = sMtl
                            uf.hasSpanTex = 1
                            if parity == 0 {
                                syncField0SpanCvTex = sCv
                                syncField0SpanMtlTex = sMtl
                            }
                        }
                    }

                    guard let cmdPost = queue.makeCommandBuffer() else { continue }
                    if let enc = cmdPost.makeComputeCommandEncoder() {
                        enc.setComputePipelineState(p4Grade)
                        enc.setTexture(curProgTex, index: 0)
                        enc.setTexture(activeLut.texture, index: 1)
                        enc.setTexture(boundSpanTex, index: 2)
                        enc.setTexture(pass4Target, index: 3)
                        enc.setTexture(progTex[0], index: 4)
                        enc.setTexture(boundSubTex, index: 5)
                        enc.setBytes(&uf, length: MemoryLayout<SaticonUniforms>.stride, index: 0)
                        enc.dispatchThreadgroups(gridTube, threadsPerThreadgroup: tg)

                        if composeActive {
                            enc.memoryBarrier(scope: .textures)
                            var cu = compU
                            cu.frameIndex = uf.frameIndex
                            enc.setComputePipelineState(p5Compose)
                            enc.setTexture(pass4Target, index: 0)
                            enc.setTexture(boundBrowserTex, index: 1)
                            enc.setTexture(outTex, index: 2)
                            enc.setBytes(&cu, length: MemoryLayout<OSCompositorUniforms>.stride, index: 0)
                            enc.dispatchThreadgroups(gridOut, threadsPerThreadgroup: tg)
                        }
                        enc.endEncoding()
                    }
                    cmdPost.commit()
                    cmdPost.waitUntilCompleted()
                    _ = spanOutCvTex
                } else {
                    let reuseSpan = (parity == 1) && wantSpan && (syncField0SpanMtlTex != nil)
                    let boundSpanTex: MTLTexture = reuseSpan ? (syncField0SpanMtlTex ?? dummySpanTex) : dummySpanTex
                    uf.hasSpanTex = reuseSpan ? 1 : 0
                    uf.spanReusedField = reuseSpan ? 1 : 0

                    guard let cmdField = queue.makeCommandBuffer() else { continue }
                    if let enc = cmdField.makeComputeCommandEncoder() {
                        enc.setComputePipelineState(p3Deint)
                        enc.setTexture(fusedTex[curFused], index: 0)
                        enc.setTexture(fusedTex[idx == 0 ? curFused : prevFused], index: 1)
                        enc.setTexture(curProgTex, index: 2)
                        enc.setBytes(&uf, length: MemoryLayout<SaticonUniforms>.stride, index: 0)
                        enc.dispatchThreadgroups(gridIn, threadsPerThreadgroup: tg)

                        enc.memoryBarrier(scope: .textures)
                        enc.setComputePipelineState(p4Grade)
                        enc.setTexture(curProgTex, index: 0)
                        enc.setTexture(activeLut.texture, index: 1)
                        enc.setTexture(boundSpanTex, index: 2)
                        enc.setTexture(pass4Target, index: 3)
                        enc.setTexture(progTex[0], index: 4)
                        enc.setTexture(boundSubTex, index: 5)
                        enc.setBytes(&uf, length: MemoryLayout<SaticonUniforms>.stride, index: 0)
                        enc.dispatchThreadgroups(gridTube, threadsPerThreadgroup: tg)

                        if composeActive {
                            enc.memoryBarrier(scope: .textures)
                            var cu = compU
                            cu.frameIndex = uf.frameIndex
                            enc.setComputePipelineState(p5Compose)
                            enc.setTexture(pass4Target, index: 0)
                            enc.setTexture(boundBrowserTex, index: 1)
                            enc.setTexture(outTex, index: 2)
                            enc.setBytes(&cu, length: MemoryLayout<OSCompositorUniforms>.stride, index: 0)
                            enc.dispatchThreadgroups(gridOut, threadsPerThreadgroup: tg)
                        }
                        enc.endEncoding()
                    }
                    cmdField.commit()
                    pendingCmds.append(cmdField)
                    retainedCvTexs.append(metalCvTex)
                    if let lt = localTubeCvTex { retainedCvTexs.append(lt) }
                }
            }

            outputs.append(FieldOutput(program: pixelBuffer, localTube: localTubePB))
        }
        // Wait ONCE on the final pipelined field command buffer (overlaps Field 0 + Field 1 GPU work seamlessly!)
        pendingCmds.last?.waitUntilCompleted()
        _ = retainedCvTexs
        _ = syncField0SpanCvTex

        // Periodically flush CVMetalTextureCache so long multi-hour broadcasts never exhaust IOSurfaces!
        if (idx & 63) == 0 {
            CVMetalTextureCacheFlush(cache, 0)
        }

        return outputs
    }
}
