# Saticon Deep Codebase Audit & Hardening Log

**Project:** `Saticon` (`ios/SaticonPocket`) — Real-time 59.94p live NTSC/MPEG-2 USB-C Ethernet ingest, Metal GPU + CoreML A19 Pro SPAN restoration, 48 kHz Broadcast Audio DSP, RTMP YouTube Live broadcast, internal 1440×1080/1920×1080 recording, multi-tab In-Universe Browser, AI Broadcast Director, and pure celesta bell SFX.

**Audit Philosophy:** Do NOT trust prior fixes or assumptions. Read every source file end-to-end across multiple adversarial passes, hunting for silent bugs, race conditions, deadlocks, memory leaks, A/V sync drift, frame drops, visual artifacts, audio glitches/silence, streaming failures, recording crashes, and UI/UX regressions that defeat, derail, or degrade the core purpose of Saticon.

---

## Pass 1 — Video Ingest, MPEG-2 Decode, Metal Pipeline, CoreML SPAN, LUT & Preview

### [P1-1] CRITICAL — GPU Texture Use-After-Free & Unflushed `CVMetalTextureCache` in Viewfinder
- **File:** `Sources/MetalPreviewView.swift` (lines 82–118)
- **Defect:** `cvTex` (`CVMetalTexture`) is dropped immediately after `cmd.commit()` while the GPU is still rasterizing the quad, and `CVMetalTextureCacheFlush(cache, 0)` is NEVER called. Over long livestreams this risks IOSurface exhaustion/flicker and `CVPixelBufferPool` starvation.
- **Fix:** Capture `cvTex` and `pb` inside `cmd.addCompletedHandler` so they stay alive until GPU completion, and flush `textureCache` every 60 draws.

### [P1-2] CRITICAL — Per-Sample Zero-Crossing Audio Distortion in MPEG-2 Stereo Downmix
- **File:** `Sources/MPEG2DecoderBridge.m` (lines 88, 101, 116, 130, 145, 159)
- **Defect:** `(fabsf(r) < 0.0005f) ? l : ((fabsf(l) < 0.0005f) ? r : (l + r) * 0.7071f)` runs *per sample*. Every time L or R crosses zero (hundreds/thousands of times per second on normal stereo/dual-mono speech), output gain jumps abruptly by 3 dB, injecting harsh buzz/distortion.
- **Fix:** Measure peak amplitude across the entire `AVFrame` (`maxL`, `maxR`) first, and choose L-only / R-only / `(l + r) * 0.7071f` consistently for the whole frame (with smooth cross-frame state).

### [P1-3] HIGH — MPEG-2 Decoder Missing `AVIOInterruptCB`, Format Guard, & Signal-Loss Reset
- **Files:** `Sources/MPEG2DecoderBridge.m` (lines 185–293), `Sources/MPEG2UDPReceiver.swift` (lines 25–77, 113–135)
- **Defect:**
  1. `stop()` never interrupts blocking `avformat_open_input` / `av_read_frame` (no `interrupt_callback`), causing multi-second shutdown hangs.
  2. `frame->format` is not verified as `AV_PIX_FMT_YUV420P`/`YUVJ420P` before reading `data[1]`/`data[2]` at `360×240` (out-of-bounds crash if format changes).
  3. `MPEG2UDPReceiver` NEVER resets `isReceivingLive = false` or `fps = 0` when the VRD-MC3 cable is unplugged (HUD stays frozen at `59.9p` forever), and `demoMode` / `fpsCounter` have unlocked cross-thread races.
- **Fix:** Add `AVIOInterruptCB` bound to `weakSelf.running`, verify YUV420P format, add a 2.0s signal-loss watchdog resetting `fps = 0` & `isReceivingLive = false`, and synchronize `demoMode`/`fpsCounter` with an `NSLock`.

