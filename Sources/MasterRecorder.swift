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
/// the iPhone 17 Pro Max Photos Library (with automatic Files app backup if Photos isn't authorized).
/// Works completely standalone OR simultaneously while streaming live to YouTube!
final class MasterRecorder: ObservableObject {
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
    private var audioEngine: AVAudioEngine?
    private var currentURL: URL?
    private var startWallTime: CFTimeInterval = 0
    private var lastVideoPtsTicks: Int64 = -1
    private var lastAudioPtsTicks: Int64 = -1
    private var hasAudioTrack: Bool = false
    private var timer: Timer?
    private let lock = NSLock()

    func startRecording(width: Int, height: Int, codec: RecordCodec) {
        lock.lock()
        guard !isRecording else {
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
                    AVVideoColorPrimariesKey: AVVideoColorPrimaries_SMPTE_C,
                    AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                    AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_601_4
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
                return
            }
            w.add(vIn)

            // Optional real-time mic audio capture (gracefully degrades to video-only if mic unavailable)
            var aIn: AVAssetWriterInput? = nil
            var engineToStart: AVAudioEngine? = nil
            var audioEnabled = false
            if includeMicAudio {
                let perm = AVAudioSession.sharedInstance().recordPermission
                if perm == .granted || perm == .undetermined {
                    do {
                        let session = AVAudioSession.sharedInstance()
                        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth, .mixWithOthers])
                        try session.setActive(true)
                        let eng = AVAudioEngine()
                        let inNode = eng.inputNode
                        let hwFmt = inNode.outputFormat(forBus: 0)
                        if hwFmt.sampleRate > 0 && hwFmt.channelCount > 0 {
                            let aSettings: [String: Any] = [
                                AVFormatIDKey: kAudioFormatMPEG4AAC,
                                AVSampleRateKey: hwFmt.sampleRate,
                                AVNumberOfChannelsKey: min(2, Int(hwFmt.channelCount)),
                                AVEncoderBitRateKey: 192_000
                            ]
                            let candidateAudio = AVAssetWriterInput(mediaType: .audio, outputSettings: aSettings)
                            candidateAudio.expectsMediaDataInRealTime = true
                            if w.canAdd(candidateAudio) {
                                w.add(candidateAudio)
                                aIn = candidateAudio
                                engineToStart = eng
                                audioEnabled = true
                            }
                        }
                    } catch {
                        print("[MasterRecorder] Mic audio setup skipped (video-only): \(error)")
                    }
                }
            }

            w.startWriting()
            w.startSession(atSourceTime: .zero)

            self.writer = w
            self.videoInput = vIn
            self.audioInput = aIn
            self.adaptor = ad
            self.currentURL = url
            self.startWallTime = 0
            self.lastVideoPtsTicks = -1
            self.lastAudioPtsTicks = -1
            self.hasAudioTrack = audioEnabled
            self.audioEngine = engineToStart
            lock.unlock()

            // Start AVAudioEngine tap outside lock so audio callbacks never deadlock
            if let eng = engineToStart {
                let inNode = eng.inputNode
                let tapFmt = inNode.outputFormat(forBus: 0)
                inNode.installTap(onBus: 0, bufferSize: 1024, format: tapFmt) { [weak self] pcmBuf, _ in
                    self?.appendAudio(pcmBuffer: pcmBuf)
                }
                do {
                    try eng.start()
                } catch {
                    inNode.removeTap(onBus: 0)
                    print("[MasterRecorder] AVAudioEngine start failed (recording video-only): \(error)")
                }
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

    /// Appends one processed field using real-time wall-clock PTS (with `fieldOffset = 0` or `1`
    /// for Top/Bottom field spacing) so recordings ALWAYS play at exact 1.00x real-time speed!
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

    private func appendAudio(pcmBuffer: AVAudioPCMBuffer) {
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
        let pts = CMTime(value: ticks, timescale: 60000)

        guard let sb = Self.makeAudioSampleBuffer(from: pcmBuffer, pts: pts) else { return }
        aIn.append(sb)
    }

    private static func makeAudioSampleBuffer(from buffer: AVAudioPCMBuffer, pts: CMTime) -> CMSampleBuffer? {
        let frameCount = CMItemCount(buffer.frameLength)
        guard frameCount > 0 else { return nil }
        var fmtDesc: CMAudioFormatDescription?
        let status1 = CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            asbd: buffer.format.streamDescription,
            layoutSize: 0,
            layout: nil,
            magicCookieSize: 0,
            magicCookie: nil,
            extensions: nil,
            formatDescriptionOut: &fmtDesc
        )
        guard status1 == noErr, let desc = fmtDesc else { return nil }

        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: CMTimeScale(buffer.format.sampleRate)),
            presentationTimeStamp: pts,
            decodeTimeStamp: .invalid
        )
        var sb: CMSampleBuffer?
        let status2 = CMSampleBufferCreate(
            allocator: kCFAllocatorDefault,
            dataBuffer: nil,
            dataReady: false,
            makeDataReadyCallback: nil,
            makeDataReadyRefcon: nil,
            formatDescription: desc,
            sampleCount: frameCount,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 0,
            sampleSizeArray: nil,
            sampleBufferOut: &sb
        )
        guard status2 == noErr, let sampleBuffer = sb else { return nil }
        let status3 = CMSampleBufferSetDataBufferFromAudioBufferList(
            sampleBuffer,
            blockBufferAllocator: kCFAllocatorDefault,
            blockBufferMemoryAllocator: kCFAllocatorDefault,
            flags: 0,
            bufferList: buffer.audioBufferList
        )
        return (status3 == noErr) ? sampleBuffer : nil
    }

    func stopRecording() {
        lock.lock()
        guard let w = writer, let vIn = videoInput, let url = currentURL else {
            lock.unlock()
            return
        }
        let aIn = audioInput
        let eng = audioEngine
        writer = nil
        videoInput = nil
        audioInput = nil
        adaptor = nil
        audioEngine = nil
        hasAudioTrack = false
        lock.unlock()

        if let eng = eng {
            eng.inputNode.removeTap(onBus: 0)
            eng.stop()
        }

        DispatchQueue.main.async {
            self.isRecording = false
            self.timer?.invalidate()
            self.timer = nil
            self.statusMessage = "FINALIZING CLIP..."
        }

        vIn.markAsFinished()
        aIn?.markAsFinished()
        w.finishWriting { [weak self] in
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { auth in
                guard auth == .authorized || auth == .limited else {
                    DispatchQueue.main.async {
                        self?.statusMessage = "SAVED IN FILES: \(url.lastPathComponent)"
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
                            self?.statusMessage = "SAVED IN FILES (\(err?.localizedDescription ?? "Photos err"))"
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
