import CoreImage
import CoreImage.CIFilterBuiltins

/// Applies every effect. The preview, saved photos and shortcuts all go through here, and all
/// sizes are relative to the face or image, so results match at any resolution.
struct BeautyPipeline {
    /// Upper limits that keep faces looking natural at full strength.
    static let maxSlim = 0.11
    static let maxEyes = 0.16

    func apply(_ settings: BeautySettings, to image: CIImage, analysis: FaceAnalysis) -> CIImage {
        guard settings.hasEffect else { return image }
        let extent = image.extent
        guard !extent.isInfinite, !extent.isEmpty else { return image }
        var result = image.movedToOrigin
        let bounds = result.extent
        let frames = settings.needsFaces ? analysis.faces.compactMap { FaceFrame($0, imageSize: bounds.size) } : []

        if settings.blur > 0, analysis.disparity != nil || analysis.personMask != nil {
            result = blurBackground(of: result, analysis, blur: settings.blur)
        }
        if settings.smooth > 0 {
            for frame in frames { result = smoothSkin(of: frame, in: result, bounds: bounds, settings.smooth) }
        }
        if settings.light > 0 {
            result = lightenSkin(of: frames, in: result, person: analysis.personMask, bounds: bounds, settings.light)
        }
        if settings.slim > 0 || settings.eyes > 0 {
            for frame in frames { result = reshape(frame, in: result, bounds: bounds, settings) }
        }
        return result.transformed(by: .init(translationX: extent.minX, y: extent.minY))
    }

    /// The left half untouched and the right half with effects.
    static func split(_ original: CIImage, _ edited: CIImage) -> CIImage {
        let extent = original.extent, line = max(2, extent.width * 0.003)
        let left = CGRect(x: extent.minX, y: extent.minY, width: extent.width / 2, height: extent.height)
        let divider = CIImage(color: .white).cropped(to: CGRect(x: extent.midX - line / 2, y: extent.minY, width: line, height: extent.height))
        return divider.composited(over: original.cropped(to: left)).composited(over: edited).cropped(to: extent)
    }

    // MARK: Skin

    private func smoothSkin(of frame: FaceFrame, in image: CIImage, bounds: CGRect, _ amount: Double) -> CIImage {
        let region = frame.bounds.intersection(bounds)
        guard let kernel = BeautyKernels.skin, !region.isEmpty,
              let mask = skinMask(for: frame, region: region) else { return image }

        let source = image.cropped(to: region)
        let low = source.clampedToExtent().applyingGaussianBlur(sigma: frame.width * 0.022).cropped(to: region)
        let reference = blurred(only(mask, of: source), sigma: frame.width * 0.12, region: region)
        let presence = Double(frame.points.presence)
        guard let output = kernel.apply(extent: region, arguments: [
            source, low, reference, mask, amount * presence
        ]) else { return image }
        return output.composited(over: image).cropped(to: bounds)
    }

