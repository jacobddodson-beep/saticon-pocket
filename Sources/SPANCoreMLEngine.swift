import CoreML
import CoreVideo
import Foundation
import QuartzCore

/// Selectable A19 Pro CoreML compute target so we can benchmark ANE vs A19 Pro GPU Neural Accelerators live!
enum SpanComputeTarget: Int, CaseIterable, Identifiable {
    case ane  = 0  // Dedicated Apple Neural Engine (.cpuAndNeuralEngine)
    case gpu  = 1  // A19 Pro 6-Core GPU with Neural Accelerators (.cpuAndGPU)
    case auto = 2  // CoreML automatic scheduler (.all)

    var id: Int { rawValue }
    var shortLabel: String {
        switch self {
        case .ane:  return "ANE"
        case .gpu:  return "GPU"
        case .auto: return "ALL"
        }
    }
    var mlUnits: MLComputeUnits {
        switch self {
        case .ane:  return .cpuAndNeuralEngine
        case .gpu:  return .cpuAndGPU
        case .auto: return .all
        }
    }
}

/// Zero-copy A19 Pro runner for `SPAN2xLiveAction.mlmodelc`
/// (2xLiveActionV1_SPAN W8A16: 480x360 BGRA CVPixelBuffer -> 960x720 BGRA CVPixelBuffer).
/// Supports double-buffered asynchronous background inference (`neuralQueue`) so Metal NEVER waits!
final class SPANCoreMLEngine {
    static let inW  = 480
    static let inH  = 360
    static let outW = 960
    static let outH = 720

    private let lock = NSLock()
    private var modelURL: URL?
    private var model: MLModel?
    private var outputPBs: [CVPixelBuffer] = []
    private var predOptions: [MLPredictionOptions] = []

    private(set) var isReady: Bool = false
    private(set) var statusLabel: String = "SPAN Loading..."
    private(set) var computeTarget: SpanComputeTarget = .ane
    private(set) var computeLabel: String = "ANE"
    private(set) var avgInferenceMs: Double = 0.0
    private(set) var lastInferenceMs: Double = 0.0

    init() {
        allocateOutputBackings()
        resolveModelURL()
        loadModel(target: .ane)
    }

    private func allocateOutputBackings() {
        let attrs: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Self.outW,
            kCVPixelBufferHeightKey as String: Self.outH,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]
        for _ in 0..<2 {
            var pb: CVPixelBuffer?
            if CVPixelBufferCreate(kCFAllocatorDefault, Self.outW, Self.outH, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pb) == kCVReturnSuccess,
               let created = pb {
                let opt = MLPredictionOptions()
                opt.outputBackings = ["output": created]
                outputPBs.append(created)
                predOptions.append(opt)
            }
        }
    }

    private func resolveModelURL() {
        if let compiled = Bundle.main.url(forResource: "SPAN2xLiveAction", withExtension: "mlmodelc") {
            self.modelURL = compiled
        } else if let pkg = Bundle.main.url(forResource: "SPAN2xLiveAction", withExtension: "mlpackage") {
            self.modelURL = try? MLModel.compileModel(at: pkg)
        }
    }

    func setComputeTarget(_ target: SpanComputeTarget) {
        lock.lock()
        let same = (target == computeTarget && model != nil)
        lock.unlock()
        guard !same else { return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.loadModel(target: target)
        }
    }

    private func loadModel(target: SpanComputeTarget) {
        guard let url = modelURL else {
            lock.lock()
            self.statusLabel = "Lanczos Only"
            self.isReady = false
            lock.unlock()
            return
        }

        let order: [SpanComputeTarget] = [target, .auto].reduce(into: []) { acc, item in
            if !acc.contains(item) { acc.append(item) }
        }

        for candidate in order {
            let cfg = MLModelConfiguration()
            cfg.computeUnits = candidate.mlUnits
            do {
                let loaded = try MLModel(contentsOf: url, configuration: cfg)
                lock.lock()
                self.model = loaded
                self.isReady = true
                self.computeTarget = candidate
                self.computeLabel = candidate.shortLabel
                self.statusLabel = "\(candidate.shortLabel) SPAN Ready"
                self.avgInferenceMs = 0.0
                self.lastInferenceMs = 0.0
                lock.unlock()
                print("[SPANCoreML] Loaded SPAN2xLiveAction (480x360->960x720) on \(candidate.shortLabel)!")
                return
            } catch {
                print("[SPANCoreML] Load (\(candidate.shortLabel)) error: \(error)")
            }
        }
        lock.lock()
        self.statusLabel = "SPAN Err"
        lock.unlock()
    }

    /// Runs 2xLiveActionV1_SPAN into double-buffer slot `slot` (0 or 1) on the background `neuralQueue`!
    func upscale(pixelBuffer: CVPixelBuffer, slot: Int = 0) -> CVPixelBuffer? {
        lock.lock()
        let curModel = model
        lock.unlock()
        guard let curModel = curModel else { return nil }

        let idx = slot & 1
        let opt = (idx < predOptions.count) ? predOptions[idx] : MLPredictionOptions()
        let fallbackPB = (idx < outputPBs.count) ? outputPBs[idx] : nil

        let t0 = CACurrentMediaTime()
        do {
            let inputVal = MLFeatureValue(pixelBuffer: pixelBuffer)
            let provider = try MLDictionaryFeatureProvider(dictionary: ["input": inputVal])
            let result = try curModel.prediction(from: provider, options: opt)
            let ms = (CACurrentMediaTime() - t0) * 1000.0
            lock.lock()
            self.lastInferenceMs = ms
            self.avgInferenceMs = (self.avgInferenceMs <= 0.01) ? ms : (self.avgInferenceMs * 0.85 + ms * 0.15)
            lock.unlock()
            return result.featureValue(for: "output")?.imageBufferValue ?? fallbackPB
        } catch {
            if !opt.outputBackings.isEmpty {
                opt.outputBackings = [:]
                let inputVal = MLFeatureValue(pixelBuffer: pixelBuffer)
                if let provider = try? MLDictionaryFeatureProvider(dictionary: ["input": inputVal]),
                   let result = try? curModel.prediction(from: provider) {
                    return result.featureValue(for: "output")?.imageBufferValue
                }
            }
            return nil
        }
    }
}
