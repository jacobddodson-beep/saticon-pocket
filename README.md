# SaticonPocket — iPhone 17 Pro Max Zero-PC Broadcast Studio

Direct USB-C (`AppleUSBNCM`) live monitor, **Metal GPU 3D Broadcast Comb + Optical-Flow MCTF + 59.94p Deinterlacer + 1440×1080/1920×1080 Upscaler**, **16-bit Float Color Grading (`Green ↔ Magenta Tint` + Premiere Pro `.cube` 3D LUT)**, **HEVC 45M / Apple ProRes 422 Master Recorder**, **YouTube Live RTMP + Live Chat**, and **Live Sony VRD-MC3 Hardware Silicon Controller (`10.77.0.1:12346`)**.

---

## Easiest Install (Zero Slow MacBook Needed — Free Cloud Build + Windows Sideloadly!)

1. **Create a free private GitHub repository** (e.g. `saticon-pocket`) and upload the contents of this `SaticonPocket` folder (including `.github/workflows/build-saticon-pocket-ios.yml`).
2. Open the **Actions** tab on GitHub → run **Build SaticonPocket iOS IPA** → download **`SaticonPocket.ipa`** (~2 minutes on Apple Silicon cloud runner!).
3. On your Windows PC, install **[Sideloadly](https://sideloadly.io/)** (or **AltStore**), plug in your iPhone 17 Pro Max, drag **`SaticonPocket.ipa`** into Sideloadly, sign with your Apple ID, and click **Start**.

*(Or on any Mac with Xcode 16 + `brew install xcodegen`: run `xcodegen generate && open SaticonPocket.xcodeproj`, select your Apple ID under Signing & Capabilities, and hit Run!)*

---

## Using SaticonPocket with Your Sony VRD-MC3 (Zero PC!)

1. Flash **`vrdmc3_phase4_ncm_ethernet.svf`** onto your Sony VRD-MC3 (`\UPD\vrdmc3.svf` via SD card).
2. Connect the VRD-MC3's rear **USB-B port** to your iPhone 17 Pro Max using a **USB-B → USB-C cable** (or your USB-B → USB-A cable + a \$4 **USB-A female → USB-C male OTG adapter**).
3. Enter **Direct Print** on the VRD-MC3 — within 2 seconds iOS shows `10.77.0.2` in the top pill **while keeping 5G/Wi-Fi online!**
4. Tap **Grade & LUT** → hit **Kill Saticon Green Cast (+28% Magenta)** or import any Premiere Pro **`.cube` 3D LUT** from iPhone Files!
5. Tap **REC** (saves 1440×1080p59.94 HEVC/ProRes straight to Photos) and/or **GO LIVE** (enter your YouTube Stream Key + Live Video ID and tap **Chat** to watch live viewer comments!).