    /// Lightens each person's face, neck and hands together. Matches are combined before lightening,
    /// so skin that resembles two people's isn't lightened twice.
    private func lightenSkin(of frames: [FaceFrame], in image: CIImage, person: CIImage?, bounds: CGRect,
                             _ amount: Double) -> CIImage {
        guard let match = BeautyKernels.skinMatch, let lighten = BeautyKernels.lighten,
              let width = frames.map(\.width).max() else { return image }
        let black = CIImage(color: .black).cropped(to: bounds)
        let person = person.map { fit($0, to: bounds) } ?? black
        let low = blurred(image, sigma: width * 0.03, region: bounds)
        var skin: CIImage?
        for frame in frames {
            let region = frame.bounds.intersection(bounds)
            guard !region.isEmpty, let mask = skinMask(for: frame, region: region) else { continue }
            let face = only(mask, of: low.cropped(to: region))
                .applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: region)]).clampedToExtent()
            guard let found = match.apply(extent: bounds, arguments: [
                low, face, person, mask.composited(over: black), Double(frame.points.presence)
            ]) else { continue }
            skin = skin.map { found.applyingFilter("CIMaximumCompositing", parameters: [kCIInputBackgroundImageKey: $0]) } ?? found
        }
        guard let skin else { return image }
        return lighten.apply(extent: bounds, arguments: [image, low, skin, amount]) ?? image
    }

    /// The part of the image inside the mask, on a clear background.
    private func only(_ mask: CIImage, of image: CIImage) -> CIImage {
        image.applyingFilter("CIBlendWithRedMask", parameters: [
            kCIInputBackgroundImageKey: CIImage(color: .clear).cropped(to: image.extent), kCIInputMaskImageKey: mask
        ])
    }

    private func fit(_ mask: CIImage, to bounds: CGRect) -> CIImage {
        mask.transformed(by: .init(scaleX: bounds.width / mask.extent.width, y: bounds.height / mask.extent.height))
            .clampedToExtent().cropped(to: bounds)
    }

    private func skinMask(for frame: FaceFrame, region: CGRect) -> CIImage? {
        let scale = 320 / max(region.width, region.height)
        let size = CGSize(width: max(1, (region.width * scale).rounded()), height: max(1, (region.height * scale).rounded()))
        guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        context.scaleBy(x: size.width / region.width, y: size.height / region.height)
        context.translateBy(x: -region.minX, y: -region.minY)
        context.setLineJoin(.round)

        context.setFillColor(gray: 1, alpha: 1)
        context.addLines(between: frame.skinOutline)
        context.fillPath()

        context.setFillColor(gray: 0, alpha: 1)
        context.setStrokeColor(gray: 0, alpha: 1)
        let p = frame.points
        for (points, margin) in [(p.leftEye, 0.06), (p.rightEye, 0.06), (p.lips, 0.03),
                                 (p.leftBrow, 0.05), (p.rightBrow, 0.05)] where points.count > 2 {
            context.setLineWidth(frame.width * margin)
            context.addLines(between: points)
            context.closePath()
            context.drawPath(using: .fillStroke)
        }
        guard let cgImage = context.makeImage() else { return nil }
        let mask = CIImage(cgImage: cgImage, options: [.colorSpace: NSNull()])
        return mask.clampedToExtent()
            .applyingGaussianBlur(sigma: Double(frame.width * scale) * 0.018)
            .cropped(to: mask.extent)
            .transformed(by: .init(scaleX: region.width / size.width, y: region.height / size.height))
            .transformed(by: .init(translationX: region.minX, y: region.minY))
            .cropped(to: region)
    }

    // MARK: Background

    /// Apple's own Portrait effect. A person counts as near and the rest as far: live depth trails behind the picture,
    /// which leaves a ghost edge that ripples around a moving head. Measured depth is for scenes without people.
    private func blurBackground(of image: CIImage, _ analysis: FaceAnalysis, blur: Double) -> CIImage {
        guard let filter = CIFilter(name: "CIDepthBlurEffect") else { return image }
        filter.setValue(image, forKey: kCIInputImageKey)
        filter.setValue(analysis.personMask.map(Self.disparity) ?? analysis.disparity, forKey: "inputDisparityImage")
        filter.setValue(analysis.personMask, forKey: "inputMatteImage")
        filter.setValue(BeautySettings.aperture(blur: blur), forKey: "inputAperture")
        func set(_ key: String, _ point: (FaceLandmarks) -> CGPoint) {
            let values = analysis.faces.flatMap { face in [point(face).x, point(face).y] }
            if !values.isEmpty { filter.setValue(CIVector(values: values, count: values.count), forKey: key) }
        }
        set("inputLeftEyePositions") { $0.leftEye.mean }
        set("inputRightEyePositions") { $0.rightEye.mean }
        set("inputNosePositions") { ($0.leftEye + $0.rightEye).mean * 0.6 + $0.lips.mean * 0.4 }
        set("inputChinPositions") { face in face.contour.max { ($0 - face.center).length < ($1 - face.center).length } ?? face.center }
        return filter.outputImage?.cropped(to: image.extent) ?? image
    }

    private static func disparity(for person: CIImage) -> CIImage {
        let gain = CIVector(x: 0.9, y: 0, z: 0, w: 0)
        return person.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": gain, "inputGVector": gain, "inputBVector": gain, "inputBiasVector": CIVector(x: 0.4, y: 0.4, z: 0.4, w: 0)
        ])
    }

    /// Large blurs run on a smaller copy, which looks the same and is much faster.
    private func blurred(_ image: CIImage, sigma: Double, region: CGRect) -> CIImage {
        let scale = min(1, 3 / max(sigma, 0.1))
        guard scale < 0.6 else {
            return image.clampedToExtent().applyingGaussianBlur(sigma: sigma).cropped(to: region)
        }
        return image.clampedToExtent()
            .transformed(by: .init(scaleX: scale, y: scale), highQualityDownsample: true)
            .applyingGaussianBlur(sigma: sigma * scale)
            .transformed(by: .init(scaleX: 1 / scale, y: 1 / scale))
            .cropped(to: region)
    }

    // MARK: Shape

    private func reshape(_ frame: FaceFrame, in image: CIImage, bounds: CGRect, _ settings: BeautySettings) -> CIImage {
        let region = frame.bounds.intersection(bounds)
        let amount = Double(frame.points.presence * frame.frontality)
        guard let kernel = BeautyKernels.reshape, !region.isEmpty, amount > 0 else { return image }

        let perpendicular = CGPoint(x: -frame.across.y, y: frame.across.x)
        let axes = CIVector(x: frame.origin.x, y: frame.origin.y, z: frame.across.x, w: frame.across.y)
        let size = CIVector(x: frame.widthPositive, y: frame.widthNegative, z: frame.chinDistance,
                            w: perpendicular.dot(frame.up) >= 0 ? 1 : -1)
        let reach = frame.width * 0.25
        let output = kernel.apply(
            extent: region,
            roiCallback: { _, rect in rect.insetBy(dx: -reach, dy: -reach) },
            image: image.cropped(to: region.insetBy(dx: -reach, dy: -reach)),
            arguments: [axes, size, CIVector(x: bounds.width, y: bounds.height), eye(frame.points.leftEye), eye(frame.points.rightEye),
                        settings.slim * Self.maxSlim * amount, settings.eyes * Self.maxEyes * amount])
        return output?.composited(over: image).cropped(to: bounds) ?? image
    }

    private func eye(_ points: [CGPoint]) -> CIVector {
        let center = points.mean
        let halfWidth = points.map { ($0 - center).length }.max() ?? 1
        return CIVector(x: center.x, y: center.y, z: max(halfWidth * 2.1, 1))
    }
}