### [P1-4] CRITICAL — `SPANCoreMLEngine` Main-Thread Blocking `init()` + Data Races on Stats & Target Switching
- **File:** `Sources/SPANCoreMLEngine.swift` (lines 44–55, 85–93, 134–166)
- **Defect:**
  1. `init()` synchronously loads/compiles `SPAN2xLiveAction.mlmodelc` on the main thread at app launch (0.5–3s cold hang / Watchdog kill risk).
  2. `isReady`, `statusLabel`, `computeLabel`, `avgInferenceMs`, `lastInferenceMs` are mutated under `lock` but read unlocked across threads (String ARC race!).
  3. Rapidly tapping `ANE`/`GPU`/`ALL` spawns competing concurrent `DispatchQueue.global` loads that can finish out-of-order.
  4. `opt.outputBackings = [:]` mutates shared `predOptions[idx]` unsafely.
- **Fix:** Load initial model asynchronously on a dedicated serial `loadQueue` with a generation counter, add thread-safe `snapshotStats()` getter, and avoid mutating shared `MLPredictionOptions`.

### [P1-5] CRITICAL — 4 Concurrent GPU/CPU Races & Unflushed `CVMetalTextureCache` in `MetalSaticonEngine`
- **File:** `Sources/MetalSaticonEngine.swift` (lines 126–142, 231–256, 260–355, 654–751)
- **Defect:**
  1. `browserTex.replace(...)` and `subtitleTex.replace(...)` overwrite textures while the GPU is actively reading them (torn on-air frames), and `browserRawScratch` is unsynchronized.
  2. `updateSubtitleOverlay` renders `1440×240` `UIGraphicsImageRenderer` bitmaps synchronously on the Main Thread up to 10×/sec during live speech.
  3. `self.lut` is written on Main Thread and read unlocked on `renderQueue`.
  4. `CVMetalTextureCacheFlush(cache, 0)` is NEVER called despite creating ~120–150 `CVMetalTexture` objects/sec.
  5. Switching from `Async 60p` -> `Sync 30p`/`Force 60p` while `neuralQueue` is mid-inference races on `spanInPBs[0]` / `outputPBs[0]`.
  6. `asyncNeuralHz` is read unlocked off `neuralQueue`.
- **Fix:** Double-buffer `browserTex[2]` and `subtitleTex[2]`, rasterize subtitles off-main on a dedicated serial queue, lock `lut`, flush `textureCache` every 60 frames, drain `neuralQueue` before sync SPAN execution, and lock `currentAsyncNeuralHz()`.

### [P1-6] CRITICAL — `.rgba32Float` 3D LUT Texture Violates Apple GPU Hardware Trilinear Filtering
- **File:** `Sources/CubeLUTLoader.swift` (line 78)
- **Defect:** Apple iOS GPUs do NOT support hardware `filter::linear` on `.rgba32Float` 3D textures (causes nearest-neighbor color banding or Metal validation failure).
- **Fix:** Pack `.cube` 3D LUT into `.rgba16Float` (IEEE 754 `Float16`), guaranteeing native hardware trilinear filtering on all Apple GPUs at half the memory bandwidth.

### [P1-7] HIGH — GPU Shader Redundancies in Pass 1, Pass 3, and Pass 5
- **File:** `Sources/SaticonMetalShaders.metal` (lines 150–155, 345–363, 712–850)
- **Defect:**
  1. `pass5_os_compositor` computes the entire animated conservatory + 8-mote `exp()`/`sin()` loop for all 2,073,600 pixels *before* overwriting ~85% of the screen with opaque `tubeRect` and `webOuter` (~1 billion wasted `exp()` calls/sec!).
  2. `pass1_comb3d` executes 30 `bp15` reads/px even when both `comb3d` and `edgeNotch` are 0.
  3. `deintSample` re-reads identical diagonal corner pixels twice inside the `if`/`else if`.
  4. Unused dead `sinc()`/`lanczos3()` helpers remain.
- **Fix:** Compute `tubeRect`/`webOuter` first in Pass 5 and skip backdrop/mote math on opaque pixels (also add `mode == 4` Full-Tube Conservatory for seamless YouTube Live pre-stream static reveal + mid-stream `PRIVATE ↔ TUBE+WEB` switching!), gate `bp15`, cache diagonal taps in `deintSample`, and remove dead functions.

---

## Pass 2 — Audio DSP, SFX, Recording & YouTube Live Streaming

