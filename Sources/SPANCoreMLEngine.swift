import CoreML
import CoreVideo
import Foundation
import QuartzCore

/// Zero-copy Apple Neural Engine (A19 Pro FP16) runner for `SPAN2xLiveAction.mlmodelc`
/// (2xLiveActionV1_SPAN: 720x480 BGRA CVPixelBuffer -> 1440x960 BGRA CVPixelBuffer).
///
/// Key optimizations for locked 59.94 fps on iPhone 17 Pro Max:
///  - Uses `MLComputeUnits.cpuAndNeuralEngine` so CoreML executes on the dedicated ANE
///    without contending with Metal GPU shaders (passes 1–4).
///  - Pre-allocates a reusable IOSurface-backed 1440x960 `CVPixelBuffer` via
///    `MLPredictionOptions.outputBackings` (zero per-frame IOSurface allocation!).
///  - Exposes rolling `avgInferenceMs` telemetry for live UI readout & adaptive 60p pacing.
final class SPANCoreMLEngine {
    static let outW = 1440
    static let outH = 960

    private var model: MLModel?
    private var outputPB: CVPixelBuffer?
    private let predOptions = MLPredictionOptions()

    private(set) var isReady: Bool = false
    private(set) var statusLabel: String = "SPAN Loading..."
    private(set) var computeLabel: String = "ANE"
    private(set) var avgInferenceMs: Double = 0.0
    private(set) var lastInferenceMs: Double = 0.0

    init() {
        allocateOutputBacking()
        loadModel()
    }

    private func allocateOutputBacking() {
        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Self.outW,
            kCVPixelBufferHeightKey as String: Self.outH,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]
        var pb: CVPixelBuffer?
        if CVPixelBufferCreate(kCFAllocatorDefault, Self.outW, Self.outH, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pb) == kCVReturnSuccess,
           let created = pb {
            self.outputPB = created
            self.predOptions.outputBackings = ["output": created]
        }
    }

    private func loadModel() {
        // Prefer dedicated ANE (.cpuAndNeuralEngine) to avoid GPU shader contention; fallback to .all if needed.
        let attempts: [(MLComputeUnits, String)] = [
            (.cpuAndNeuralEngine, "ANE"),
            (.all, "ANE+GPU")
        ]

        let compiledURL = Bundle.main.url(forResource: "SPAN2xLiveAction", withExtension: "mlmodelc")
        let pkgURL = Bundle.main.url(forResource: "SPAN2xLiveAction", withExtension: "mlpackage")

        var resolvedURL: URL? = compiledURL
        if resolvedURL == nil, let pkg = pkgURL {
            resolvedURL = try? MLModel.compileModel(at: pkg)
        }
        guard let modelURL = resolvedURL else {
            self.statusLabel = "Lanczos Only"
            print("[SPANCoreML] Model not bundled — falling back cleanly to Metal Lanczos-3.")
            return
        }

        for (units, label) in attempts {
            let cfg = MLModelConfiguration()
            cfg.computeUnits = units
            do {
                let loaded = try MLModel(contentsOf: modelURL, configuration: cfg)
                self.model = loaded
                self.isReady = true
                self.computeLabel = label
                self.statusLabel = "\(label) SPAN Ready"
                print("[SPANCoreML] Loaded SPAN2xLiveAction (\(label)) successfully!")
                return
            } catch {
                print("[SPANCoreML] Load (\(label)) error: \(error)")
            }
        }
        self.statusLabel = "SPAN Err"
    }

    /// Runs 2xLiveActionV1_SPAN on an IOSurface-backed 720x480 BGRA CVPixelBuffer and returns
    /// our pre-allocated IOSurface-backed 1440x960 BGRA CVPixelBuffer (zero allocation, zero CPU copy!).
    func upscale(pixelBuffer: CVPixelBuffer) -> CVPixelBuffer? {
        guard let model = model else { return nil }
        let t0 = CACurrentMediaTime()
        do {
            let inputVal = MLFeatureValue(pixelBuffer: pixelBuffer)
            let provider = try MLDictionaryFeatureProvider(dictionary: ["input": inputVal])
            let result = try model.prediction(from: provider, options: predOptions)
            let ms = (CACurrentMediaTime() - t0) * 1000.0
            self.lastInferenceMs = ms
            if self.avgInferenceMs <= 0.01 {
                self.avgInferenceMs = ms
            } else {
                self.avgInferenceMs = self.avgInferenceMs * 0.85 + ms * 0.15
            }
            return result.featureValue(for: "output")?.imageBufferValue ?? outputPB
        } catch {
            // If outputBacking was rejected by a specific OS build, retry once without outputBackings
            if !predOptions.outputBackings.isEmpty {
                predOptions.outputBackings = [:]
                let inputVal = MLFeatureValue(pixelBuffer: pixelBuffer)
                if let provider = try? MLDictionaryFeatureProvider(dictionary: ["input": inputVal]),
                   let result = try? model.prediction(from: provider) {
                    return result.featureValue(for: "output")?.imageBufferValue
                }
            }
            return nil
        }
    }
}
