import CoreImage
import Foundation
import ImageIO

/// Applies beauty effects and cropping to a finished photo file and returns a new one.
final class PhotoProcessor {
    enum Failure: Error { case unreadable, renderFailed }

    private let analyzer = FaceAnalyzer()
    private let pipeline = BeautyPipeline()
    private let context = CIContext(options: [.cacheIntermediates: false])

    func process(_ data: Data, settings: BeautySettings, ratio: CGFloat? = nil,
                 jpeg: Bool = false, keepsDepth: Bool = false) throws -> Data {
        if keepsDepth, ratio == nil, let output = try processKeepingDepth(data, settings, jpeg: jpeg) { return output }
        guard settings.hasEffect || ratio != nil else { return data }
        guard let source = CIImage(data: data, options: [.applyOrientationProperty: true]) else {
            throw Failure.unreadable
        }
        var image = source.movedToOrigin
        if settings.hasEffect {
            let analysis = try analyze(image, settings)
            var remaining = settings
            if settings.blur > 0, let blurred = depthBlur(data, like: source, blur: settings.blur) {
                image = blurred
                remaining.blur = 0
            }
            image = pipeline.apply(remaining, to: image, analysis: analysis)
        }
        // Crop last, so faces near the edge are still found.
        return try encode(image.cropped(to: Self.crop(image.extent, to: ratio)).movedToOrigin, like: source, jpeg: jpeg)
    }

    /// The blur of a photo saved with its depth, for Photos to show from the start. Nil if it has no depth.
    func portraitEdit(_ data: Data, blur: Double, jpeg: Bool = false) throws -> PortraitEdit? {
        guard blur > 0, let source = CIImage(data: data, options: [.applyOrientationProperty: true]),
              let blurred = depthBlur(data, like: source.movedToOrigin, blur: blur) else { return nil }
        return PortraitEdit(picture: try encode(blurred, like: source, jpeg: jpeg), isJPEG: jpeg, aperture: BeautySettings.aperture(blur: blur))
    }

    /// Writes an upright picture with the original's details.
    private func encode(_ image: CIImage, like source: CIImage, jpeg: Bool) throws -> Data {
        var properties = source.properties
        properties[kCGImagePropertyOrientation as String] = 1
        if var tiff = properties[kCGImagePropertyTIFFDictionary as String] as? [String: Any] {
            tiff[kCGImagePropertyTIFFOrientation as String] = 1
            properties[kCGImagePropertyTIFFDictionary as String] = tiff
        }
        // Apple's private notes describe the untouched capture, so they no longer apply.
        properties[kCGImagePropertyMakerAppleDictionary as String] = nil

        let space = source.colorSpace.flatMap { $0.model == .rgb ? $0 : nil }
            ?? CGColorSpace(name: CGColorSpace.displayP3)!
        let quality = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
        let final = image.settingProperties(properties)
        let output = jpeg
            ? context.jpegRepresentation(of: final, colorSpace: space, options: [quality: 0.92])
            : context.heifRepresentation(of: final, format: .RGBA8, colorSpace: space, options: [quality: 0.92])
        guard let output else { throw Failure.renderFailed }
        return output
    }

    /// Everything the camera measured, for Photos to blur with.
    private static let depthTypes = [
        kCGImageAuxiliaryDataTypeDisparity, kCGImageAuxiliaryDataTypeDepth, kCGImageAuxiliaryDataTypePortraitEffectsMatte,
        kCGImageAuxiliaryDataTypeSemanticSegmentationSkinMatte, kCGImageAuxiliaryDataTypeSemanticSegmentationHairMatte,
        kCGImageAuxiliaryDataTypeSemanticSegmentationTeethMatte, kCGImageAuxiliaryDataTypeSemanticSegmentationGlassesMatte,
        kCGImageAuxiliaryDataTypeSemanticSegmentationSkyMatte
    ]