### [P2-1] CRITICAL — Infinite 1 Hz Reload Loop in `YouTubeChatWebView`
- **File:** `Sources/YouTubeChatPanel.swift` (lines 41–45)
- **Defect:** `updateUIView` compares `web.url?.absoluteString != url.absoluteString`. Because YouTube redirects live chat URLs, every 1 Hz `renderFps` update forces a full page reload, making Live Chat completely unusable.
- **Fix:** Track `lastRequestedVideoID` in a `Coordinator` and only reload when `videoIDOrURL` actually changes.

### [P2-2] CRITICAL — Wall-Clock Audio PTS Jitter/Overlap Causing AAC Crackling & Drift
- **Files:** `Sources/MasterRecorder.swift` (lines 203–226), `Sources/YouTubeLiveManager.swift` (lines 126–148)
- **Defect:** Re-stamping every 1024-sample audio buffer with raw `CACurrentMediaTime()` introduces ±1–4 ms OS jitter (creating overlapping audio timestamps or 1/60000s clamped spikes on bursts), corrupting AAC encoding in recordings and YouTube streams.
- **Fix:** Anchor the first audio buffer to wall-clock `(now - startWallTime) * 48000`, then advance strictly by exact `numSamples` at timescale `48000` (with drift resync only if error > 120 ms).

### [P2-3] HIGH — `YouTubeLiveManager` Silent Connection Failure, Deadlock Risk on `stopStream()`, & Main-Thread Session Reset
- **File:** `Sources/YouTubeLiveManager.swift` (lines 34–73, 152–165)
- **Defect:**
  1. Zero RTMP status/error callbacks — rejected keys or dropped 5G still display `"LIVE -> YouTube"` forever.
  2. `stream?.close(); connection?.close()` called while holding `lock` (deadlock risk).
  3. Main-thread synchronous `AVAudioSession.setCategory` call conflicts with `BroadcastAudioEngine`/`SaticonSFXEngine`.
  4. `@Published isStreaming` mutated/read across threads.
- **Fix:** Add HaishinKit RTMP status/error listener updating real connection state, close stream/connection outside `lock`, use atomic private `_isStreaming` flag, bump audio bitrate to 192 kbps, and avoid redundant main-thread `AVAudioSession` churn.

### [P2-4] HIGH — `MasterRecorder` Resolution Mismatch & Double-Start Race
- **File:** `Sources/MasterRecorder.swift` (lines 37–60, 175–193)
- **Defect:** Appending mismatched `CVPixelBuffer` dimensions (e.g., flipping `PRIVATE ↔ TUBE+WEB` mid-recording) fails `AVAssetWriter`; tapping REC twice during permission prompt can double-start.
- **Fix:** Guard `isStarting` under `lock`, verify `CVPixelBufferGetWidth/Height == recordingWidth/Height`, and lock output resolution in `SaticonStudioModel` while recording/streaming.

### [P2-5] CRITICAL — Per-Sample Zero-Crossing Distortion in Stereo USB Mic Sum
- **File:** `Sources/BroadcastAudioEngine.swift` (line 813)
- **Defect:** Exact same per-sample `(abs(r) < 0.0005)` 3 dB jump distortion as `MPEG2DecoderBridge.m` on stereo USB interfaces (iRig Pre 2 / Scarlett).
- **Fix:** Buffer-level peak channel detection (`peakL`/`peakR`) with hysteresis so gain never jumps on waveform zero-crossings.

### [P2-6] CRITICAL — Permanent Mic Consumer Leak in `learnRoomNoise()`
- **File:** `Sources/BroadcastAudioEngine.swift` (lines 515–521)
- **Defect:** `acquireConsumer("monitor")` is called, but `releaseConsumer("monitor")` is NEVER called anywhere — keeping the microphone & `AVCaptureSession` running forever after one tap.
- **Fix:** Auto-release `"monitor"` as soon as `denoiser.isLearning` finishes (plus a safety timeout).

