import CoreImage
import Foundation

/// Runs the effects on preview frames. Use from one queue only.
final class LiveBeauty {
    private let analyzer = FaceAnalyzer()
    private let pipeline = BeautyPipeline()
    private var tracker = FaceTracker()
    private var faces: [FaceLandmarks] = []
    private var mask: CIImage?
    private var maskPool: CVPixelBufferPool?
    private let context = CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false, .name: "Outline"])
    private var frame = 0

    func apply(_ settings: BeautySettings, to buffer: CVPixelBuffer,
               orientation: CGImagePropertyOrientation, disparity: CIImage? = nil) -> CIImage {
        let image = CIImage(cvPixelBuffer: buffer)
        guard settings.hasEffect else { reset(); return image }

        // Every frame gets its own outline, or it would trail behind the person. Look less often as the phone heats up.
        let interval: Int
        switch ProcessInfo.processInfo.thermalState {
        case .serious: interval = 2
        case .critical: interval = 4
        default: interval = 1
        }
        if !settings.needsFaces {
            faces = []
            tracker.reset()
        } else if frame % interval == 0 {
            faces = tracker.update(with: (try? analyzer.faces(in: buffer, orientation: orientation)) ?? [])
        }
        if !settings.needsPersonMask {
            mask = nil
        } else if frame % interval == 0 {
            let found = try? analyzer.personMask(in: buffer, orientation: orientation, quality: interval > 1 ? .fast : .balanced)
            mask = found.map(steady)
        }
        frame += 1
        return pipeline.apply(settings, to: image, analysis: FaceAnalysis(faces: faces, personMask: mask, disparity: disparity))
    }

    /// Blends the new outline with the last one, so edges don't shimmer.
    private func steady(_ new: CIImage) -> CIImage {
        let size = new.extent.size, previous = mask?.extent == new.extent ? mask : nil
        guard let blended = previous.map({ BeautyKernels.steady?.apply(extent: new.extent, arguments: [new, $0]) }) ?? new,
              let buffer = maskBuffer(width: Int(size.width), height: Int(size.height)) else { return new }
        context.render(blended, to: buffer, bounds: new.extent, colorSpace: nil)
        return CIImage(cvPixelBuffer: buffer, options: [.colorSpace: NSNull()])
    }

    /// A fresh buffer each time: the preview may still be drawing the last one.
    private func maskBuffer(width: Int, height: Int) -> CVPixelBuffer? {
        let wanted = [kCVPixelBufferWidthKey: width, kCVPixelBufferHeightKey: height,
                      kCVPixelBufferPixelFormatTypeKey: Int(kCVPixelFormatType_OneComponent8),
                      kCVPixelBufferIOSurfacePropertiesKey: [:], kCVPixelBufferMetalCompatibilityKey: true] as [CFString: Any]
        let current = maskPool.flatMap { CVPixelBufferPoolGetPixelBufferAttributes($0) as? [CFString: Any] }
        if current?[kCVPixelBufferWidthKey] as? Int != width || current?[kCVPixelBufferHeightKey] as? Int != height {
            maskPool = nil
            CVPixelBufferPoolCreate(nil, nil, wanted as CFDictionary, &maskPool)
        }
        var buffer: CVPixelBuffer?
        if let maskPool { CVPixelBufferPoolCreatePixelBuffer(nil, maskPool, &buffer) }
        return buffer
    }

    func reset() {
        tracker.reset()
        faces = []
        mask = nil
        frame = 0
    }
}
