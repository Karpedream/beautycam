import CoreGraphics

/// Landmarks in normalized image coordinates (0...1, origin bottom left).
struct FaceLandmarks: Equatable {
    var contour: [CGPoint]
    var leftEye: [CGPoint]
    var rightEye: [CGPoint]
    var leftBrow: [CGPoint]
    var rightBrow: [CGPoint]
    var lips: [CGPoint]
    /// Fades effects in and out as a face appears or disappears.
    var presence: CGFloat = 1

    var center: CGPoint { (leftEye + rightEye + lips).mean }

    func mapPoints(_ transform: (CGPoint) -> CGPoint) -> FaceLandmarks {
        FaceLandmarks(contour: contour.map(transform), leftEye: leftEye.map(transform),
                      rightEye: rightEye.map(transform), leftBrow: leftBrow.map(transform),
                      rightBrow: rightBrow.map(transform), lips: lips.map(transform), presence: presence)
    }

    /// Moves toward `target` by `amount` (0...1). Point counts must match.
    func blended(to target: FaceLandmarks, amount t: CGFloat) -> FaceLandmarks {
        func mix(_ a: [CGPoint], _ b: [CGPoint]) -> [CGPoint] {
            a.count == b.count ? zip(a, b).map { $0 + ($1 - $0) * t } : b
        }
        return FaceLandmarks(contour: mix(contour, target.contour), leftEye: mix(leftEye, target.leftEye),
                             rightEye: mix(rightEye, target.rightEye), leftBrow: mix(leftBrow, target.leftBrow),
                             rightBrow: mix(rightBrow, target.rightBrow), lips: mix(lips, target.lips),
                             presence: presence)
    }
}

/// A face's own axes in pixels, so effects work at any tilt, including a sideways phone.
struct FaceFrame {
    let points: FaceLandmarks
    let origin: CGPoint      // between the eyes
    let across: CGPoint      // unit vector from one eye to the other
    let up: CGPoint          // unit vector from chin to forehead
    let widthPositive: CGFloat
    let widthNegative: CGFloat
    let chinDistance: CGFloat

    var width: CGFloat { widthPositive + widthNegative }

    /// 1 when facing the camera, falling to 0 in profile, where reshaping looks wrong.
    var frontality: CGFloat {
        let ratio = min(widthPositive, widthNegative) / max(widthPositive, widthNegative)
        return min(max((ratio - 0.25) / 0.35, 0), 1)
    }

    init?(_ landmarks: FaceLandmarks, imageSize: CGSize) {
        let p = landmarks.mapPoints { CGPoint(x: $0.x * imageSize.width, y: $0.y * imageSize.height) }
        guard p.contour.count >= 5, !p.leftEye.isEmpty, !p.rightEye.isEmpty else { return nil }
        let a = p.leftEye.mean, b = p.rightEye.mean
        let eyeDistance = (b - a).length
        guard eyeDistance > 4 else { return nil }
        let origin = (a + b) * 0.5
        let across = (b - a) * (1 / eyeDistance)
        var up = CGPoint(x: -across.y, y: across.x)
        if (p.contour.mean - origin).dot(up) > 0 { up = up * -1 }
        let chin = p.contour.map { -($0 - origin).dot(up) }.max() ?? 0
        let positive = p.contour.map { ($0 - origin).dot(across) }.max() ?? 0
        let negative = p.contour.map { -($0 - origin).dot(across) }.max() ?? 0
        guard chin > eyeDistance * 0.5, positive > 1, negative > 1 else { return nil }
        self.points = p
        self.origin = origin
        self.across = across
        self.up = up
        chinDistance = chin
        widthPositive = positive
        widthNegative = negative
    }

    func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { origin + across * x + up * y }

    /// Jaw outline closed with an arc over the forehead.
    var skinOutline: [CGPoint] {
        var contour = points.contour
        if (contour[0] - origin).dot(across) > (contour[contour.count - 1] - origin).dot(across) {
            contour.reverse()
        }
        let right = (contour[contour.count - 1] - origin), left = (contour[0] - origin)
        let top = chinDistance * 0.85
        let arc = stride(from: 1, to: 12, by: 1).map { step -> CGPoint in
            let t = CGFloat(step) / 12
            let angle = t * .pi
            let x = right.dot(across) * (1 + cos(angle)) / 2 + left.dot(across) * (1 - cos(angle)) / 2
            let base = right.dot(up) * (1 - t) + left.dot(up) * t
            return point(x, base + (top - base) * sin(angle))
        }
        return contour + arc
    }

    /// Everything the effects for this face may touch.
    var bounds: CGRect {
        let reach = max(width, chinDistance * 2) * 1.15
        return CGRect(x: origin.x - reach, y: origin.y - reach, width: reach * 2, height: reach * 2).integral
    }
}

extension CGPoint {
    static func + (a: CGPoint, b: CGPoint) -> CGPoint { CGPoint(x: a.x + b.x, y: a.y + b.y) }
    static func - (a: CGPoint, b: CGPoint) -> CGPoint { CGPoint(x: a.x - b.x, y: a.y - b.y) }
    static func * (a: CGPoint, k: CGFloat) -> CGPoint { CGPoint(x: a.x * k, y: a.y * k) }
    func dot(_ b: CGPoint) -> CGFloat { x * b.x + y * b.y }
    var length: CGFloat { (x * x + y * y).squareRoot() }
}

extension Array where Element == CGPoint {
    var mean: CGPoint {
        isEmpty ? .zero : reduce(.zero, +) * (1 / CGFloat(count))
    }
}
