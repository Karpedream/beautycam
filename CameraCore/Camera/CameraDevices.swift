import AVFoundation

struct Lens: Identifiable, Equatable {
    let label: String
    let zoom: CGFloat
    var id: CGFloat { zoom }
}

/// Chooses cameras and formats by what each device reports, never by model name.
enum CameraDevices {
    /// iPhone Duo's front cameras. Named by raw value because this SDK predates them;
    /// other devices simply don't have them.
    static let duoOuter = AVCaptureDevice.DeviceType(rawValue: "AVCaptureDeviceTypeBuiltInOuterUltraWideCamera")
    static let duoInner = AVCaptureDevice.DeviceType(rawValue: "AVCaptureDeviceTypeBuiltInInnerUltraWideCamera")

    static func camera(front: Bool, mode: CameraMode, isUnfolded: Bool, depth: Bool = false) -> AVCaptureDevice? {
        let position: AVCaptureDevice.Position = front ? .front : .back
        var types: [AVCaptureDevice.DeviceType]
        if front {
            types = isUnfolded ? [duoInner, duoOuter] : [duoOuter, duoInner]
            // Only the Face ID camera measures depth live.
            if depth { types.insert(.builtInTrueDepthCamera, at: 0) }
            types += [.builtInUltraWideCamera, .builtInTrueDepthCamera, .builtInWideAngleCamera]
        } else {
            types = [.builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera, .builtInWideAngleCamera]
        }
        let found = AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video, position: position).devices
        let ordered = types.reduce(into: [AVCaptureDevice]()) { list, type in
            if let camera = found.first(where: { $0.deviceType == type }), !list.contains(camera) { list.append(camera) }
        }.filter {
            // Some iPads have an ultra wide front camera meant only for Center Stage.
            !(front && $0.deviceType == .builtInUltraWideCamera) || hasSquareSensor($0)
        }
        switch mode {
        case .slowMotion: return ordered.reversed().first { !slowMotionFormats($0).isEmpty } ?? ordered.first
        case .cinematic: return ordered.first(where: supportsCinematic)
        default: return ordered.first
        }
    }

    static func modes(front: Bool, isUnfolded: Bool) -> [CameraMode] {
        CameraMode.allCases.filter { mode in
            guard let camera = camera(front: front, mode: mode, isUnfolded: isUnfolded) else { return mode == .photo }
            return mode != .slowMotion || !slowMotionFormats(camera).isEmpty
        }
    }

    /// iPhone 17 and later front cameras can frame tall or wide without turning the phone.
    static func hasSquareSensor(_ device: AVCaptureDevice) -> Bool {
        guard #available(iOS 26, *) else { return false }
        return device.formats.contains { !$0.supportedDynamicAspectRatios.isEmpty }
    }

    static func supportsCinematic(_ device: AVCaptureDevice) -> Bool {
        guard #available(iOS 26, *) else { return false }
        return device.formats.contains { $0.isCinematicVideoCaptureSupported }
    }

    static func videoFormats(_ device: AVCaptureDevice) -> [Preferences.VideoFormat] {
        [(1080, 30), (1080, 60), (2160, 24), (2160, 30), (2160, 60), (2160, 120)]
            .map { Preferences.VideoFormat(height: $0.0, fps: $0.1) }
            .filter { format(on: device, for: $0) != nil }
    }

    static func slowMotionFormats(_ device: AVCaptureDevice) -> [Preferences.VideoFormat] {
        [(1080, 120), (1080, 240), (2160, 120)]
            .map { Preferences.VideoFormat(height: $0.0, fps: $0.1) }
            .filter { format(on: device, for: $0) != nil }
    }

    /// The closest choice a camera offers, because front cameras often have fewer: the same size at the nearest
    /// lower speed if there is one, or else the same size, or else the nearest speed.
    static func nearest(_ wanted: Preferences.VideoFormat, in offered: [Preferences.VideoFormat]) -> Preferences.VideoFormat? {
        let sameSize = offered.filter { $0.height == wanted.height }
        return sameSize.filter { $0.fps <= wanted.fps }.max { $0.fps < $1.fps }
            ?? (sameSize.isEmpty ? offered : sameSize).min { abs($0.fps - wanted.fps) < abs($1.fps - wanted.fps) }
    }

    static func format(on device: AVCaptureDevice, for wanted: Preferences.VideoFormat, wideFraming: Bool = false,
                       hdr: Bool = false, cinematic: Bool = false) -> AVCaptureDevice.Format? {
        // Sizes are named for a phone on its side, also on square sensors: 1920 x 1080 gives tall video on an
        // upright phone. Square sensors have the opposite sizes too, which frame wide without turning it.
        let long = Int32(wanted.height * 16 / 9), short = Int32(wanted.height)
        let size = hasSquareSensor(device) && wideFraming ? (short, long) : (long, short)
        let matches = device.formats.filter { format in
            let dimensions = format.formatDescription.dimensions
            guard dimensions.width == size.0, dimensions.height == size.1,
                  format.videoSupportedFrameRateRanges.contains(where: { $0.minFrameRate <= Double(wanted.fps) && $0.maxFrameRate >= Double(wanted.fps) })
            else { return false }
            if #available(iOS 26, *), cinematic { return format.isCinematicVideoCaptureSupported }
            return !cinematic
        }
        func tenBit(_ format: AVCaptureDevice.Format) -> Bool {
            format.supportedColorSpaces.contains(.HLG_BT2020)
        }
        func photoSize(_ format: AVCaptureDevice.Format) -> Int {
            format.supportedMaxPhotoDimensions.map { Int($0.width) * Int($0.height) }.max() ?? 0
        }
        // Prefer the wanted range of brightness, then the format that also takes the best stills.
        return matches.max { a, b in
            let rankA = tenBit(a) == hdr ? 1 : 0, rankB = tenBit(b) == hdr ? 1 : 0
            return rankA != rankB ? rankA < rankB : photoSize(a) < photoSize(b)
        }
    }

    static func photoSizes(_ format: AVCaptureDevice.Format) -> [CMVideoDimensions] {
        format.supportedMaxPhotoDimensions.sorted { megapixels($0) < megapixels($1) }
    }

    static func megapixels(_ size: CMVideoDimensions) -> Int {
        Int((Double(size.width) * Double(size.height) / 1_000_000).rounded())
    }

    // MARK: Zoom

    /// The usual view of front cameras, in degrees across the long side.
    private static let frontView = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front)?
        .formats.map(\.videoFieldOfView).max()

    /// Turns a zoom factor into the zoom people know. Square front cameras report a 1x that is much closer than
    /// Apple's Camera shows, so theirs is matched to the usual front view instead.
    static func multiplier(_ device: AVCaptureDevice) -> CGFloat {
        guard device.position == .front, hasSquareSensor(device), let frontView else { return device.displayVideoZoomFactorMultiplier }
        let size = device.activeFormat.formatDescription.dimensions
        return 1 / normalZoom(view: device.activeFormat.videoFieldOfView, width: size.width, height: size.height, matching: frontView)
    }

    /// How far to zoom a picture `view` degrees wide so that its long side shows `target` degrees.
    static func normalZoom(view: Float, width: Int32, height: Int32, matching target: Float) -> CGFloat {
        func half(_ degrees: Float) -> CGFloat { tan(CGFloat(degrees) * .pi / 360) }
        guard view > 0, target > 0, width > 0 else { return 1 }
        return max(1, half(view) * CGFloat(max(width, height)) / CGFloat(width) / half(target))
    }

    /// The number to show for a zoom. The widest view keeps the name iOS gives it, such as .5.
    static func shownZoom(_ zoom: CGFloat, multiplier: CGFloat, widest: CGFloat) -> CGFloat {
        let value = zoom * multiplier
        guard value < 1, multiplier < 1 else { return value }
        return widest + (value - multiplier) / (1 - multiplier) * (1 - widest)
    }

    /// The telephoto camera to use while measuring depth. Zooms are on the scale of the main camera.
    struct Telephoto: Equatable {
        let zoom: CGFloat
        /// Multiply a zoom by this to get the zoom factor of the telephoto's own device.
        let scale: CGFloat

        /// Whether to use it for a zoom. Once in use it stays a little below its zoom, so small moves don't switch cameras.
        func isWanted(at wanted: CGFloat, inUse: Bool) -> Bool { wanted >= zoom * (inUse ? 0.9 : 0.999) }
    }

    /// Triple cameras measure depth with the two widest lenses, so they only crop the main one to get closer.
    /// The wide and telephoto pair measures depth with the telephoto itself.
    static func depthTelephoto(for main: AVCaptureDevice) -> (device: AVCaptureDevice, telephoto: Telephoto)? {
        guard main.deviceType == .builtInTripleCamera,
              let pair = AVCaptureDevice.default(.builtInDualCamera, for: .video, position: main.position),
              let factor = pair.virtualDeviceSwitchOverVideoZoomFactors.first.map({ CGFloat($0.doubleValue) }),
              pair.formats.contains(where: { format in
                  !format.supportedDepthDataFormats.isEmpty && format.supportedVideoZoomRangesForDepthDataDelivery.contains { $0.contains(factor) }
              }) else { return nil }
        let scale = multiplier(main) / multiplier(pair)
        return (pair, Telephoto(zoom: factor / scale, scale: scale))
    }

    /// Zooms at which the camera can also measure depth, if it can at `zoom`, or else at 1x.
    static func depthZoomRange(_ device: AVCaptureDevice, at zoom: CGFloat? = nil) -> ClosedRange<CGFloat>? {
        let normal = zoom ?? 1 / multiplier(device)
        guard device.activeFormat.supportedDepthDataFormats.contains(where: { $0.formatDescription.dimensions.width > 0 }) else { return nil }
        return device.activeFormat.supportedVideoZoomRangesForDepthDataDelivery.first { $0.contains(normal) }
    }

    static func zoomRange(_ device: AVCaptureDevice, cinematic: Bool = false, depth: Bool = false) -> ClosedRange<CGFloat> {
        if depth, let range = depthZoomRange(device) { return range }
        if #available(iOS 26, *), cinematic, device.activeFormat.isCinematicVideoCaptureSupported {
            let format = device.activeFormat
            return format.videoMinZoomFactorForCinematicVideo...max(format.videoMinZoomFactorForCinematicVideo, format.videoMaxZoomFactorForCinematicVideo)
        }
        let low = device.minAvailableVideoZoomFactor, high = device.maxAvailableVideoZoomFactor
        let recommended = device.activeFormat.systemRecommendedVideoZoomRange?.upperBound ?? 15 / multiplier(device)
        return low...max(low, min(high, recommended))
    }

    static func lenses(_ device: AVCaptureDevice, cinematic: Bool = false, depth: Bool = false, telephoto: Telephoto? = nil) -> [Lens] {
        let multiplier = multiplier(device)
        var range = zoomRange(device, cinematic: cinematic, depth: depth)
        if let telephoto { range = range.lowerBound...max(range.lowerBound, telephoto.zoom) }
        var factors = [range.lowerBound, 1 / multiplier]
        factors += device.virtualDeviceSwitchOverVideoZoomFactors.map { CGFloat($0.doubleValue) }
        factors += device.activeFormat.secondaryNativeResolutionZoomFactors
        if let telephoto { factors.append(telephoto.zoom) }
        // Single cameras still offer a 2x crop.
        if factors.map({ $0 * multiplier }).max() ?? 1 <= 1.01 { factors.append(2 / multiplier) }
        return lenses(factors: factors, multiplier: multiplier, widest: device.displayVideoZoomFactorMultiplier, range: range)
    }

    static func lenses(factors: [CGFloat], multiplier: CGFloat, widest: CGFloat, range: ClosedRange<CGFloat>) -> [Lens] {
        Set(factors.map { ($0 * 100).rounded() / 100 })
            .filter(range.contains)
            .sorted()
            .map { Lens(label: zoomLabel(shownZoom($0, multiplier: multiplier, widest: widest)), zoom: $0) }
    }

    /// Written like Apple's Camera: .5, 1, 2, 4.3
    static func zoomLabel(_ zoom: CGFloat, locale: Locale = .current) -> String {
        let rounded = (zoom * 10).rounded() / 10
        let text = Double(rounded).formatted(.number.precision(.fractionLength(0...1)).locale(locale))
        return rounded < 1 ? String(text.dropFirst()) : text
    }
}
