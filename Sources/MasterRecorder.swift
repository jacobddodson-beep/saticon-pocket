import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import Photos
import QuartzCore
import UIKit

enum RecordCodec: String, CaseIterable, Identifiable {
    case hevc10    = "HEVC 45M"
    case prores422 = "ProRes 422"
    var id: String { rawValue }
}

/// Records the processed 1440x1080p59.94 (or 1920x1080p59.94) Metal output straight into
/// the iPhone Photos Library (with automatic Files app backup).
/// Works completely standalone OR simultaneously while streaming live to YouTube!
final class MasterRecorder: NSObject, ObservableObject {
    @Published var isRecording: Bool = false
    @Published var elapsedSeconds: Int = 0
    @Published var statusMessage: String = "Standby"
    @Published var includeMicAudio: Bool = true
    @Published var autoRecordWithStream: Bool = false
    @Published var lastSavedSummary: String = ""

    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInput: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var currentURL: URL?
    private var isStarting: Bool = false
    private var recordingWidth: Int = 0
    private var recordingHeight: Int = 0
    private var startWallTime: CFTimeInterval = 0
    private var lastVideoPtsTicks: Int64 = -1
    private var audioAnchorWallSet: Bool = false
    private var audioSampleCursor: Int64 = 0
    private var audioSampleRate: Int32 = 48000
    private var hasAudioTrack: Bool = false
    private var timer: Timer?
    private let lock = NSLock()

