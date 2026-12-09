import CoreVideo
import Foundation
import Metal
import simd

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

/// Pacing mode for Apple Neural Engine 2xLiveActionV1_SPAN on 59.94p deinterlaced video.
enum SpanRateMode: Int, CaseIterable, Identifiable {
    case auto60p  = 0  // Runs SPAN on both fields when ANE < 10 ms, else Smart 30p+60p motion-adaptive
    case smart30p = 1  // Runs SPAN once per interlaced frame + motion-adaptive 59.94p on Field 1 (coolest / locked 60p)
    case force60p = 2  // Always runs SPAN on both fields (every 16.68 ms)

    var id: Int { rawValue }
    var shortLabel: String {
        switch self {
        case .auto60p:  return "Auto 60p"
        case .smart30p: return "Smart 60p"
        case .force60p: return "Force 60p"
        }
    }
}

/// Real-time 59.94 fps Metal + Apple Neural Engine Pipeline:
/// 720x480i YUV420P -> 3D Comb + YCbCr MCTF + Ikegami CCU -> CoreML 2xLiveActionV1_SPAN ->
/// Real Saticon Tube Grain + Color Grade + .cube 3D LUT -> 1440x1080 (or 1920x1080) BGRA CVPixelBuffer.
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

    private var yTex: [MTLTexture] = []
    private var cbTex: [MTLTexture] = []
    private var crTex: [MTLTexture] = []
    private var cleanTex: [MTLTexture] = []
    private var fusedTex: [MTLTexture] = []
    private var progTex: [MTLTexture] = []
    private var dummySpanTex: MTLTexture!
    private var spanInPB: CVPixelBuffer?
    private var spanInCvTex: CVMetalTexture?
    private var spanInMetalTex: MTLTexture?
    private var lut: CubeLUTLoader.LoadedLUT

    private var textureCache: CVMetalTextureCache?
    private var pool: CVPixelBufferPool?
    private var poolWidth: Int = 0
    private var poolHeight: Int = 0

    private var frameIdx: Int = 0
    private var outFieldCounter: UInt32 = 0
    private var cleanFlip: Int = 0
    private var fusedFlip: Int = 0

    /// True whenever the most recent interlaced frame ran ANE SPAN on both fields (full 59.94p ANE).
    private(set) var lastFrameRanDualFieldSpan: Bool = false

    init?() {
        guard let dev = MTLCreateSystemDefaultDevice(),
              let q = dev.makeCommandQueue(),
              let lib = dev.makeDefaultLibrary(),
              let f1 = lib.makeFunction(name: "pass1_comb3d"),
              let f2 = lib.makeFunction(name: "pass2_mctf_guided"),
              let f3 = lib.makeFunction(name: "pass3_deinterlace"),
              let f3b = lib.makeFunction(name: "pass3b_export_span"),
              let f4 = lib.makeFunction(name: "pass4_upscale_grade") else {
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
        }
        dummySpanTex = make2D(2, 2, .bgra8Unorm, [.shaderRead])

        // Allocate reusable zero-copy IOSurface-backed 480x360 BGRA CVPixelBuffer for CoreML A19 Pro SPAN
        let sInW = SPANCoreMLEngine.inW
        let sInH = SPANCoreMLEngine.inH
        let inAttrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: sInW,
            kCVPixelBufferHeightKey as String: sInH,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]
        var pb: CVPixelBuffer?
        if CVPixelBufferCreate(kCFAllocatorDefault, sInW, sInH, kCVPixelFormatType_32BGRA, inAttrs as CFDictionary, &pb) == kCVReturnSuccess,
           let createdPB = pb, let cache = textureCache {
            var cvT: CVMetalTexture?
            CVMetalTextureCacheCreateTextureFromImage(
                kCFAllocatorDefault, cache, createdPB, nil, .bgra8Unorm, sInW, sInH, 0, &cvT
            )
            if let wrapped = cvT, let mtl = CVMetalTextureGetTexture(wrapped) {
                self.spanInPB = createdPB
                self.spanInCvTex = wrapped
                self.spanInMetalTex = mtl
            }
        }
        if self.spanInMetalTex == nil {
            self.spanInMetalTex = make2D(sInW, sInH, .bgra8Unorm, [.shaderRead, .shaderWrite])
        }
    }

    private func make2D(_ w: Int, _ h: Int, _ fmt: MTLPixelFormat, _ usage: MTLTextureUsage) -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: fmt, width: w, height: h, mipmapped: false)
        d.usage = usage
        return device.makeTexture(descriptor: d)!
    }

    func loadCubeLUT(url: URL) throws -> String {
        let loaded = try CubeLUTLoader.load(url: url, device: device)
        self.lut = loaded
        return "\(loaded.title) (\(loaded.size)³)"
    }

    func clearLUT() {
        self.lut = CubeLUTLoader.makeIdentityLUT(device: device)
    }

    private func ensurePool(width: Int, height: Int) {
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

    /// Uploads one 720x480i YUV420P frame and produces TWO 59.94p BGRA output frames (Top Field + Bottom Field)!
    func processInterlacedFrame(
        yData: UnsafeRawPointer, yStride: Int,
        cbData: UnsafeRawPointer, cbStride: Int,
        crData: UnsafeRawPointer, crStride: Int,
        uniforms baseUniforms: SaticonUniforms,
        spanRateMode: SpanRateMode = .auto60p
    ) -> [CVPixelBuffer] {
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

        let outW = Int(baseUniforms.outWidth)
        let outH = Int(baseUniforms.outHeight)
        ensurePool(width: outW, height: outH)
        guard let pool = pool, let cache = textureCache, let spanInTex = spanInMetalTex else { return [] }

        let curClean = cleanFlip
        let prevClean = 1 - curClean
        cleanFlip = prevClean

        let curFused = fusedFlip
        let prevFused = 1 - curFused
        fusedFlip = prevFused

        var u = baseUniforms
        u.lutSize = Float(lut.size)
        let wantSpan = (u.bypass == 0) && (u.spanEnabled != 0) && (u.spanBlend > 0.001) && spanEngine.isReady && (spanInPB != nil)

        // Decide whether Field 1 also runs fresh ANE SPAN or smart-reuses Field 0's SPAN with motion mask
        let runDualFieldSpan: Bool
        if !wantSpan {
            runDualFieldSpan = false
        } else {
            switch spanRateMode {
            case .force60p:
                runDualFieldSpan = true
            case .smart30p:
                runDualFieldSpan = false
            case .auto60p:
                // Full 59.94p SPAN automatically whenever A19 Pro finishes in < 13.5 ms/field!
                let avg = spanEngine.avgInferenceMs
                runDualFieldSpan = (avg > 0.01 && avg < 13.5)
            }
        }
        lastFrameRanDualFieldSpan = runDualFieldSpan

        let tg = MTLSize(width: 16, height: 16, depth: 1)
        let gridIn = MTLSize(width: (Self.inW + 15) / 16, height: (Self.inH + 15) / 16, depth: 1)
        let gridSpanIn = MTLSize(width: (SPANCoreMLEngine.inW + 15) / 16, height: (SPANCoreMLEngine.inH + 15) / 16, depth: 1)
        let gridOut = MTLSize(width: (outW + 15) / 16, height: (outH + 15) / 16, depth: 1)

        // Pass 1 (3D Comb) + Pass 2 (YCbCr MCTF + Ikegami Chroma Deblock + CfL) once per interlaced frame.
        // No CPU waitUntilCompleted needed here — Metal's serial queue orders Pass 3 directly behind Pass 2!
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

        // Produce 2 progressive 59.94p output frames (Top Field #0, Bottom Field #1)
        var outputs: [CVPixelBuffer] = []
        var field0SpanCvTex: CVMetalTexture? = nil
        var field0SpanMtlTex: MTLTexture? = nil

        for parity: Int32 in [0, 1] {
            var pb: CVPixelBuffer?
            guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pb) == kCVReturnSuccess,
                  let pixelBuffer = pb else { continue }
            var cvTex: CVMetalTexture?
            CVMetalTextureCacheCreateTextureFromImage(
                kCFAllocatorDefault, cache, pixelBuffer, nil, .bgra8Unorm, outW, outH, 0, &cvTex
            )
            guard let metalCvTex = cvTex, let outTex = CVMetalTextureGetTexture(metalCvTex) else { continue }

            let curProgTex  = progTex[Int(parity)]
            let prevProgTex = progTex[0] // Field 0's deinterlaced luma for Field 1 motion mask

            var uf = u
            uf.fieldParity = parity
            uf.frameIndex = outFieldCounter
            outFieldCounter &+= 1

            let runSpanThisField = wantSpan && (parity == 0 || runDualFieldSpan)

            if runSpanThisField, let inPB = spanInPB {
                // Pass 3 (Deinterlace + Ikegami DTL) + Pass 3b (480x360 crisp BGRA export for CoreML SPAN)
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
                    enc.setTexture(spanInTex, index: 1)
                    enc.dispatchThreadgroups(gridSpanIn, threadsPerThreadgroup: tg)
                    enc.endEncoding()
                }
                cmdDeint.commit()
                cmdDeint.waitUntilCompleted()

                var boundSpanTex: MTLTexture = dummySpanTex
                var spanOutCvTex: CVMetalTexture? = nil
                uf.hasSpanTex = 0
                uf.spanReusedField = 0

                if let outPB = spanEngine.upscale(pixelBuffer: inPB) {
                    let sW = CVPixelBufferGetWidth(outPB)
                    let sH = CVPixelBufferGetHeight(outPB)
                    CVMetalTextureCacheCreateTextureFromImage(
                        kCFAllocatorDefault, cache, outPB, nil, .bgra8Unorm, sW, sH, 0, &spanOutCvTex
                    )
                    if let sCv = spanOutCvTex, let sMtl = CVMetalTextureGetTexture(sCv) {
                        boundSpanTex = sMtl
                        uf.hasSpanTex = 1
                        if parity == 0 {
                            field0SpanCvTex = sCv
                            field0SpanMtlTex = sMtl
                        }
                    }
                }

                // Pass 4: SPAN Blend + Real Saticon Tube Grain + Ikegami 3x3 Matrix + Grade + .cube LUT -> 1440x1080
                guard let cmdPost = queue.makeCommandBuffer() else { continue }
                if let enc = cmdPost.makeComputeCommandEncoder() {
                    enc.setComputePipelineState(p4Grade)
                    enc.setTexture(curProgTex, index: 0)
                    enc.setTexture(lut.texture, index: 1)
                    enc.setTexture(boundSpanTex, index: 2)
                    enc.setTexture(outTex, index: 3)
                    enc.setTexture(prevProgTex, index: 4)
                    enc.setBytes(&uf, length: MemoryLayout<SaticonUniforms>.stride, index: 0)
                    enc.dispatchThreadgroups(gridOut, threadsPerThreadgroup: tg)
                    enc.endEncoding()
                }
                cmdPost.commit()
                cmdPost.waitUntilCompleted()
                _ = spanOutCvTex
            } else {
                // Fast Single-Command-Buffer Path (SPAN off OR Field 1 smart-reusing Field 0's SPAN with motion mask!)
                let reuseSpan = (parity == 1) && wantSpan && (field0SpanMtlTex != nil)
                let boundSpanTex: MTLTexture = reuseSpan ? (field0SpanMtlTex ?? dummySpanTex) : dummySpanTex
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

                    enc.setComputePipelineState(p4Grade)
                    enc.setTexture(curProgTex, index: 0)
                    enc.setTexture(lut.texture, index: 1)
                    enc.setTexture(boundSpanTex, index: 2)
                    enc.setTexture(outTex, index: 3)
                    enc.setTexture(prevProgTex, index: 4)
                    enc.setBytes(&uf, length: MemoryLayout<SaticonUniforms>.stride, index: 0)
                    enc.dispatchThreadgroups(gridOut, threadsPerThreadgroup: tg)
                    enc.endEncoding()
                }
                cmdField.commit()
                cmdField.waitUntilCompleted()
            }

            outputs.append(pixelBuffer)
        }
        _ = field0SpanCvTex // Keep Field 0 CVMetalTexture alive until Field 1 GPU pass completes

        return outputs
    }
}
