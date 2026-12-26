import CoreImage
import MetalKit
import SwiftUI

/// Holds the newest frame and draws it. Frames arrive on any thread; drawing is on the main thread.
/// While switching cameras or modes it shows the last frame blurred, then sharpens the first new one.
final class PreviewRenderer: NSObject, MTKViewDelegate {
    /// Called on the main thread with width divided by height when the frame's shape changes.
    var onAspectChange: (@MainActor (CGFloat) -> Void)?

    private let device = MTLCreateSystemDefaultDevice()
    private lazy var queue = device?.makeCommandQueue()
    private lazy var context: CIContext? = queue.map {
        CIContext(mtlCommandQueue: $0, options: [.cacheIntermediates: false, .name: "Preview"])
    }
    private let lock = NSLock()
    private var image: CIImage?
    private var aspect: CGFloat = 0
    private var isWaiting = false
    private var sharpenStart: CFTimeInterval?
    private weak var view: MTKView?
    private static let sharpenTime = 0.3

    var layer: CALayer? { view?.layer }

    func show(_ newImage: CIImage) {
        let size = newImage.extent.size
        guard size.height > 0 else { return }
        let newAspect = size.width / size.height
        let changed: Bool = lock.withLock {
            image = newImage
            if isWaiting {
                isWaiting = false
                sharpenStart = CACurrentMediaTime()
            }
            defer { aspect = newAspect }
            return abs(aspect - newAspect) > 0.001
        }
        DispatchQueue.main.async { [weak self] in
            if changed { self?.onAspectChange?(newAspect) }
            self?.view?.setNeedsDisplay()
        }
    }

    func beginTransition() {
        lock.withLock {
            isWaiting = true
            sharpenStart = nil
            // Keep a small copy: the camera's own frame would block the new camera from starting.
            if let image, let context, image.extent.width > 0 {
                let scale = 120 / max(image.extent.width, image.extent.height)
                let small = image.transformed(by: .init(scaleX: scale, y: scale))
                if let copy = context.createCGImage(small, from: small.extent.insetBy(dx: 1, dy: 1).integral) {
                    self.image = CIImage(cgImage: copy)
                }
            }
        }
        view?.setNeedsDisplay()
    }

    func attach(_ view: MTKView) {
        view.device = device
        view.delegate = self
        view.framebufferOnly = false
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        view.colorPixelFormat = .bgra8Unorm
        (view.layer as? CAMetalLayer)?.colorspace = CGColorSpace(name: CGColorSpace.displayP3)
        view.backgroundColor = .black
        self.view = view
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        let (current, blur): (CIImage?, Double) = lock.withLock {
            if isWaiting { return (image, 1) }
            guard let start = sharpenStart else { return (image, 0) }
            let left = 1 - (CACurrentMediaTime() - start) / Self.sharpenTime
            if left <= 0 { sharpenStart = nil }
            return (image, max(0, left))
        }
        guard let current, let context, let drawable = view.currentDrawable,
              let buffer = queue?.makeCommandBuffer() else { return }
        let size = CGSize(width: drawable.texture.width, height: drawable.texture.height)
        let extent = current.extent
        let scale = max(size.width / extent.width, size.height / extent.height)
        var fitted = current
            .transformed(by: .init(translationX: -extent.midX, y: -extent.midY))
            .transformed(by: .init(scaleX: scale, y: scale))
            .transformed(by: .init(translationX: size.width / 2, y: size.height / 2))
        if blur > 0 {
            fitted = fitted.clampedToExtent().applyingGaussianBlur(sigma: blur * size.width * 0.03)
        }
        let destination = CIRenderDestination(width: Int(size.width), height: Int(size.height),
                                              pixelFormat: view.colorPixelFormat, commandBuffer: buffer,
                                              mtlTextureProvider: { drawable.texture })
        destination.colorSpace = CGColorSpace(name: CGColorSpace.displayP3)
        _ = try? context.startTask(toRender: fitted, from: CGRect(origin: .zero, size: size), to: destination, at: .zero)
        buffer.present(drawable)
        buffer.commit()
    }
}

struct PreviewView: UIViewRepresentable {
    let renderer: PreviewRenderer

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView()
        renderer.attach(view)
        return view
    }

    func updateUIView(_ view: MTKView, context: Context) {}
}