### [P2-7] HIGH — Non-Interleaved Multi-Channel USB Audio Drops Ch2 & Missing Bounds Checks
- **File:** `Sources/BroadcastAudioEngine.swift` (lines 772–818)
- **Defect:** Non-interleaved stereo USB devices only read buffer 0 (Ch1), silently dropping Ch2, and raw pointer indexing lacked byte-length bounds checks.
- **Fix:** Use `CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer` with explicit byte-count bounds clamping to safely handle both interleaved and non-interleaved 1/2-ch PCM.

### [P2-8] HIGH — `SpectralDenoiser` DC/Nyquist Bin-0 Bug, Stale OLA Burst, & Sample-Rate Filter Drift
- **File:** `Sources/BroadcastAudioEngine.swift` (lines 148–313, 584–598, 660–691)
- **Defect:**
  1. `vDSP_fft_zrip` packs DC in `realp[0]` and Nyquist in `imagp[0]` — treating bin 0 as a complex pair couples DC and Nyquist.
  2. Toggling denoiser off/on leaves stale audio in `outFifo`/`olaBuf`, causing a 10.67 ms ghost click on re-enable.
  3. Changing hardware sample rate (44.1 ↔ 48 kHz) never updates `thumpLowBP`, `thumpMidBP`, `exciterBP`, `exciterOutHP`, or `deEssBP` because `filtersInitialized` is already `true`.
  4. `startCapture()` unconditionally calls `AVAudioSession.setCategory` even when already configured, risking SFX glitches.
- **Fix:** Handle bin 0 DC/Nyquist separately, reset OLA ring when denoiser re-engages, recompute ALL biquads whenever `abs(fs - currentSampleRate) >= 1.0`, and skip redundant `setCategory` calls.

---

## Pass 3 — Browser, AI Director, VRD Hardware Link & SwiftUI Architecture

### [P3-1] CRITICAL — Infinite 0.4s Speech Recognition Restart Storm + Data Races in `BroadcastDirectorEngine`
- **File:** `Sources/BroadcastDirectorEngine.swift` (lines 205–248, 436, 506–523)
- **Defect:**
  1. Cancelling the previous `SFSpeechRecognitionTask` on the 50s refresh triggers its completion callback with an error → schedules another `beginRecognitionSession()` 0.4s later → cancels the new task → infinite 0.4s restart loop!
  2. `analyzeWithGemini` calls `wasRecentlyShown(q)` on a `URLSession` background thread while main thread mutates `recentQueries`.
  3. PubChem fallback to Wikimedia resets `isResolvingCue = false` before Wikimedia starts.
  4. Missing `deinit` cleanup for timers and recognition tasks.
- **Fix:** Add `sessionGeneration: UInt64` so stale/cancelled task callbacks are strictly ignored; serialize `recentQueries` on main thread; keep `isResolvingCue = true` through PubChem→Wikimedia fallback; add `deinit`.

### [P3-2] HIGH — `InUniverseBrowserModel` State Mutation in Getter, Offscreen Snapshot Waste, & Missing `deinit`
- **File:** `Sources/InUniverseBrowser.swift` (lines 383–499)
- **Defect:**
  1. `activeTab` getter mutates `@Published tabs` & `activeTabIndex` (unsafe during SwiftUI body evaluation).
  2. `captureOnce()` snapshots detached `WKWebView`s (`wv.window == nil`) every 85ms, wasting WebKit IPC.
  3. Missing `deinit` invalidating `captureTimer`.
- **Fix:** Make `activeTab` pure read-only, skip snapshots when `wv.window == nil` (with timeout safeguard so `isSnapshotting` can never stick), and add `deinit`.

### [P3-3] MEDIUM — `VRDHardwareController` Main-Thread `sendto()` & Unsynchronized `sockFd`
- **File:** `Sources/VRDHardwareController.swift` (lines 31–41, 80–123)
- **Defect:** `sendto()` runs synchronously on main thread from slider drags and races with `deinit` closing `sockFd`.
- **Fix:** Dispatch all `sendto()` and `close(sockFd)` cleanly on serial `netQueue` and use a `DispatchSourceTimer` on `netQueue`.

