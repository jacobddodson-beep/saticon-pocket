# MacBook Next-Session Engineering Roadmap (`SaticonPocket` + `4x5 Aero-Ektar Mode`)

Saved so we can pick up immediately on your MacBook with zero lost context!

---

## 1. `SaticonPocket` — Sony VRD-MC3 + Hitachi VK-C830 Zero-PC iPhone 17 Pro Max App
- **Project Location:** `ios/SaticonPocket/` (`project.yml` + `Sources/` + `.github/workflows/build-saticon-pocket-ios.yml`)
- **Firmware Ready to Flash:** `builds/vrdmc3_phase4_ncm_ethernet.svf` (SHA-256 `339855DD796442A675F1F8C5F967C21E51AFB07DB1F89C6F8D6DF3A4A4D0CBB3`) — Native USB `CDC-NCM` (`10.77.0.1` DHCP without default gateway so 5G/Wi-Fi stays online; UDP:5000 video; UDP:12346 `0xCAFE` live silicon control).
- **Remaining Enhancements on MacBook:**
  1. Generate & compile `SaticonPocket.xcodeproj` via XcodeGen (`xcodegen generate`) or GitHub Actions (`macos-15` -> `SaticonPocket.ipa`).
  2. Convert `shaders/ArtCNN_C4F32_DN.glsl` weights into a **CoreML FP16 `.mlpackage`** to run `720×480 → 1440×1080` directly on the iPhone 17 Pro Max's **A19 Pro Apple Neural Engine** (`~2–3 ms/frame`, ultra-low power!).
  3. **Audio Paths (iRig Pre 2):**
     - **Hub Mode (Best Quality + Power Bank):** Add `0–150 ms` Audio Sync Delay slider for iRig Pre 2 → Apple USB-C-to-3.5mm → compact USB-C PD Hub.
     - **Single-Cable Mode (Zero Hub):** Add ~20 lines of `libavcodec` AC-3 audio decode in `MPEG2DecoderBridge.m` for iRig Pre 2 Direct-Monitor Out → VRD-MC3 RCA Audio-IN.

---

## 2. `4x5 Aero-Ektar Mode` — Large-Format 178mm f/2.5 DOF Adapter (4K Apple Log / ProRes)
Using the iPhone 17 Pro Max's own 48 MP rear sensor (4K Apple Log / ProRes RAW with Apple sharpening & Smart HDR disabled):
1. **1-Tap Linear-Light Flat-Field Calibration (`Frame / FlatField`):**
   - Average a 2-second defocused blank-wall clip into a 16-bit float `FlatField(x, y)` texture.
   - Divide every live 4K frame in Linear Light to erase 80–95% of stationary ground-glass grit AND flatten the 2–4 stop center hotspot/vignette.
2. **Linear-Light Veiling-Glare Inversion ("Virtual Zeiss T\* Coating"):**
   - Subtract a subtle `3–8%` wide-radius Gaussian (`σ = 60–90 px`) in Linear Light before tone mapping to pull milky diffusion-screen haze out of shadows.
3. **3-Band Edge-Aware Bilateral Micro-Contrast (Metal Shader):**
   - Boost mid-frequency tonal separation (`σ = 4 px`, `14 px`, `32 px`) inside surfaces while strictly ignoring big edge cliffs — zero digital halos, pure 4×5 3D relief.
4. **Optical-Flow Temporal Denoising (MCTF) + Film Finishing:**
   - Temporal-only CMOS noise removal (zero spatial blur), Linear RGB **Thorium Yellow Tint** compensation, steep midtone S-curve with soft highlight shoulder, **subtractive film-dye saturation**, and Premiere `.cube` 3D LUT support!
