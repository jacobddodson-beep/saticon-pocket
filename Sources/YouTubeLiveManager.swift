import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import QuartzCore
import VideoToolbox
#if canImport(HaishinKit)
import HaishinKit
#endif

/// Streams our processed 1920x1080p59.94 (or 1440x1080p59.94) CVPixelBuffers simultaneously
/// to YouTube Live RTMP (`rtmp://a.rtmp.youtube.com/live2/<streamKey>`) over 5G / Wi-Fi
/// while USB-C Ethernet ingests the VRD-MC3!
final class YouTubeLiveManager: NSObject, ObservableObject {
    @Published var isStreaming: Bool = false
    @Published var statusText: String = "Offline"
    @Published var rtmpURL: String = "rtmp://a.rtmp.youtube.com/live2"
    @Published var streamKey: String = ""
    @Published var bitrateMbps: Double = 9.0
    @Published var includeMicAudio: Bool = true {
        didSet {
            lock.lock()
            micAudioActive = includeMicAudio
            lock.unlock()
            onMicAudioToggleWhileStreaming?(includeMicAudio)
        }
    }

    /// Fires when the user toggles Stream Mic Audio so SaticonStudioModel acquires/releases `"stream"` cleanly!
    var onMicAudioToggleWhileStreaming: ((Bool) -> Void)?

    private let lock = NSLock()
    private var streamingActive: Bool = false
    private var micAudioActive: Bool = true
    private var activeURL: String = ""
    private var activeKey: String = ""
    private var activeWidth: Int = 1920
    private var activeHeight: Int = 1080
    private var reconnectAttempts: Int = 0
    private var reconnectWorkItem: DispatchWorkItem?

    private var startWallTime: CFTimeInterval = 0
    private var lastPtsTicks: Int64 = -1
    private var audioAnchorWallSet: Bool = false
    private var audioSampleCursor: Int64 = 0
    private var audioSampleRate: Int32 = 48000
    private var cachedFmtDesc: CMVideoFormatDescription?
    private var cachedFmtW: Int = 0
    private var cachedFmtH: Int = 0

    #if canImport(HaishinKit)
    private var connection: RTMPConnection?
    private var stream: RTMPStream?
    #endif

    deinit {
        stopStream()
    }