    /// Applies everything but the blur, which is saved as depth and a chosen aperture, as Apple's Camera does,
    /// so it can be changed later in Photos. Nil if the photo has no depth.
    private func processKeepingDepth(_ data: Data, _ settings: BeautySettings, jpeg: Bool) throws -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let stored = CIImage(data: data) else { throw Failure.unreadable }
        let measured = Self.depthTypes.compactMap { type in
            CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, type).map { (type, $0 as NSDictionary) }
        }
        guard let first = measured.first?.0, first == kCGImageAuxiliaryDataTypeDisparity || first == kCGImageAuxiliaryDataTypeDepth else { return nil }
        var effects = settings
        effects.blur = 0
        // The camera's own file is best when there is nothing to change.
        if !effects.hasEffect, settings.blur == BeautySettings.portraitBlur { return data }

        // Depth is laid out like the stored picture, so the result is turned back to match it.
        let turn = (stored.properties[kCGImagePropertyOrientation as String] as? UInt32).flatMap(CGImagePropertyOrientation.init) ?? .up
        let back: CGImagePropertyOrientation = turn == .right ? .left : turn == .left ? .right : turn
        var image = stored.oriented(turn).movedToOrigin
        if effects.hasEffect { image = pipeline.apply(effects, to: image, analysis: try analyze(image, effects)) }
        image = image.oriented(back).movedToOrigin

        let space = stored.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.displayP3)!
        let output = NSMutableData()
        guard let picture = context.createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: space),
              let file = CGImageDestinationCreateWithData(output, (jpeg ? "public.jpeg" : "public.heic") as CFString, 1, nil)
        else { throw Failure.renderFailed }
        var properties = Self.portrait(stored.properties)
        properties[kCGImageDestinationLossyCompressionQuality as String] = 0.92
        CGImageDestinationAddImage(file, picture, properties as CFDictionary)
        for (type, info) in measured {
            CGImageDestinationAddAuxiliaryDataInfo(file, type, type == first ? Self.setting(aperture: BeautySettings.aperture(blur: settings.blur), in: info) : info)
        }
        guard CGImageDestinationFinalize(file) else { throw Failure.renderFailed }
        return output as Data
    }

    /// The camera's standard mark for a Portrait, which gives the photo its Portrait label in Photos.
    static func portrait(_ properties: [String: Any]) -> [String: Any] {
        let exif = kCGImagePropertyExifDictionary as String
        var marked = properties
        marked[exif] = (properties[exif] as? [String: Any] ?? [:]).merging([kCGImagePropertyExifCustomRendered as String: 8]) { $1 }
        return marked
    }

    /// The aperture Photos starts from.
    private static func setting(aperture: Double, in info: NSDictionary) -> NSDictionary {
        let key = kCGImageAuxiliaryDataInfoMetadata as String
        let copy = NSMutableDictionary(dictionary: info)
        let metadata = info[key].flatMap { CGImageMetadataCreateMutableCopy($0 as! CGImageMetadata) } ?? CGImageMetadataCreateMutable()
        let prefix = "depthBlurEffect"
        CGImageMetadataRegisterNamespaceForPrefix(metadata, "http://ns.apple.com/depthBlurEffect/1.0/" as CFString, prefix as CFString, nil)
        CGImageMetadataSetValueWithPath(metadata, nil, "\(prefix):SimulatedAperture" as CFString, String(format: "%.2f", aperture) as CFString)
        copy[key] = metadata
        return copy
    }

    /// Apple's Portrait effect, using the depth and outline the camera stored in the photo. Nil if it has none.
    private func depthBlur(_ data: Data, like source: CIImage, blur: Double) -> CIImage? {
        guard let filter = context.depthBlurEffectFilter(forImageData: data, options: nil) else { return nil }
        filter.setValue(BeautySettings.aperture(blur: blur), forKey: "inputAperture")
        guard let input = filter.value(forKey: kCIInputImageKey) as? CIImage,
              var output = filter.outputImage?.cropped(to: input.extent) else { return nil }
        // The filter works on the photo as stored, before it is turned upright.
        if let value = CIImage(data: data)?.properties[kCGImagePropertyOrientation as String] as? UInt32,
           let orientation = CGImagePropertyOrientation(rawValue: value) {
            output = output.oriented(orientation)
        }
        output = output.movedToOrigin
        return output.extent.size == source.extent.size ? output : nil
    }

    /// The largest centered area whose long side is `ratio` times its short side, keeping the photo tall or wide. Whole, even pixels.
    static func crop(_ rect: CGRect, to ratio: CGFloat?) -> CGRect {
        guard let ratio, rect.width > 0, rect.height > 0 else { return rect }
        let isTall = rect.height >= rect.width
        let shape = isTall ? 1 / ratio : ratio
        let width = min(rect.width, rect.height * shape), height = min(rect.height, rect.width / shape)
        let size = CGSize(width: (width / 2).rounded(.down) * 2, height: (height / 2).rounded(.down) * 2)
        return CGRect(x: (rect.midX - size.width / 2).rounded(.down), y: (rect.midY - size.height / 2).rounded(.down),
                      width: size.width, height: size.height)
    }

    private func analyze(_ image: CIImage, _ settings: BeautySettings) throws -> FaceAnalysis {
        // Vision needs far less detail than the photo has.
        let scale = min(1, 2048 / max(image.extent.width, image.extent.height))
        let small = image.transformed(by: .init(scaleX: scale, y: scale), highQualityDownsample: true)
        guard let cgImage = context.createCGImage(small, from: small.extent.integral) else { throw Failure.renderFailed }
        // Without a person mask the other effects still work, so that alone shouldn't lose the edit.
        return FaceAnalysis(faces: settings.needsFaces ? try analyzer.faces(in: cgImage) : [],
                            personMask: settings.needsPersonMask ? try? analyzer.personMask(in: cgImage, quality: .best) : nil)
    }
}
