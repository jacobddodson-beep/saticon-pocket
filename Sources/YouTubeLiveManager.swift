import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import QuartzCore
import VideoToolbox
#if canImport(HaishinKit)
import HaishinKit
#endif

/// Streams our processed 1440x1080p59.94 (or 1920x1080p59.94 pillarbox) CVPixelBuffers
/// simultaneously to YouTube Live RTMP (`rtmp://a.rtmp.youtube.com/live2/<streamKey>`)
/// over 5G / Wi-Fi while USB-C Ethernet ingests the VRD-MC3!
final class YouTubeLiveManager: ObservableObject {
    @Published var isStreaming: Bool = false
    @Published var statusText: String = "Offline"
    @Published var rtmpURL: String = "rtmp://a.rtmp.youtube.com/live2"
    @Published var streamKey: String = ""
    @Published var bitrateMbps: Double = 9.0
    @Published var includeMicAudio: Bool = true

    private var startWallTime: CFTimeInterval = 0
    private var lastPtsTicks: Int64 = -1
    private var lastAudioPtsTicks: Int64 = -1
    private var cachedFmtDesc: CMVideoFormatDescription?
    private var cachedFmtW: Int = 0
    private var cachedFmtH: Int = 0
    private let lock = NSLock()
    #if canImport(HaishinKit)
    private var connection: RTMPConnection?
    private var stream: RTMPStream?
    #endif

    func startStream(width: Int, height: Int) {
        let key = streamKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else {
            statusText = "Enter your YouTube Stream Key first!"
            return
        }
        #if canImport(HaishinKit)
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth, .allowBluetoothA2DP, .mixWithOthers])
            try session.setActive(true)
        } catch {}

        let conn = RTMPConnection()
        let st = RTMPStream(connection: conn)
        st.videoSettings = VideoCodecSettings(
            videoSize: CGSize(width: width, height: height),
            bitRate: Int(bitrateMbps * 1_000_000),
            profileLevel: kVTProfileLevel_H264_High_AutoLevel as String,
            maxKeyFrameIntervalDuration: 2
        )
        st.audioSettings = AudioCodecSettings(bitRate: 128_000)
        st.frameRate = 59.94

        lock.lock()
        self.connection = conn
        self.stream = st
        self.startWallTime = 0
        self.lastPtsTicks = -1
        self.lastAudioPtsTicks = -1
        self.isStreaming = true
        lock.unlock()

        conn.connect(rtmpURL)
        st.publish(key)
        statusText = "LIVE -> YouTube (\(width)x\(height) @ 59.94p, \(Int(bitrateMbps)) Mbps)"
        #else
        statusText = "HaishinKit SPM package required for RTMP push"
        #endif
    }

    func append(pixelBuffer: CVPixelBuffer, fieldOffset: Int = 0) {
        lock.lock()
        defer { lock.unlock() }
        guard isStreaming else { return }
        #if canImport(HaishinKit)
        guard let st = stream else { return }
        let pbW = CVPixelBufferGetWidth(pixelBuffer)
        let pbH = CVPixelBufferGetHeight(pixelBuffer)
        if cachedFmtDesc == nil || cachedFmtW != pbW || cachedFmtH != pbH {
            var newDesc: CMVideoFormatDescription?
            guard CMVideoFormatDescriptionCreateForImageBuffer(
                allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer, formatDescriptionOut: &newDesc
            ) == noErr, let created = newDesc else { return }
            cachedFmtDesc = created
            cachedFmtW = pbW
            cachedFmtH = pbH
        }
        guard let desc = cachedFmtDesc else { return }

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
        st.append(sampleBuffer)
        #endif
    }

    /// Appends mastered 48 kHz broadcast PCM audio from BroadcastAudioEngine synced to YouTube video wall-clock PTS!
    func appendAudio(sampleBuffer: CMSampleBuffer) {
        lock.lock()
        defer { lock.unlock() }
        guard isStreaming, includeMicAudio, startWallTime > 0 else { return }
        #if canImport(HaishinKit)
        guard let st = stream else { return }
        let now = CACurrentMediaTime()
        let elapsed = max(0.0, now - startWallTime)
        var ticks = Int64(llround(elapsed * 60000.0))
        if ticks <= lastAudioPtsTicks {
            ticks = lastAudioPtsTicks + 1
        }
        lastAudioPtsTicks = ticks
        let pts = CMTime(value: ticks, timescale: 60000)
        var timing = CMSampleTimingInfo(
            duration: CMSampleBufferGetDuration(sampleBuffer),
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

    func stopStream() {
        lock.lock()
        isStreaming = false
        #if canImport(HaishinKit)
        stream?.close()
        connection?.close()
        stream = nil
        connection = nil
        #endif
        lock.unlock()
        DispatchQueue.main.async {
            self.statusText = "Stream ended"
        }
    }
}
