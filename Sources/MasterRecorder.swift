import AVFoundation
import CoreVideo
import Foundation
import Photos
import QuartzCore

enum RecordCodec: String, CaseIterable, Identifiable {
    case hevc10   = "HEVC 45M (Recommended)"
    case prores422 = "Apple ProRes 422"
    var id: String { rawValue }
}

/// Records the processed 1440x1080p59.94 (or 1920x1080p59.94) Metal output straight into
/// the iPhone 17 Pro Max Photos Library simultaneously while streaming live!
final class MasterRecorder: ObservableObject {
    @Published var isRecording: Bool = false
    @Published var elapsedSeconds: Int = 0
    @Published var statusMessage: String = ""

    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var currentURL: URL?
    private var startWallTime: CFTimeInterval = 0
    private var lastPtsTicks: Int64 = -1
    private var timer: Timer?
    private let lock = NSLock()

    func startRecording(width: Int, height: Int, codec: RecordCodec) {
        lock.lock()
        defer { lock.unlock() }
        guard !isRecording else { return }

        let fmt = DateFormatter()
        fmt.dateFormat = "yyyyMMdd_HHmmss"
        let ext = (codec == .prores422) ? "mov" : "mp4"
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("Saticon_\(fmt.string(from: Date())).\(ext)")
        try? FileManager.default.removeItem(at: url)

        do {
            let fileType: AVFileType = (codec == .prores422) ? .mov : .mp4
            let w = try AVAssetWriter(outputURL: url, fileType: fileType)

            var settings: [String: Any] = [
                AVVideoWidthKey: width,
                AVVideoHeightKey: height,
                AVVideoColorPropertiesKey: [
                    AVVideoColorPrimariesKey: AVVideoColorPrimaries_SMPTE_C,
                    AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                    AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_601_4
                ]
            ]
            if codec == .prores422 {
                settings[AVVideoCodecKey] = AVVideoCodecType.proRes422
            } else {
                settings[AVVideoCodecKey] = AVVideoCodecType.hevc
                settings[AVVideoCompressionPropertiesKey] = [
                    AVVideoAverageBitRateKey: 45_000_000,
                    AVVideoExpectedSourceFrameRateKey: 59.94,
                    AVVideoMaxKeyFrameIntervalKey: 60
                ]
            }

            let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
            input.expectsMediaDataInRealTime = true
            let pbAttrs: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height
            ]
            let ad = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: pbAttrs)
            guard w.canAdd(input) else { return }
            w.add(input)
            w.startWriting()
            w.startSession(atSourceTime: .zero)

            self.writer = w
            self.videoInput = input
            self.adaptor = ad
            self.currentURL = url
            self.startWallTime = 0
            self.lastPtsTicks = -1

            DispatchQueue.main.async {
                self.isRecording = true
                self.elapsedSeconds = 0
                self.statusMessage = "Recording \(width)x\(height) @ 59.94p (\(codec.rawValue))..."
                self.timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                    self?.elapsedSeconds += 1
                }
            }
        } catch {
            DispatchQueue.main.async {
                self.statusMessage = "Record error: \(error.localizedDescription)"
            }
        }
    }

    /// Appends one processed field using real-time wall-clock PTS (with `fieldOffset = 0` or `1`
    /// for Top/Bottom field spacing) so recordings ALWAYS play at exact 1.00x real-time speed!
    func append(pixelBuffer: CVPixelBuffer, fieldOffset: Int = 0) {
        lock.lock()
        defer { lock.unlock() }
        guard isRecording, let input = videoInput, let ad = adaptor, input.isReadyForMoreMediaData else { return }
        let now = CACurrentMediaTime()
        if startWallTime == 0 {
            startWallTime = now
        }
        let elapsed = max(0.0, now - startWallTime)
        var ticks = Int64(llround(elapsed * 60000.0)) + Int64(fieldOffset) * 1001
        if ticks <= lastPtsTicks {
            ticks = lastPtsTicks + 1001
        }
        lastPtsTicks = ticks
        let pts = CMTime(value: ticks, timescale: 60000)
        ad.append(pixelBuffer, withPresentationTime: pts)
    }

    func stopRecording() {
        lock.lock()
        guard let w = writer, let input = videoInput, let url = currentURL else {
            lock.unlock()
            return
        }
        writer = nil
        videoInput = nil
        adaptor = nil
        lock.unlock()

        DispatchQueue.main.async {
            self.isRecording = false
            self.timer?.invalidate()
            self.timer = nil
            self.statusMessage = "Saving to Photos..."
        }

        input.markAsFinished()
        w.finishWriting { [weak self] in
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { auth in
                guard auth == .authorized || auth == .limited else {
                    DispatchQueue.main.async { self?.statusMessage = "Saved in Files: \(url.lastPathComponent)" }
                    return
                }
                PHPhotoLibrary.shared().performChanges({
                    PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
                }) { ok, err in
                    DispatchQueue.main.async {
                        self?.statusMessage = ok ? "Saved to Photos Library!" : "Save err: \(err?.localizedDescription ?? "?")"
                    }
                    try? FileManager.default.removeItem(at: url)
                }
            }
        }
    }
}
