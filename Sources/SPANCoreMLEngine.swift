import CoreML
import CoreVideo
import Foundation

/// Zero-copy Apple Neural Engine (A19 Pro FP16) runner for `SPAN2xLiveAction.mlmodelc`
/// (2xLiveActionV1_SPAN: 720x480 BGRA CVPixelBuffer -> 1440x960 BGRA CVPixelBuffer).
final class SPANCoreMLEngine {
    private var model: MLModel?
    private(set) var isReady: Bool = false
    private(set) var statusLabel: String = "SPAN Loading..."

    init() {
        loadModel()
    }

    private func loadModel() {
        let cfg = MLModelConfiguration()
        cfg.computeUnits = .all  // Runs FP16 natively on iPhone 17 Pro Max Apple Neural Engine!

        // Xcode compiles SPAN2xLiveAction.mlpackage -> SPAN2xLiveAction.mlmodelc in main bundle
        if let compiledURL = Bundle.main.url(forResource: "SPAN2xLiveAction", withExtension: "mlmodelc") {
            do {
                self.model = try MLModel(contentsOf: compiledURL, configuration: cfg)
                self.isReady = true
                self.statusLabel = "ANE SPAN Ready"
                print("[SPANCoreML] Loaded compiled SPAN2xLiveAction.mlmodelc on Apple Neural Engine!")
                return
            } catch {
                self.statusLabel = "SPAN Err"
                print("[SPANCoreML] Load error: \(error)")
            }
        } else if let pkgURL = Bundle.main.url(forResource: "SPAN2xLiveAction", withExtension: "mlpackage") {
            do {
                let compiled = try MLModel.compileModel(at: pkgURL)
                self.model = try MLModel(contentsOf: compiled, configuration: cfg)
                self.isReady = true
                self.statusLabel = "ANE SPAN Ready"
                print("[SPANCoreML] Runtime-compiled SPAN2xLiveAction.mlpackage OK!")
                return
            } catch {
                self.statusLabel = "SPAN Compile Err"
                print("[SPANCoreML] Runtime compile error: \(error)")
            }
        } else {
            self.statusLabel = "Lanczos Only"
            print("[SPANCoreML] Model not bundled — falling back cleanly to Metal Lanczos-3.")
        }
    }

    /// Runs 2xLiveActionV1_SPAN on an IOSurface-backed 720x480 BGRA CVPixelBuffer and returns
    /// an IOSurface-backed 1440x960 BGRA CVPixelBuffer (zero CPU copy in or out!).
    func upscale(pixelBuffer: CVPixelBuffer) -> CVPixelBuffer? {
        guard let model = model else { return nil }
        do {
            let inputVal = MLFeatureValue(pixelBuffer: pixelBuffer)
            let provider = try MLDictionaryFeatureProvider(dictionary: ["input": inputVal])
            let result = try model.prediction(from: provider)
            return result.featureValue(for: "output")?.imageBufferValue
        } catch {
            return nil
        }
    }
}
