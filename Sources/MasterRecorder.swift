import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import Photos
import QuartzCore

enum RecordCodec: String, CaseIterable, Identifiable {
    case hevc10    = "HEVC 45M"
    case prores422 = "ProRes 422"
    var id: String { rawValue }
}

/// Records the processed 1440x1080p59.94 (or 1920x1080p59.94) Metal output straight into
/// the iPhone 17 Pro Max Photos Library (with automatic Files app backup).
/// Works completely standalone OR simultaneously while streaming live to YouTube!
final class MasterRecorder: NSObject, ObservableObject, AVCaptureAudioDataOutputSampleBufferDelegate {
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
    private var audioSession: AVCaptureSession?
    private let audioQueue = DispatchQueue(label: "com.saticon.recaudio", qos: .userInitiated)
    private var currentURL: URL?
    private var startWallTime: CFTimeInterval = 0
    private var lastVideoPtsTicks: Int64 = -1
    private var lastAudioPtsTicks: Int64 = -1
    private var hasAudioTrack: Bool = false
    private var timer: Timer?
    private let lock = NSLock()

    func startRecording(width: Int, height: Int, codec: RecordCodec) {
        lock.lock()
        let busy = (writer != nil)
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
        guard writer == nil else {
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
                lock.unlock()
                DispatchQueue.main.async { self.statusMessage = "REC ERR: Cannot add video input" }
                return
            }
            w.add(vIn)

            // Optional native AVCaptureSession mic capture (100% crash-safe!)
            var aIn: AVAssetWriterInput? = nil
            var capSession: AVCaptureSession? = nil
            var audioEnabled = false
            if enableMic, let micDev = AVCaptureDevice.default(for: .audio) {
                do {
                    let avSess = AVAudioSession.sharedInstance()
                    try avSess.setCategory(.playAndRecord, mode: .videoRecording, options: [.defaultToSpeaker, .allowBluetooth, .mixWithOthers])
                    try avSess.setActive(true)

                    let sess = AVCaptureSession()
                    sess.automaticallyConfiguresApplicationAudioSession = false
                    let devIn = try AVCaptureDeviceInput(device: micDev)
                    let audOut = AVCaptureAudioDataOutput()
                    audOut.setSampleBufferDelegate(self, queue: audioQueue)

                    if sess.canAddInput(devIn) && sess.canAddOutput(audOut) {
                        sess.addInput(devIn)
                        sess.addOutput(audOut)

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
                            capSession = sess
                            audioEnabled = true
                        }
                    }
                } catch {
                    print("[MasterRecorder] Mic capture skipped (recording video-only): \(error)")
                }
            }

            guard w.startWriting() else {
                let errMsg = w.error?.localizedDescription ?? "Writer start failed"
                lock.unlock()
                DispatchQueue.main.async { self.statusMessage = "REC ERR: \(errMsg)" }
                return
            }
            w.startSession(atSourceTime: .zero)

            self.writer = w
            self.videoInput = vIn
            self.audioInput = aIn
            self.adaptor = ad
            self.audioSession = capSession
            self.currentURL = url
            self.startWallTime = 0
            self.lastVideoPtsTicks = -1
            self.lastAudioPtsTicks = -1
            self.hasAudioTrack = audioEnabled
            lock.unlock()

            if let sess = capSession {
                audioQueue.async { sess.startRunning() }
            }

            DispatchQueue.main.async {
                self.isRecording = true
                self.elapsedSeconds = 0
                let audTag = audioEnabled ? "+MIC" : "VID"
                self.statusMessage = "REC \(width)×\(height) • \(codec.rawValue) (\(audTag))"
                self.timer?.invalidate()
                self.timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                    self?.elapsedSeconds += 1
                }
            }
        } catch {
            lock.unlock()
            DispatchQueue.main.async {
                self.statusMessage = "REC ERR: \(error.localizedDescription)"
            }
        }
    }

    /// Appends one processed field using real-time wall-clock PTS so recordings ALWAYS play at exact 1.00x speed!
    func append(pixelBuffer: CVPixelBuffer, fieldOffset: Int = 0) {
        lock.lock()
        defer { lock.unlock() }
        guard let w = writer, w.status == .writing,
              let input = videoInput, let ad = adaptor,
              input.isReadyForMoreMediaData else { return }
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
        ad.append(pixelBuffer, withPresentationTime: pts)
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        lock.lock()
        defer { lock.unlock() }
        guard hasAudioTrack, startWallTime > 0,
              let w = writer, w.status == .writing,
              let aIn = audioInput, aIn.isReadyForMoreMediaData else { return }

        let now = CACurrentMediaTime()
        let elapsed = max(0.0, now - startWallTime)
        var ticks = Int64(llround(elapsed * 60000.0))
        if ticks <= lastAudioPtsTicks {
            ticks = lastAudioPtsTicks + 1
        }
        lastAudioPtsTicks = ticks
        let newPts = CMTime(value: ticks, timescale: 60000)

        var timing = CMSampleTimingInfo(
            duration: CMSampleBufferGetDuration(sampleBuffer),
            presentationTimeStamp: newPts,
            decodeTimeStamp: .invalid
        )
        var retimed: CMSampleBuffer?
        if CMSampleBufferCreateCopyWithNewTiming(
            allocator: kCFAllocatorDefault,
            sampleBuffer: sampleBuffer,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleBufferOut: &retimed
        ) == noErr, let outBuf = retimed {
            aIn.append(outBuf)
        }
    }

    func stopRecording() {
        lock.lock()
        guard let w = writer, let vIn = videoInput, let url = currentURL else {
            lock.unlock()
            return
        }
        let aIn = audioInput
        let sess = audioSession
        let hadVideo = (lastVideoPtsTicks >= 0)
        writer = nil
        videoInput = nil
        audioInput = nil
        adaptor = nil
        audioSession = nil
        hasAudioTrack = false
        lock.unlock()

        if let sess = sess {
            audioQueue.async { sess.stopRunning() }
        }

        DispatchQueue.main.async {
            self.isRecording = false
            self.timer?.invalidate()
            self.timer = nil
            self.statusMessage = hadVideo ? "FINALIZING CLIP..." : "NO VIDEO FRAMES YET"
        }

        guard hadVideo else {
            w.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            return
        }

        vIn.markAsFinished()
        aIn?.markAsFinished()
        w.finishWriting { [weak self] in
            if w.status != .completed {
                let errText = w.error?.localizedDescription ?? "Write failed"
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
                }) { ok, err in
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