### [P3-4] CRITICAL — Torn `SaticonUniforms` Struct & Unlocked Cross-Thread Reads in `drainRenderLoop()`
- **File:** `Sources/ContentView.swift` (lines 279–307)
- **Defect:** `renderQueue` reads 132-byte `self.uniforms` and 6 other `@Published` properties directly without locking while main thread mutates them.
- **Fix:** Lock-protected `RenderStateSnapshot` struct synchronized via `stateLock` on every mutation.

### [P3-5] CRITICAL — Mid-Stream Resolution Crash (`1440×1080` → `1920×1080`) & Missing YouTube Pre-Stream Corner Static Reveal in Default `PRIVATE` Mode!
- **Files:** `Sources/ContentView.swift` (lines 177–179, 281–286, 360–411), `Sources/MetalSaticonEngine.swift` (lines 425–446), `Sources/SaticonMetalShaders.metal` (lines 675–855)
- **Defect:**
  1. Starting a YouTube stream in default `PRIVATE` (`tubeOnly`) configures RTMP & Auto-Record for `1440×1080`, AND skips `pass5_os_compositor` completely — so YouTube viewers **NEVER see the pre-stream zero-box botanical conservatory or corner-stretching CRT static reveal!**
  2. Flipping to `TUBE+WEB` mid-stream suddenly switches Metal output to `1920×1080`, breaking `AVAssetWriter` and causing a resolution jump in RTMP!
- **Fix:** Add `pass5_os_compositor` **`mode == 4` (Full-Tube Conservatory)**: whenever YouTube Live is streaming (or recording in 16:9 / ON-AIR) while `broadcastMode == .tubeOnly`, output a rock-solid `1920×1080` canvas with the full-height centered 4:3 Saticon tube inside the living botanical conservatory — giving YouTube viewers the exact pre-stream zero-box → corner-stretch CRT static grow-out AND seamless zero-glitch `PRIVATE ↔ TUBE+WEB ↔ WEB+PIP ↔ SPLIT` switching mid-stream! Keep standalone offline `PRIVATE` 4:3 recordings at native `1440×1080` (and lock recording resolution until stopped).

### [P3-6] MEDIUM — Portrait `CopperSplitHandle` Cumulative Drag Slam Bug & Empty-Key `GO LIVE` Bug
- **File:** `Sources/ContentView.swift` (lines 1421–1429, 1727)
- **Defect:**
  1. Adding cumulative `g.translation.height` to `portraitFeedRatio` on every drag tick slams the split divider instantly to min/max after 3px of movement.
  2. Tapping `GO LIVE` in Portrait with an empty stream key calls `selectModule(.cast)` without setting `liveTab = .cam; camSubOpen = true`, so the Cast blade fails to open in default `SATICON` mode!
- **Fix:** Track `dragStartPortraitRatio` for smooth 1:1 split dragging, and fix the `GO LIVE` empty-key callback to open `CAM -> REC` properly in both `.live` and `.rig` modes.

### [P3-7] MEDIUM — Missing `UIBackgroundModes: [audio]` in `Info.plist`
- **File:** `Info.plist`
- **Defect:** Brief app switches or phone calls/overlays during a live stream immediately suspend live audio capture and RTMP push.
- **Fix:** Add `<key>UIBackgroundModes</key><array><string>audio</string></array>` (standard non-entitlement Info.plist key, 100% compatible with Sideloadly).

---

## Pass 2B — Independent Adversarial Audio/Media/Concurrency Audit Additions

### [P2-9] P0 CRITICAL — `N×` Inflated PCM Audio Sample Duration Corruption in Recorder & YouTube RTMP
- **Files:** `Sources/MasterRecorder.swift:212-226`, `Sources/YouTubeLiveManager.swift:134-149`
- **Defect:** Passing `CMSampleBufferGetDuration(sampleBuffer)` (total buffer duration, e.g. `1024/48000`) into `CMSampleBufferCreateCopyWithNewTiming` with `sampleTimingEntryCount: 1` applies that duration to **every single PCM sample**, inflating each 21 ms buffer to **21.8 seconds**!
- **Fix:** Always pass per-sample duration `CMTime(value: 1, timescale: Int32(sampleRate))` (queried from original per-sample timing entry 0) alongside sample-accurate drift-locked PTS.