    override init() {
        super.init()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleWillResignActive),
            name: UIApplication.didEnterBackgroundNotification,
            object: nil
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        timer?.invalidate()
    }

    @objc private func handleWillResignActive() {
        // Finalize any active recording cleanly before iOS suspends GPU/VideoToolbox!
        lock.lock()
        let active = (writer != nil)
        lock.unlock()
        if active {
            stopRecording()
        }
    }

    var activeLockedSize: (width: Int, height: Int)? {
        lock.lock()
        defer { lock.unlock() }
        guard writer != nil || isStarting, recordingWidth > 0, recordingHeight > 0 else { return nil }
        return (recordingWidth, recordingHeight)
    }

    func startRecording(width: Int, height: Int, codec: RecordCodec) {
        lock.lock()
        let busy = (writer != nil || isStarting)
        if !busy {
            isStarting = true
            recordingWidth = width
            recordingHeight = height
        }
        let wantMic = includeMicAudio
        lock.unlock()
        guard !busy else { return }

        if wantMic {
            let status = AVCaptureDevice.authorizationStatus(for: .audio)
            switch status {
            case .authorized:
                beginWriterSession(width: width, height: height, codec: codec, enableMic: true)
            case .notDetermined:
                DispatchQueue.main.async { self.statusMessage = "REQUESTING MIC ACCESS..." }
                AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                    self?.beginWriterSession(width: width, height: height, codec: codec, enableMic: granted)
                }
            default:
                beginWriterSession(width: width, height: height, codec: codec, enableMic: false)
            }
        } else {
            beginWriterSession(width: width, height: height, codec: codec, enableMic: false)
        }
    }

    private func beginWriterSession(width: Int, height: Int, codec: RecordCodec, enableMic: Bool) {
        lock.lock()
        guard isStarting, writer == nil else {
            isStarting = false
            lock.unlock()
            return
        }

        let fmt = DateFormatter()
        fmt.dateFormat = "yyyyMMdd_HHmmss"
        let ext = (codec == .prores422) ? "mov" : "mp4"
        let docsDir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let recDir = docsDir.appendingPathComponent("Recordings", isDirectory: true)
        try? FileManager.default.createDirectory(at: recDir, withIntermediateDirectories: true)
        let url = recDir.appendingPathComponent("Saticon_\(fmt.string(from: Date())).\(ext)")
        try? FileManager.default.removeItem(at: url)

        do {
            let fileType: AVFileType = (codec == .prores422) ? .mov : .mp4
            let w = try AVAssetWriter(outputURL: url, fileType: fileType)

            var vSettings: [String: Any] = [
                AVVideoWidthKey: width,
                AVVideoHeightKey: height,
                AVVideoColorPropertiesKey: [
                    AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                    AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                    AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
                ]
            ]
            if codec == .prores422 {
                vSettings[AVVideoCodecKey] = AVVideoCodecType.proRes422
            } else {
                vSettings[AVVideoCodecKey] = AVVideoCodecType.hevc
                vSettings[AVVideoCompressionPropertiesKey] = [
                    AVVideoAverageBitRateKey: 45_000_000,
                    AVVideoExpectedSourceFrameRateKey: 59.94,
                    AVVideoMaxKeyFrameIntervalKey: 60
                ]
            }

            let vIn = AVAssetWriterInput(mediaType: .video, outputSettings: vSettings)
            vIn.expectsMediaDataInRealTime = true
            let pbAttrs: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height
            ]
            let ad = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: vIn, sourcePixelBufferAttributes: pbAttrs)
            guard w.canAdd(vIn) else {
                isStarting = false
                recordingWidth = 0
                recordingHeight = 0
                lock.unlock()
                DispatchQueue.main.async { self.statusMessage = "REC ERR: Cannot add video input" }
                return
            }
            w.add(vIn)

            // Unified mastered audio track fed by BroadcastAudioEngine (zero mic contention!)
            var aIn: AVAssetWriterInput? = nil
            var audioEnabled = false
            if enableMic {
                let aSettings: [String: Any] = [
                    AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVSampleRateKey: 48000,
                    AVNumberOfChannelsKey: 1,
                    AVEncoderBitRateKey: 192_000
                ]
                let candidate = AVAssetWriterInput(mediaType: .audio, outputSettings: aSettings)
                candidate.expectsMediaDataInRealTime = true
                if w.canAdd(candidate) {
                    w.add(candidate)
                    aIn = candidate
                    audioEnabled = true
                }
            }

            guard w.startWriting() else {
                let errMsg = w.error?.localizedDescription ?? "Writer start failed"
                isStarting = false
                recordingWidth = 0
                recordingHeight = 0
                lock.unlock()
                try? FileManager.default.removeItem(at: url)
                DispatchQueue.main.async { self.statusMessage = "REC ERR: \(errMsg)" }
                return
            }
            w.startSession(atSourceTime: .zero)

            self.writer = w
            self.videoInput = vIn
            self.audioInput = aIn
            self.adaptor = ad
            self.currentURL = url
            self.recordingWidth = width
            self.recordingHeight = height
            self.startWallTime = 0
            self.lastVideoPtsTicks = -1
            self.audioAnchorWallSet = false
            self.audioSampleCursor = 0
            self.audioSampleRate = 48000
            self.hasAudioTrack = audioEnabled
            self.isStarting = false
            lock.unlock()

            DispatchQueue.main.async {
                self.isRecording = true
                self.elapsedSeconds = 0
                let audTag = audioEnabled ? "+DSP MIC" : "VID"
                self.statusMessage = "REC \(width)×\(height) • \(codec.rawValue) (\(audTag))"
                self.timer?.invalidate()
                self.timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                    self?.elapsedSeconds += 1
                }
            }
        } catch {
            isStarting = false
            recordingWidth = 0
            recordingHeight = 0
            lock.unlock()
            DispatchQueue.main.async {
                self.statusMessage = "REC ERR: \(error.localizedDescription)"
            }
        }
    }

    /// Appends one processed field using real-time wall-clock PTS so recordings ALWAYS play at exact 1.00x speed!
    func append(pixelBuffer: CVPixelBuffer, fieldOffset: Int = 0) {
        lock.lock()
        guard let w = writer, w.status == .writing,
              let input = videoInput, let ad = adaptor,
              input.isReadyForMoreMediaData else {
            lock.unlock()
            return
        }
        // Guard exact resolution match so a mid-recording mode flip can NEVER corrupt AVAssetWriter!
        guard CVPixelBufferGetWidth(pixelBuffer) == recordingWidth,
              CVPixelBufferGetHeight(pixelBuffer) == recordingHeight else {
            lock.unlock()
            return
        }

        let now = CACurrentMediaTime()
        if startWallTime == 0 {
            startWallTime = now
        }
        let elapsed = max(0.0, now - startWallTime)
        var ticks = Int64(llround(elapsed * 60000.0)) + Int64(fieldOffset) * 1001
        if ticks <= lastVideoPtsTicks {
            ticks = lastVideoPtsTicks + 1001
        }
        lastVideoPtsTicks = ticks
        let pts = CMTime(value: ticks, timescale: 60000)
        let ok = ad.append(pixelBuffer, withPresentationTime: pts)
        let failed = !ok && w.status == .failed
        let errText = failed ? (w.error?.localizedDescription ?? "Video write failed") : nil
        lock.unlock()

        if failed {
            DispatchQueue.main.async { [weak self] in
                self?.statusMessage = "REC ERR: \(errText ?? "Write failed")"
                self?.stopRecording()
            }
        }
    }

    /// Appends one mastered broadcast PCM audio buffer using exact per-sample duration (1/fs)
    /// and a drift-locked continuous 48 kHz sample clock (zero AAC overlap/crackling!).
    func appendAudio(sampleBuffer: CMSampleBuffer) {
        lock.lock()
        guard hasAudioTrack, startWallTime > 0,
              let w = writer, w.status == .writing,
              let aIn = audioInput, aIn.isReadyForMoreMediaData else {
            lock.unlock()
            return
        }

        let numSamples = Int64(CMSampleBufferGetNumSamples(sampleBuffer))
        guard numSamples > 0 else {
            lock.unlock()
            return
        }

        var fs: Int32 = 48000
        if let desc = CMSampleBufferGetFormatDescription(sampleBuffer),
           let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc) {
            let sr = Int32(llround(asbd.pointee.mSampleRate))
            if sr >= 8000 { fs = sr }
        }
        var prevCursorConverted: Int64 = 0
        if audioSampleRate != fs {
            if audioAnchorWallSet && audioSampleRate > 0 {
                prevCursorConverted = Int64(llround(Double(audioSampleCursor) * Double(fs) / Double(audioSampleRate)))
            }
            audioSampleRate = fs
            audioAnchorWallSet = false
        }

        let now = CACurrentMediaTime()
        let wallSamples = Int64(llround(max(0.0, now - startWallTime) * Double(fs)))
        if !audioAnchorWallSet {
            audioSampleCursor = max(wallSamples, prevCursorConverted)
            audioAnchorWallSet = true
        } else {
            // Only re-anchor if clock drifted > 120 ms (e.g. mic interruption/restart); otherwise stay 100% sample-contiguous!
            let maxDrift = Int64(fs) * 120 / 1000
            if wallSamples - audioSampleCursor > maxDrift {
                audioSampleCursor = wallSamples
            }
        }

        let pts = CMTime(value: audioSampleCursor, timescale: fs)
        audioSampleCursor += numSamples

        // CRITICAL: For Linear PCM CMSampleBuffer with sampleTimingEntryCount == 1,
        // duration MUST be the per-sample duration (1 / fs), NOT the total buffer duration!
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: fs),
            presentationTimeStamp: pts,
            decodeTimeStamp: .invalid
        )
        var retimed: CMSampleBuffer?
        var failed = false
        var errText: String? = nil
        if CMSampleBufferCreateCopyWithNewTiming(
            allocator: kCFAllocatorDefault,
            sampleBuffer: sampleBuffer,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleBufferOut: &retimed
        ) == noErr, let outBuf = retimed {
            let ok = aIn.append(outBuf)
            if !ok && w.status == .failed {
                failed = true
                errText = w.error?.localizedDescription ?? "Audio write failed"
            }
        }
        lock.unlock()

        if failed {
            DispatchQueue.main.async { [weak self] in
                self?.statusMessage = "REC ERR: \(errText ?? "Write failed")"
                self?.stopRecording()
            }
        }
    }

    func stopRecording() {
        lock.lock()
        guard let w = writer, let vIn = videoInput, let url = currentURL else {
            isStarting = false
            recordingWidth = 0
            recordingHeight = 0
            lock.unlock()
            return
        }
        let aIn = audioInput
        let hadVideo = (lastVideoPtsTicks >= 0)
        let isStillWriting = (w.status == .writing)
        let writerErr = w.error?.localizedDescription
        writer = nil
        videoInput = nil
        audioInput = nil
        adaptor = nil
        currentURL = nil
        hasAudioTrack = false
        isStarting = false
        recordingWidth = 0
        recordingHeight = 0
        lock.unlock()

        DispatchQueue.main.async {
            self.isRecording = false
            self.timer?.invalidate()
            self.timer = nil
            if !isStillWriting {
                self.statusMessage = "REC ERR: \(writerErr ?? "Writer stopped")"
            } else {
                self.statusMessage = hadVideo ? "FINALIZING CLIP..." : "NO VIDEO FRAMES YET"
            }
        }

        // Guard against NSInternalInconsistencyException: NEVER call markAsFinished/finishWriting unless .writing!
        guard isStillWriting && hadVideo else {
            if w.status == .writing {
                w.cancelWriting()
            }
            try? FileManager.default.removeItem(at: url)
            return
        }

        vIn.markAsFinished()
        aIn?.markAsFinished()
        w.finishWriting { [weak self] in
            if w.status != .completed {
                let errText = w.error?.localizedDescription ?? "Write failed"
                try? FileManager.default.removeItem(at: url)
                DispatchQueue.main.async { self?.statusMessage = "REC ERR: \(errText)" }
                return
            }
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { auth in
                guard auth == .authorized || auth == .limited else {
                    DispatchQueue.main.async {
                        self?.statusMessage = "SAVED IN FILES ✓"
                        self?.lastSavedSummary = "Files/Recordings/\(url.lastPathComponent)"
                    }
                    return
                }
                PHPhotoLibrary.shared().performChanges({
                    PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
                }) { ok, _ in
                    DispatchQueue.main.async {
                        if ok {
                            self?.statusMessage = "SAVED TO PHOTOS ✓"
                            self?.lastSavedSummary = "Photos • \(url.lastPathComponent)"
                        } else {
                            self?.statusMessage = "SAVED IN FILES ✓"
                            self?.lastSavedSummary = "Files/Recordings/\(url.lastPathComponent)"
                        }
                    }
                    if ok {
                        try? FileManager.default.removeItem(at: url)
                    }
                }
            }
        }
    }
}
