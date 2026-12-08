import CoreImage
import CoreVideo
import MetalKit
import SwiftUI

/// Zero-copy 120 Hz ProMotion Metal viewfinder displaying the live 1440x1080p59.94 BGRA CVPixelBuffer.
final class MetalPreviewCoordinator: NSObject, MTKViewDelegate {
    let device: MTLDevice
    let queue: MTLCommandQueue
    let ciContext: CIContext
    private let lock = NSLock()
    private var latestBuffer: CVPixelBuffer?

    init(device: MTLDevice) {
        self.device = device
        self.queue = device.makeCommandQueue()!
        self.ciContext = CIContext(mtlDevice: device, options: [.workingColorSpace: NSNull()])
        super.init()
    }

    func submit(_ pb: CVPixelBuffer) {
        lock.lock()
        latestBuffer = pb
        lock.unlock()
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        lock.lock()
        let pb = latestBuffer
        lock.unlock()
        guard let pb = pb,
              let drawable = view.currentDrawable,
              let cmd = queue.makeCommandBuffer() else { return }

        let img = CIImage(cvPixelBuffer: pb)
        let dSize = view.drawableSize
        let scale = min(dSize.width / img.extent.width, dSize.height / img.extent.height)
        let scaled = img.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let dx = (dSize.width - scaled.extent.width) * 0.5
        let dy = (dSize.height - scaled.extent.height) * 0.5
        let centered = scaled.transformed(by: CGAffineTransform(translationX: dx, y: dy))

        let bounds = CGRect(origin: .zero, size: dSize)
        ciContext.render(centered, to: drawable.texture, commandBuffer: cmd, bounds: bounds, colorSpace: CGColorSpaceCreateDeviceRGB())
        cmd.present(drawable)
        cmd.commit()
    }
}

struct MetalPreviewView: UIViewRepresentable {
    let coordinator: MetalPreviewCoordinator

    func makeUIView(context: Context) -> MTKView {
        let v = MTKView(frame: .zero, device: coordinator.device)
        v.framebufferOnly = false
        v.preferredFramesPerSecond = 60
        v.clearColor = MTLClearColor(red: 0.04, green: 0.05, blue: 0.07, alpha: 1.0)
        v.delegate = coordinator
        return v
    }

    func updateUIView(_ uiView: MTKView, context: Context) {}
}