### [P2-10] P0 CRITICAL — `AVAssetWriter` `NSInternalInconsistencyException` Crash on Stopping Failed Writer & Temp File Leak
- **File:** `Sources/MasterRecorder.swift:192, 225, 257-264`
- **Defect:** `ad.append` / `aIn.append` return values are ignored; calling `markAsFinished()` / `finishWriting` on a `.failed` writer throws an uncaught Objective-C crash; corrupt partial files are leaked on disk.
- **Fix:** Check append return values & `w.status == .writing`, surface failure immediately, guard `stopRecording()` with `w.status == .writing` (else `cancelWriting()` + delete file), and observe backgrounding to finalize clips cleanly.

### [P2-11] P1 HIGH — `SpectralDenoiser` +4.26 dB Gain Error (`vDSP_HANN_NORM` vs `vDSP_HANN_DENORM`) & Stuck `LEARNING…` in RAW Mode
- **File:** `Sources/BroadcastAudioEngine.swift:178-182, 515-521, 847-858`
- **Defect:** `vDSP_HANN_NORM` scales root-Hann OLA sum to `1.633` (+4.26 dB boost whenever denoiser is enabled); tapping `LEARN ROOM` while `bypass == true` leaves `isLearningNoise` stuck `true` forever.
- **Fix:** Use `vDSP_HANN_DENORM` (exact `1.000` unity OLA sum), reset OLA buffers on bypass/enable transitions, and allow/exit room learn cleanly when `bypass == true`.

### [P2-12] P1 HIGH — 24/32-Bit Int USB XLR Interface Garbage & `startCapture`/`stopCapture` Consumer Race
- **File:** `Sources/BroadcastAudioEngine.swift:549-636, 772-818`
- **Defect:** Non-float PCM assumed `Int16` (corrupting 24/32-bit USB interfaces); debounced `stopCapture()` dispatched a nested async block without re-checking `activeConsumers.isEmpty`, allowing a race that silently kills mic capture right after pressing REC/GO LIVE.
- **Fix:** Handle 16/24/32-bit signed int & 32-bit float via `CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer`; execute stop inline in the debounced work item with `activeConsumers.isEmpty` double-check; observe `AVAudioSession.interruptionNotification` & `AVCaptureSession.interruptionEndedNotification`.

### [P2-13] P1 HIGH — Three-Way `AVAudioSession` Downgrade Race, Stale SFX Burst at t=0.0s, & 16 kHz Bluetooth HFP Trap
- **Files:** `Sources/SaticonSFXEngine.swift:117-165`, `Sources/BroadcastAudioEngine.swift:419-427, 584-598`, `Sources/YouTubeLiveManager.swift:41-45`
- **Defect:**
  1. `YouTubeLiveManager.startStream` mutates `AVAudioSession` on main thread; `SaticonSFXEngine` can downgrade `.playAndRecord` to `.playback` if `sfx.play(.recStart)` runs before `audio.isRunning` flips `true`.
  2. Idle UI bell taps accumulate in `activeSFXVoices` and blast all 4 simultaneously at `t = 0.0s` when starting REC/GO LIVE.
  3. `.allowBluetooth` lets Bluetooth headsets drop iOS capture to 16 kHz HFP phone quality (keep `.allowBluetoothA2DP` instead).
- **Fix:** Never downgrade `AVAudioSession` once `.playAndRecord` is active (check `sess.category == .playAndRecord` too); remove `AVAudioSession` mutation from `YouTubeLiveManager`; drop `enqueueBroadcastSFX` when audio engine isn't actively running & clear `activeSFXVoices` on start/stop; remove `.allowBluetooth` (keep `.allowBluetoothA2DP`).

---

## Pass 4 — Independent Adversarial Compiler & Concurrency Re-Audit (Zero-Trust Check on Pass 1–3 Fixes)

Every Pass 1–3 edit was audited by a fresh adversarial subagent, uncovering **10 additional concrete defects + 5 defensive/compiler fixes**, ALL fixed immediately:

