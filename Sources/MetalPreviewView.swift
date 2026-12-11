import CoreImage
import CoreVideo
import MetalKit
import SwiftUI

/// Zero-copy 60/120 Hz Metal viewfinder with a 2-slot field FIFO so 59.94p Top+Bottom
/// deinterlaced fields display sequentially on consecutive vsyncs (true 60p motion, zero lag!).
final class MetalPreviewCoordinator: NSObject, MTKViewDelegate, ObservableObject {
    let device: MTLDevice
    let queue: MTLCommandQueue
    let ciContext: CIContext
    private static let deviceRGB = CGColorSpaceCreateDeviceRGB()
    private let lock = NSLock()
    private var fieldQueue: [CVPixelBuffer] = []
    private var lastDisplayedBuffer: CVPixelBuffer?
    @Published var hasFrame: Bool = false

    init(device: MTLDevice) {
        self.device = device
        self.queue = device.makeCommandQueue()!
        self.ciContext = CIContext(mtlDevice: device, options: [.workingColorSpace: NSNull()])
        super.init()
    }

    func submit(_ pb: CVPixelBuffer) {
        lock.lock()
        let first = (lastDisplayedBuffer == nil && fieldQueue.isEmpty)
        // Keep at most 2 pending fields (Top + Bottom) so latency NEVER accumulates!
        if fieldQueue.count >= 2 {
            fieldQueue.removeFirst(fieldQueue.count - 1)
        }
        fieldQueue.append(pb)
        lock.unlock()
        if first {
            DispatchQueue.main.async {
                self.hasFrame = true
            }
        }
    }

    func clear() {
        lock.lock()
        fieldQueue.removeAll()
        lastDisplayedBuffer = nil
        lock.unlock()
        DispatchQueue.main.async {
            self.hasFrame = false
        }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        // Trigger immediate redraw on orientation / layout change so preview never freezes or stretches
        view.setNeedsDisplay()
    }

    func draw(in view: MTKView) {
        let dSize = view.drawableSize
        guard dSize.width > 1, dSize.height > 1,
              let drawable = view.currentDrawable,
              let cmd = queue.makeCommandBuffer() else { return }

        // Always clear background first so letterbox/pillarbox bars stay pure cinema black on rotation
        if let rpd = view.currentRenderPassDescriptor,
           let enc = cmd.makeRenderCommandEncoder(descriptor: rpd) {
            enc.endEncoding()
        }

        lock.lock()
        if !fieldQueue.isEmpty {
            lastDisplayedBuffer = fieldQueue.removeFirst()
        }
        let pb = lastDisplayedBuffer
        lock.unlock()

        if let pb = pb {
            let img = CIImage(cvPixelBuffer: pb)
            let iw = img.extent.width
            let ih = img.extent.height
            if iw > 1, ih > 1 {
                let scale = min(dSize.width / iw, dSize.height / ih)
                let scaled = img.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                let dx = (dSize.width - scaled.extent.width) * 0.5
                let dy = (dSize.height - scaled.extent.height) * 0.5
                let centered = scaled.transformed(by: CGAffineTransform(translationX: dx, y: dy))
                let bounds = CGRect(origin: .zero, size: dSize)
                ciContext.render(
                    centered,
                    to: drawable.texture,
                    commandBuffer: cmd,
                    bounds: bounds,
                    colorSpace: Self.deviceRGB
                )
            }
        }

        cmd.present(drawable)
        cmd.commit()
    }
}

struct MetalPreviewView: UIViewRepresentable {
    let coordinator: MetalPreviewCoordinator

    func makeUIView(context: Context) -> MTKView {
        let v = MTKView(frame: .zero, device: coordinator.device)
        v.framebufferOnly = false
        v.autoResizeDrawable = true
        v.contentMode = .redraw
        v.preferredFramesPerSecond = 60
        v.clearColor = MTLClearColor(red: 0.03, green: 0.035, blue: 0.045, alpha: 1.0)
        v.backgroundColor = .clear
        v.isOpaque = true
        v.delegate = coordinator
        return v
    }

    func updateUIView(_ uiView: MTKView, context: Context) {
        // autoResizeDrawable handles layout changes natively without forcing drawable thrash on every SwiftUI diff!
    }
}

/// Uncluttered 4:3 viewfinder with smooth Pinch-to-Zoom (1x..4x), Pan when zoomed,
/// and Double-Tap (1x <-> 2.2x) critical manual focus check for the 1983 Saticon lens!
struct ZoomableMetalPreview: View {
    let coordinator: MetalPreviewCoordinator
    @Binding var zoomScale: CGFloat
    @State private var baseScale: CGFloat = 1.0
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    var body: some View {
        GeometryReader { geo in
            MetalPreviewView(coordinator: coordinator)
                .scaleEffect(zoomScale)
                .offset(offset)
                .frame(width: geo.size.width, height: geo.size.height)
                .clipped()
                .contentShape(Rectangle())
                .gesture(
                    MagnificationGesture()
                        .onChanged { value in
                            let next = min(max(baseScale * value, 1.0), 4.0)
                            zoomScale = next
                            if next <= 1.01 {
                                offset = .zero
                                lastOffset = .zero
                            } else {
                                offset = clampOffset(offset, scale: next, in: geo.size)
                            }
                        }
                        .onEnded { _ in
                            baseScale = zoomScale
                            if zoomScale <= 1.03 {
                                withAnimation(.spring(response: 0.25, dampingFraction: 0.85)) {
                                    zoomScale = 1.0
                                    baseScale = 1.0
                                    offset = .zero
                                    lastOffset = .zero
                                }
                            } else {
                                lastOffset = offset
                            }
                        }
                )
                .simultaneousGesture(
                    DragGesture(minimumDistance: 6)
                        .onChanged { value in
                            guard zoomScale > 1.02 else { return }
                            let raw = CGSize(
                                width: lastOffset.width + value.translation.width,
                                height: lastOffset.height + value.translation.height
                            )
                            offset = clampOffset(raw, scale: zoomScale, in: geo.size)
                        }
                        .onEnded { _ in
                            guard zoomScale > 1.02 else { return }
                            lastOffset = offset
                        }
                )
                .onTapGesture(count: 2) {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                        if zoomScale > 1.15 {
                            zoomScale = 1.0
                            baseScale = 1.0
                            offset = .zero
                            lastOffset = .zero
                        } else {
                            zoomScale = 2.2
                            baseScale = 2.2
                            offset = .zero
                            lastOffset = .zero
                        }
                    }
                }
        }
    }

    private func clampOffset(_ raw: CGSize, scale: CGFloat, in size: CGSize) -> CGSize {
        let maxX = max(0, (size.width * (scale - 1.0)) * 0.5)
        let maxY = max(0, (size.height * (scale - 1.0)) * 0.5)
        return CGSize(
            width: min(max(raw.width, -maxX), maxX),
            height: min(max(raw.height, -maxY), maxY)
        )
    }
}
