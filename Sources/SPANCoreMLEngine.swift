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

    struct StatsSnapshot {
        let isReady: Bool
        let statusLabel: String
        let computeTarget: SpanComputeTarget
        let computeLabel: String
        let avgInferenceMs: Double
        let lastInferenceMs: Double
    }

    private let lock = NSLock()
    private let loadQueue = DispatchQueue(label: "com.saticon.span.loader", qos: .userInitiated)
    private var loadGeneration: UInt64 = 0
    private var modelURL: URL?
    private var model: MLModel?
    private var outputPBs: [CVPixelBuffer] = []
    private var predOptions: [MLPredictionOptions] = []
    private var backingFailed: [Bool] = [false, false]

    private var _isReady: Bool = false
    private var _statusLabel: String = "SPAN Loading..."
    private var _computeTarget: SpanComputeTarget = .ane
    private var desiredComputeTarget: SpanComputeTarget = .ane
    private var _computeLabel: String = "ANE"
    private var _avgInferenceMs: Double = 0.0
    private var _lastInferenceMs: Double = 0.0

    var isReady: Bool { lock.lock(); defer { lock.unlock() }; return _isReady }
    var statusLabel: String { lock.lock(); defer { lock.unlock() }; return _statusLabel }
    var computeTarget: SpanComputeTarget { lock.lock(); defer { lock.unlock() }; return _computeTarget }
    var computeLabel: String { lock.lock(); defer { lock.unlock() }; return _computeLabel }
    var avgInferenceMs: Double { lock.lock(); defer { lock.unlock() }; return _avgInferenceMs }
    var lastInferenceMs: Double { lock.lock(); defer { lock.unlock() }; return _lastInferenceMs }

    func snapshotStats() -> StatsSnapshot {
        lock.lock()
        defer { lock.unlock() }
        return StatsSnapshot(
            isReady: _isReady,
            statusLabel: _statusLabel,
            computeTarget: _computeTarget,
            computeLabel: _computeLabel,
            avgInferenceMs: _avgInferenceMs,
            lastInferenceMs: _lastInferenceMs
        )
    }

    init() {
        allocateOutputBackings()
        // Never block app launch / main thread with synchronous ANE model compilation!
        loadQueue.async { [weak self] in
            guard let self = self else { return }
            self.resolveModelURL()
            self.loadModel(target: .ane, generation: 0)
        }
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
        var resolved: URL? = nil
        if let compiled = Bundle.main.url(forResource: "SPAN2xLiveAction", withExtension: "mlmodelc") {
            resolved = compiled
        } else if let pkg = Bundle.main.url(forResource: "SPAN2xLiveAction", withExtension: "mlpackage") {
            resolved = try? MLModel.compileModel(at: pkg)
        }
        lock.lock()
        self.modelURL = resolved
        lock.unlock()
    }

    func setComputeTarget(_ target: SpanComputeTarget) {
        lock.lock()
        let same = (target == desiredComputeTarget && (model != nil || loadGeneration > 0))
        if !same {
            desiredComputeTarget = target
            loadGeneration &+= 1
        }
        let gen = loadGeneration
        lock.unlock()
        guard !same else { return }
        loadQueue.async { [weak self] in
            self?.loadModel(target: target, generation: gen)
        }
    }

    private func loadModel(target: SpanComputeTarget, generation: UInt64) {
        lock.lock()
        let staleStart = (generation != loadGeneration)
        let url = modelURL
        lock.unlock()
        guard !staleStart else { return }

        guard let url = url else {
            lock.lock()
            self._statusLabel = "Lanczos Only"
            self._isReady = false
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
                // Ignore stale load if user already switched targets while this was compiling!
                guard generation == loadGeneration else {
                    lock.unlock()
                    return
                }
                self.model = loaded
                self._isReady = true
                self._computeTarget = candidate
                self._computeLabel = candidate.shortLabel
                self._statusLabel = "\(candidate.shortLabel) SPAN Ready"
                self._avgInferenceMs = 0.0
                self._lastInferenceMs = 0.0
                lock.unlock()
                print("[SPANCoreML] Loaded SPAN2xLiveAction (480x360->960x720) on \(candidate.shortLabel)!")
                return
            } catch {
                print("[SPANCoreML] Load (\(candidate.shortLabel)) error: \(error)")
            }
        }
        lock.lock()
        if generation == loadGeneration {
            self._statusLabel = "SPAN Err"
        }
        lock.unlock()
    }

    /// Runs 2xLiveActionV1_SPAN into double-buffer slot `slot` (0 or 1) on the background `neuralQueue`!
    func upscale(pixelBuffer: CVPixelBuffer, slot: Int = 0) -> CVPixelBuffer? {
        let idx = slot & 1
        lock.lock()
        let curModel = model
        let useBacking = (idx < predOptions.count) && !backingFailed[idx]
        let opt = useBacking ? predOptions[idx] : MLPredictionOptions()
        let fallbackPB = (useBacking && idx < outputPBs.count) ? outputPBs[idx] : nil
        lock.unlock()
        guard let curModel = curModel else { return nil }

        let t0 = CACurrentMediaTime()
        do {
            let inputVal = MLFeatureValue(pixelBuffer: pixelBuffer)
            let provider = try MLDictionaryFeatureProvider(dictionary: ["input": inputVal])
            let result = try curModel.prediction(from: provider, options: opt)
            let ms = (CACurrentMediaTime() - t0) * 1000.0
            lock.lock()
            self._lastInferenceMs = ms
            self._avgInferenceMs = (self._avgInferenceMs <= 0.01) ? ms : (self._avgInferenceMs * 0.85 + ms * 0.15)
            lock.unlock()
            return result.featureValue(for: "output")?.imageBufferValue ?? fallbackPB
        } catch {
            if useBacking {
                lock.lock()
                backingFailed[idx] = true
                lock.unlock()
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