1. **[P4-1] CRITICAL (`ContentView.swift`):** `recorder.objectWillChange`/`youtube.objectWillChange` fire on `willSet` (BEFORE `@Published` updates), leaving `renderState.isStreaming`/`isRecording` stale (`false`) and breaking Mode 4 (1920×1080 conservatory) & REC tally + leaking consumers on self-stop. **Fixed** via direct `$isRecording` / `$isStreaming` Combine subscriptions + immediate `stateLock` latch in `toggleStreaming()` + auto consumer release on stop.
2. **[P4-2] CRITICAL (`MetalSaticonEngine.swift`):** `CGContext(data: &array, ...)` escaped ephemeral Swift bridging pointers under `-O` Release. **Fixed** by wrapping `CGContext`, `ctx.draw`, and `tex.replace` inside `withUnsafeMutableBytes`.
3. **[P4-3] CRITICAL (`BroadcastDirectorEngine.swift`):** Holding non-reentrant `speechLock` across `endAudio()`/`cancel()`/`recognitionTask()` risked main-thread deadlock. **Fixed** by unlocking `speechLock` before calling any `SFSpeechRecognizer` teardown/start APIs.
4. **[P4-4] CRITICAL (`YouTubeLiveManager.swift`):** `deinit` → `stopStream()` captured strong `self` in `DispatchQueue.main.async` (fatal Swift dealloc crash). **Fixed** with `[weak self]`.
5. **[P4-5] HIGH (`MetalSaticonEngine.swift`):** Async→Sync SPAN switch race between Metal `addCompletedHandler` and `neuralQueue.sync`. **Fixed** with `DispatchGroup` (`neuralGroup.enter()` / `leave()` / `wait()`).
6. **[P4-6] HIGH (`MetalSaticonEngine.swift`):** Subtitle clear race where an in-flight off-main render re-enabled `hasSubtitle = true`. **Fixed** with `subtitleGeneration: UInt64`.
7. **[P4-7] HIGH (`VRDHardwareController.swift`):** `applyGoldMasterSilicon()` dispatched `sendRaw` back onto serial `netQueue`, collapsing ten 10ms I2C register delays into a 0ms burst. **Fixed** with direct `sendRawOnNetQueue()`.
8. **[P4-8] MEDIUM (`ContentView.swift`):** `liveFps` remained frozen at `59.9p` after VRD unplug because `renderFps` never cleared. **Fixed** by gating `liveFps` on `isReceivingLive || demoMode` and clearing `renderFps` on disconnect/demo stop.
9. **[P4-9] MEDIUM (`SPANCoreMLEngine.swift`):** Rapid `ANE → GPU → ANE` target switches could be overwritten by stale in-flight GPU compilation. **Fixed** with `desiredComputeTarget`.
10. **[P4-10] MEDIUM (`ContentView.swift`, `MasterRecorder.swift`):** Released `"director"` consumer on Speech auth denial (`onAuthDenied`), and guarded `MasterRecorder.beginWriterSession` with `guard isStarting, writer == nil`.
11. **[P4-11..15] DEFENSIVE:** `if let pool` in `SaticonSFXEngine`, `audio.hasActiveConsumers` in `sfx.isMicActive`, `n >= 2 && n <= 129` LUT bounds check in `CubeLUTLoader`, `syncRenderSnapshot()` in `replayFeedCornerIntro()`, monotonic `max(wallSamples, prevCursorConverted)` on mid-stream audio sample-rate change in `MasterRecorder`/`YouTubeLiveManager`, `#include <unistd.h>` + `!codec || !decCtx` null check in `MPEG2DecoderBridge.m`, and local `phase` counter in `MPEG2UDPReceiver`.

---

## Pass 5 — Final Parity Verification & `v2.2.0` (Build 25) Cloud Mac Release
- All 16 modified source/config files verified for XML validity, Metal ↔ Swift struct byte parity (`SaticonUniforms`: 33==33 / 132B, `OSCompositorUniforms`: 10==10 / 40B), balanced delimiters, and zero copy-protection modifications.
- Shipped as **`Saticon v2.2.0` (Build 25)** for Cloud Mac `arm64` Release compilation & full `.ipa` asset verification.
