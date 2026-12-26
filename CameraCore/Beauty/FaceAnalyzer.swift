import CoreImage
import ImageIO
import Vision

struct FaceAnalysis {
    var faces: [FaceLandmarks] = []
    /// White where there is a person. Any size, origin at zero. Nil when nobody is found.
    var personMask: CIImage?
    /// Nearness from the camera's depth sensor, larger when closer. Any size, origin at zero.
    var disparity: CIImage?
}

/// Finds faces and people. Results are always in the coordinates of the image passed in,
/// whatever `orientation` is needed to see it upright.
final class FaceAnalyzer {
    enum Quality { case fast, balanced, best }

    static let maxFaces = 6
    private let context = CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false])
    private var segmentation = VNGeneratePersonSegmentationRequest()

    func faces(in buffer: CVPixelBuffer, orientation: CGImagePropertyOrientation = .up) throws -> [FaceLandmarks] {
        try faces(VNImageRequestHandler(cvPixelBuffer: buffer, orientation: orientation), orientation)
    }

    func faces(in image: CGImage) throws -> [FaceLandmarks] {
        try faces(VNImageRequestHandler(cgImage: image), .up)
    }

    func personMask(in buffer: CVPixelBuffer, orientation: CGImagePropertyOrientation = .up,
                    quality: Quality) throws -> CIImage? {
        try personMask(VNImageRequestHandler(cvPixelBuffer: buffer, orientation: orientation), orientation, quality)
    }

    func personMask(in image: CGImage, quality: Quality) throws -> CIImage? {
        try personMask(VNImageRequestHandler(cgImage: image), .up, quality)
    }

    private func faces(_ handler: VNImageRequestHandler, _ orientation: CGImagePropertyOrientation) throws -> [FaceLandmarks] {
        let request = VNDetectFaceLandmarksRequest()
        Self.prepare(request)
        try handler.perform([request])
        return (request.results ?? [])
            .filter { $0.confidence > 0.4 }
            .sorted { $0.boundingBox.width > $1.boundingBox.width }
            .prefix(Self.maxFaces)
            .compactMap { Self.landmarks($0)?.mapPoints { Self.toSource($0, from: orientation) } }
    }

    /// The simulator can only run these requests on the CPU.
    private static func prepare(_ request: VNRequest) {
        #if targetEnvironment(simulator)
        for (stage, devices) in (try? request.supportedComputeStageDevices) ?? [:] {
            let cpu = devices.first { if case .cpu = $0 { true } else { false } }
            request.setComputeDevice(cpu, for: stage)
        }
        #endif
    }

    private static func landmarks(_ face: VNFaceObservation) -> FaceLandmarks? {
        guard let all = face.landmarks, let contour = all.faceContour, let leftEye = all.leftEye,
              let rightEye = all.rightEye, let lips = all.outerLips else { return nil }
        func points(_ region: VNFaceLandmarkRegion2D?) -> [CGPoint] {
            region?.pointsInImage(imageSize: CGSize(width: 1, height: 1)) ?? []
        }
        return FaceLandmarks(contour: points(contour), leftEye: points(leftEye), rightEye: points(rightEye),
                             leftBrow: points(all.leftEyebrow), rightBrow: points(all.rightEyebrow),
                             lips: points(lips))
    }

    private func personMask(_ handler: VNImageRequestHandler, _ orientation: CGImagePropertyOrientation,
                            _ quality: Quality) throws -> CIImage? {
        switch quality {
        case .fast: segmentation.qualityLevel = .fast
        case .balanced: segmentation.qualityLevel = .balanced
        case .best: segmentation.qualityLevel = .accurate
        }
        segmentation.outputPixelFormat = kCVPixelFormatType_OneComponent8
        Self.prepare(segmentation)
        try handler.perform([segmentation])
        guard let buffer = segmentation.results?.first?.pixelBuffer else { return nil }
        let mask = CIImage(cvPixelBuffer: buffer, options: [.colorSpace: NSNull()])
        guard coverage(of: mask) > 0.01 else { return nil }
        return mask.oriented(orientation.inverse).movedToOrigin
    }

    private func coverage(of mask: CIImage) -> Double {
        let average = mask.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: mask.extent)])
        var pixel = [UInt8](repeating: 0, count: 4)
        context.render(average, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                       format: .RGBA8, colorSpace: nil)
        return Double(pixel[0]) / 255
    }

    /// Converts a point seen upright back to the unrotated source image.
    static func toSource(_ p: CGPoint, from orientation: CGImagePropertyOrientation) -> CGPoint {
        switch orientation {
        case .right: return CGPoint(x: 1 - p.y, y: p.x)
        case .left: return CGPoint(x: p.y, y: 1 - p.x)
        case .down: return CGPoint(x: 1 - p.x, y: 1 - p.y)
        default: return p
        }
    }
}

extension CGImagePropertyOrientation {
    var inverse: CGImagePropertyOrientation {
        switch self {
        case .right: return .left
        case .left: return .right
        default: return self
        }
    }
}

extension CIImage {
    var movedToOrigin: CIImage {
        extent.origin == .zero ? self : transformed(by: .init(translationX: -extent.minX, y: -extent.minY))
    }
}

/// Steadies landmarks between preview frames: calm when still, quick when moving.
struct FaceTracker {
    private var tracked: [FaceLandmarks] = []

    mutating func update(with detected: [FaceLandmarks]) -> [FaceLandmarks] {
        var remaining = detected
        var next: [FaceLandmarks] = []
        for face in tracked {
            let size = max(face.eyeSpan, 0.001)
            let match = remaining.indices.min {
                (remaining[$0].center - face.center).length < (remaining[$1].center - face.center).length
            }
            if let match, (remaining[match].center - face.center).length < size * 1.5 {
                let target = remaining.remove(at: match)
                let movement = (target.center - face.center).length / size
                var updated = face.blended(to: target, amount: min(1, 0.3 + movement * 10))
                updated.presence = min(1, face.presence + 0.2)
                next.append(updated)
            } else if face.presence > 0.2 {
                var fading = face
                fading.presence -= 0.2
                next.append(fading)
            }
        }
        for var face in remaining {
            face.presence = 0.2
            next.append(face)
        }
        tracked = next
        return next
    }

    mutating func reset() { tracked = [] }
}

private extension FaceLandmarks {
    var eyeSpan: CGFloat { (rightEye.mean - leftEye.mean).length }
}