    func startStream(width: Int, height: Int) {
        let key = streamKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let url = rtmpURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else {
            DispatchQueue.main.async { self.statusText = "Enter your YouTube Stream Key first!" }
            return
        }
        guard !url.isEmpty else {
            DispatchQueue.main.async { self.statusText = "Enter your RTMP Server URL first!" }
            return
        }

        // Cleanly tear down any prior connection first so repeated starts never leak sockets!
        lock.lock()
        let already = streamingActive
        lock.unlock()
        if already {
            stopStream()
        }

        #if canImport(HaishinKit)
        let conn = RTMPConnection()
        let st = RTMPStream(connection: conn)
        st.videoSettings = VideoCodecSettings(
            videoSize: CGSize(width: width, height: height),
            bitRate: Int(bitrateMbps * 1_000_000),
            profileLevel: kVTProfileLevel_H264_High_AutoLevel as String,
            maxKeyFrameIntervalDuration: 2
        )
        st.audioSettings = AudioCodecSettings(bitRate: 192_000)
        st.frameRate = 59.94

        conn.addEventListener(.rtmpStatus, selector: #selector(handleRTMPStatus(_:)), observer: self)
        conn.addEventListener(.ioError, selector: #selector(handleRTMPIOError(_:)), observer: self)
        st.addEventListener(.rtmpStatus, selector: #selector(handleRTMPStatus(_:)), observer: self)

        lock.lock()
        self.connection = conn
        self.stream = st
        self.activeURL = url
        self.activeKey = key
        self.activeWidth = width
        self.activeHeight = height
        self.reconnectAttempts = 0
        self.reconnectWorkItem?.cancel()
        self.reconnectWorkItem = nil
        self.startWallTime = 0
        self.lastPtsTicks = -1
        self.audioAnchorWallSet = false
        self.audioSampleCursor = 0
        self.audioSampleRate = 48000
        self.cachedFmtDesc = nil
        self.cachedFmtW = 0
        self.cachedFmtH = 0
        self.streamingActive = true
        lock.unlock()

        DispatchQueue.main.async {
            self.isStreaming = true
            self.statusText = "CONNECTING TO YOUTUBE (\(width)×\(height) @ 59.94p)..."
        }
        conn.connect(url)
        #else
        DispatchQueue.main.async {
            self.statusText = "HaishinKit SPM package required for RTMP push"
        }
        #endif
    }

    #if canImport(HaishinKit)
    @objc private func handleRTMPStatus(_ notification: Notification) {
        let e = Event.from(notification)
        guard let data = e.data as? ASObject,
              let code = data["code"] as? String else { return }

        switch code {
        case RTMPConnection.Code.connectSuccess.rawValue:
            lock.lock()
            let st = stream
            let key = activeKey
            let active = streamingActive
            reconnectAttempts = 0
            lock.unlock()
            guard active, let st = st else { return }
            st.publish(key)
            DispatchQueue.main.async {
                self.statusText = "HANDSHAKE OK • PUBLISHING..."
            }

        case RTMPStream.Code.publishStart.rawValue:
            lock.lock()
            let w = activeWidth
            let h = activeHeight
            lock.unlock()
            DispatchQueue.main.async {
                self.statusText = "● LIVE ON YOUTUBE (\(w)×\(h) @ 59.94p, \(Int(self.bitrateMbps)) Mbps)"
            }

        case RTMPStream.Code.publishBadName.rawValue,
             RTMPConnection.Code.connectRejected.rawValue:
            DispatchQueue.main.async {
                self.statusText = "RTMP REJECTED — CHECK STREAM KEY"
                self.stopStream(preserveStatus: true)
            }

        case RTMPConnection.Code.connectFailed.rawValue,
             RTMPConnection.Code.connectClosed.rawValue:
            scheduleReconnectIfStillLive(reason: code)

        default:
            break
        }
    }

    @objc private func handleRTMPIOError(_ notification: Notification) {
        scheduleReconnectIfStillLive(reason: "Network I/O drop")
    }

    private func scheduleReconnectIfStillLive(reason: String) {
        lock.lock()
        guard streamingActive else {
            lock.unlock()
            return
        }
        reconnectAttempts += 1
        let attempt = reconnectAttempts
        let maxAttempts = 5
        let url = activeURL
        let conn = connection
        reconnectWorkItem?.cancel()

        if attempt > maxAttempts {
            lock.unlock()
            DispatchQueue.main.async {
                self.statusText = "STREAM DROPPED (\(reason)) — TAP GO LIVE TO RETRY"
                self.stopStream(preserveStatus: true)
            }
            return
        }

        let delay = min(10.0, Double(attempt) * 2.0)
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            self.lock.lock()
            let stillLive = self.streamingActive
            self.lock.unlock()
            guard stillLive else { return }
            conn?.connect(url)
        }
        reconnectWorkItem = work
        lock.unlock()

        DispatchQueue.main.async {
            self.statusText = "RECONNECTING (\(attempt)/\(maxAttempts))..."
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + delay, execute: work)
    }
    #endif

    func append(pixelBuffer: CVPixelBuffer, fieldOffset: Int = 0) {
        #if canImport(HaishinKit)
        lock.lock()
        guard streamingActive, let st = stream else {
            lock.unlock()
            return
        }
        let pbW = CVPixelBufferGetWidth(pixelBuffer)
        let pbH = CVPixelBufferGetHeight(pixelBuffer)
        if cachedFmtDesc == nil || cachedFmtW != pbW || cachedFmtH != pbH {
            var newDesc: CMVideoFormatDescription?
            guard CMVideoFormatDescriptionCreateForImageBuffer(
                allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer, formatDescriptionOut: &newDesc
            ) == noErr, let created = newDesc else {
                lock.unlock()
                return
            }
            cachedFmtDesc = created
            cachedFmtW = pbW
            cachedFmtH = pbH
        }
        guard let desc = cachedFmtDesc else {
            lock.unlock()
            return
        }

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
        lock.unlock()

        let pts = CMTime(value: ticks, timescale: 60000)
        let dur = CMTime(value: 1001, timescale: 60000)
        var timing = CMSampleTimingInfo(duration: dur, presentationTimeStamp: pts, decodeTimeStamp: .invalid)
        var sb: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: pixelBuffer,
            formatDescription: desc,
            sampleTiming: &timing,
            sampleBufferOut: &sb
        ) == noErr, let sampleBuffer = sb else { return }

        // NEVER hold lock across HaishinKit st.append (eliminates audio/video lock contention!)
        st.append(sampleBuffer)
        #endif
    }

    /// Appends mastered 48 kHz broadcast PCM audio with exact per-sample duration (1/fs)
    /// and a drift-locked continuous sample clock (zero AAC overlap/crackling on YouTube!).
    func appendAudio(sampleBuffer: CMSampleBuffer) {
        #if canImport(HaishinKit)
        lock.lock()
        guard streamingActive, micAudioActive, startWallTime > 0, let st = stream else {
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
            let maxDrift = Int64(fs) * 120 / 1000
            if wallSamples - audioSampleCursor > maxDrift {
                audioSampleCursor = wallSamples
            }
        }

        let pts = CMTime(value: audioSampleCursor, timescale: fs)
        audioSampleCursor += numSamples
        lock.unlock()

        // CRITICAL: For Linear PCM CMSampleBuffer with sampleTimingEntryCount == 1,
        // duration MUST be the per-sample duration (1 / fs), NOT the total buffer duration!
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: fs),
            presentationTimeStamp: pts,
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
            st.append(outBuf)
        }
        #endif
    }

    func stopStream(preserveStatus: Bool = false) {
        lock.lock()
        streamingActive = false
        reconnectWorkItem?.cancel()
        reconnectWorkItem = nil
        #if canImport(HaishinKit)
        let oldStream = stream
        let oldConn = connection
        stream = nil
        connection = nil
        #endif
        lock.unlock()

        #if canImport(HaishinKit)
        // Close outside lock to guarantee zero deadlock with synchronous RTMP status callbacks!
        oldStream?.removeEventListener(.rtmpStatus, selector: #selector(handleRTMPStatus(_:)), observer: self)
        oldConn?.removeEventListener(.rtmpStatus, selector: #selector(handleRTMPStatus(_:)), observer: self)
        oldConn?.removeEventListener(.ioError, selector: #selector(handleRTMPIOError(_:)), observer: self)
        oldStream?.close()
        oldConn?.close()
        #endif

        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.isStreaming = false
            if !preserveStatus {
                self.statusText = "Stream ended"
            }
        }
    }
}
