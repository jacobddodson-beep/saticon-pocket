import CoreImage
import CoreVideo
import MetalKit
import SwiftUI

/// Zero-copy 60/120 Hz Metal viewfinder with instant rotation reflow and exact aspect-fit rendering.
final class MetalPreviewCoordinator: NSObject, MTKViewDelegate, ObservableObject {
    let device: MTLDevice
    let queue: MTLCommandQueue
    let ciContext: CIContext
    private let lock = NSLock()
    private var latestBuffer: CVPixelBuffer?
    @Published var hasFrame: Bool = false

    init(device: MTLDevice) {
        self.device = device
        self.queue = device.makeCommandQueue()!
        self.ciContext = CIContext(mtlDevice: device, options: [.workingColorSpace: NSNull()])
        super.init()
    }

    func submit(_ pb: CVPixelBuffer) {
        lock.lock()
        let first = (latestBuffer == nil)
        latestBuffer = pb
        lock.unlock()
        if first {
            DispatchQueue.main.async {
                self.hasFrame = true
            }
        }
    }

    func clear() {
        lock.lock()
        latestBuffer = nil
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
        let pb = latestBuffer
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
                    colorSpace: CGColorSpaceCreateDeviceRGB()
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
        uiView.setNeedsLayout()
    }
}
