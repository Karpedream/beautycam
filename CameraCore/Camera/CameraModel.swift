@preconcurrency import AVFoundation
import CoreImage
import CoreLocation
import Observation
import UIKit

/// What the camera is doing, for the interface. What views read lives on the main actor; the
/// session and its device are only touched on `sessionQueue`, and frames on `frameQueue`.
@MainActor
@Observable
final class CameraModel: NSObject {
    enum Status { case starting, running, denied, interrupted, unavailable }

    private(set) var status = Status.starting
    private(set) var mode = CameraMode.photo
    private(set) var modes: [CameraMode] = [.photo]
    private(set) var isFront = false
    private(set) var lenses: [Lens] = []
    private(set) var zoom: CGFloat = 1
    private(set) var zoomMultiplier: CGFloat = 1
    /// What iOS calls this camera's widest view.
    private var widestZoom: CGFloat = 1
    /// The front camera can frame wide without turning the phone (iPhone 17 and later).
    private(set) var canReframe = false
    private(set) var isWideFraming = false
    private(set) var support = Support()
    /// Width divided by height of the preview frames.
    private(set) var frameAspect: CGFloat = 3 / 4
    private(set) var iconAngle: Double = 0
    private(set) var lastPhoto: UIImage?
    private(set) var isCapturing = false
    private(set) var pendingPhotos = 0
    private(set) var burstCount = 0
    private(set) var countdown: Int?
    private(set) var recording: Recording?
    private(set) var link: URL?
    private(set) var isFocusLocked = false
    /// Changes each time the view should play the flip or mode change animation.
    private(set) var flipCount = 0
    var message: String?
    var showsMessage: Bool {
        get { message != nil }
        set { if !newValue { message = nil } }
    }

    var preferences: Preferences { didSet { preferencesChanged(from: oldValue) } }
    var isComparing = false { didSet { updateLiveSettings() } }
    /// Height divided by width of the screen, long side first.
    private(set) var screenRatio: CGFloat = 19.5 / 9
    var exposureBias: Float = 0 { didSet { applyExposureBias() } }
    /// The main camera's zooms while the session measures depth, which limits them, or nil if it doesn't.
    private var depthZooms: ClosedRange<CGFloat>?
    /// The telephoto that measures depth, if there is one, and whether it is in use.
    @ObservationIgnored private var telephoto: CameraDevices.Telephoto?
    @ObservationIgnored private var usesTelephoto = false

    struct Support: Equatable {
        var flash = false
        var torch = false
        var live = false
        var raw = false
        var megapixels: [Int] = []
        /// A size only available for photos without effects or cropping.
        var untouchedOnly: Int?
        var videoFormats: [Preferences.VideoFormat] = []
        var slowMotionFormats: [Preferences.VideoFormat] = []
        /// What this camera records now. It differs from the chosen format if the camera doesn't offer that.
        var video: Preferences.VideoFormat?
    }

    struct Recording: Equatable {
        var elapsed: TimeInterval = 0
        var since: Date? = Date()
        var isLocked = true
        var isPaused: Bool { since == nil }
        func seconds(at date: Date) -> TimeInterval { elapsed + (since.map { max(0, date.timeIntervalSince($0)) } ?? 0) }
    }

    /// Everything that needs the camera session rebuilt when it changes.
    private struct Setup: Equatable {
        var front: Bool
        var mode: CameraMode
        var isWideFraming: Bool
        var isUnfolded: Bool
        /// Measure depth with the telephoto.
        var telephoto = false
        /// These two only choose the first zoom, so changing them doesn't rebuild the session.
        var zoomsOut = false
        var startZoom: CGFloat?
        /// Apple's recorder gives the best video; effects need our own.
        var systemRecorder: Bool
        var video: Preferences.VideoFormat
        var hdr: Bool
        var raw: Bool
        /// Measure depth, for the best background blur.
        var depth: Bool
    }

    nonisolated(unsafe) let renderer = PreviewRenderer()
    let location = LocationProvider()

    nonisolated(unsafe) private let session = AVCaptureSession()
    nonisolated(unsafe) private let photoOutput = AVCapturePhotoOutput()
    nonisolated(unsafe) private let videoOutput = AVCaptureVideoDataOutput()
    nonisolated(unsafe) private let audioOutput = AVCaptureAudioDataOutput()
    nonisolated(unsafe) private let movieOutput = AVCaptureMovieFileOutput()
    nonisolated(unsafe) private let codeOutput = AVCaptureMetadataOutput()
    nonisolated(unsafe) private let depthOutput = AVCaptureDepthDataOutput()
    nonisolated private let sessionQueue = DispatchQueue(label: "camera.session")
    nonisolated private let frameQueue = DispatchQueue(label: "camera.frames", qos: .userInteractive)
    nonisolated private let audioQueue = DispatchQueue(label: "camera.audio", qos: .userInitiated)
    nonisolated private let processingQueue = DispatchQueue(label: "camera.processing", qos: .userInitiated)
    nonisolated(unsafe) private let live = LiveBeauty()
    nonisolated(unsafe) private let processor = PhotoProcessor()
    nonisolated private let recordingContext = CIContext(options: [.cacheIntermediates: false, .name: "Recording"])
    private let savesPreferences: Bool

    // sessionQueue
    @ObservationIgnored nonisolated(unsafe) private var device: AVCaptureDevice?
    @ObservationIgnored nonisolated(unsafe) private var isPrepared = false
    @ObservationIgnored nonisolated(unsafe) private var captures: [Int64: PhotoCapture] = [:]

    // Read by frameQueue and audioQueue, guarded by `lock`.
    nonisolated private let lock = NSLock()
    @ObservationIgnored nonisolated(unsafe) private var liveSettings = BeautySettings.default
    @ObservationIgnored nonisolated(unsafe) private var showsSplit = false
    @ObservationIgnored nonisolated(unsafe) private var liveOrientation = CGImagePropertyOrientation.up
    /// False while switching cameras, until the new camera's angle is known.
    @ObservationIgnored nonisolated(unsafe) private var showsFrames = false
    @ObservationIgnored nonisolated(unsafe) private var frameInterval = 1
    @ObservationIgnored nonisolated(unsafe) private var recorder: FrameRecorder?
    @ObservationIgnored nonisolated(unsafe) private var frameCount = 0 // frameQueue
    @ObservationIgnored nonisolated(unsafe) private var disparity: CIImage? // frameQueue

    // main
    @ObservationIgnored private var applied: Setup?
    private var isUnfolded = false
    @ObservationIgnored private var crowd = Crowd()
    /// Set once the user zooms or reframes, until the camera is switched.
    private var framesByHand = false
    private var rotation: AVCaptureDevice.RotationCoordinator?
    @ObservationIgnored private var rotationObservers: [NSKeyValueObservation] = []
    private var previewAngle: CGFloat = 90
    @ObservationIgnored private var countdownTask: Task<Void, Never>?
    @ObservationIgnored private var burstTask: Task<Void, Never>?
    @ObservationIgnored private var linkTask: Task<Void, Never>?
    @ObservationIgnored private var movieWork: BackgroundWork?
    private var wantsToRun = false
    @ObservationIgnored private var lastFlash = Date.distantPast

    init(preferences: Preferences = .load(), savesPreferences: Bool = true) {
        var initial = preferences
        if !preferences.preserveBeauty { initial.beauty = .default }
        self.preferences = initial
        self.savesPreferences = savesPreferences
        super.init()
        mode = preferences.preserveMode ? preferences.mode : .photo
        updateLiveSettings()
        renderer.onAspectChange = { [weak self] in self?.frameAspect = $0 }
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(runtimeError), name: AVCaptureSession.runtimeErrorNotification, object: session)
        center.addObserver(self, selector: #selector(interrupted), name: AVCaptureSession.wasInterruptedNotification, object: session)
        center.addObserver(self, selector: #selector(interruptionEnded), name: AVCaptureSession.interruptionEndedNotification, object: session)
        center.addObserver(self, selector: #selector(subjectChanged), name: AVCaptureDevice.subjectAreaDidChangeNotification, object: nil)
        center.addObserver(self, selector: #selector(camerasChanged), name: AVCaptureDevice.wasDisconnectedNotification, object: nil)
        center.addObserver(self, selector: #selector(camerasChanged), name: AVCaptureDevice.wasConnectedNotification, object: nil)
    }

    // MARK: Running

    func start() {
        wantsToRun = true
        if savesPreferences {
            // The Settings app may have changed something while we were away.
            var latest = Preferences.load()
            latest.beauty = preferences.beauty
            if latest != preferences { preferences = latest }
        }
        updateLocation()
        #if targetEnvironment(simulator)
        showSample()
        #else
        Task {
            guard await AVCaptureDevice.requestAccess(for: .video) else { status = .denied; return }
            _ = await AVCaptureDevice.requestAccess(for: .audio)
            guard wantsToRun else { return }
            applySetup()
            sessionQueue.async { [self] in
                if device != nil, !session.isRunning { session.startRunning() }
                let running = session.isRunning
                DispatchQueue.main.async { self.status = running ? .running : .unavailable }
            }
        }
        #endif
    }

    func stop() {
        wantsToRun = false
        cancelCountdown()
        stopBurst()
        if recording != nil { stopRecording() }
        location.stop()
        sessionQueue.async { [self] in
            // A movie must finish writing before its session stops.
            if session.isRunning, !movieOutput.isRecording { session.stopRunning() }
        }
    }

    @objc nonisolated private func runtimeError() {
        DispatchQueue.main.async { [self] in if wantsToRun { start() } }
    }

    @objc nonisolated private func interrupted() {
        DispatchQueue.main.async { [self] in
            if recording != nil { stopRecording() }
            status = .interrupted
        }
    }

    @objc nonisolated private func interruptionEnded() {
        DispatchQueue.main.async { [self] in if wantsToRun { start() } }
    }

    /// Folding an iPhone Duo or unplugging a camera changes what is available.
    @objc nonisolated private func camerasChanged() {
        DispatchQueue.main.async { [self] in
            guard wantsToRun, recording == nil else { return }
            applied = nil
            applySetup()
        }
    }

    /// The view reports whether the screen is wide, which on an iPhone means it is unfolded.
    func setScreen(_ size: CGSize, isUnfolded unfolded: Bool) {
        if min(size.width, size.height) > 0 { screenRatio = max(size.width, size.height) / min(size.width, size.height) }
        guard unfolded != isUnfolded else { return }
        isUnfolded = unfolded
        applySetup()
    }

    // MARK: Session setup

    private var usesSystemRecorder: Bool {
        mode == .slowMotion || mode == .cinematic || (mode == .video && !preferences.beauty.hasEffect)
    }

    private func applySetup(zoom start: CGFloat? = nil) {
        #if !targetEnvironment(simulator)
        guard wantsToRun, recording == nil else { return }
        var video = mode == .slowMotion ? preferences.slowMotion : mode == .cinematic ? .init(height: preferences.video.height, fps: 30) : preferences.video
        if mode == .video, !usesSystemRecorder { video = .init(height: 1080, fps: min(video.fps, 30)) }
        if mode == .timeLapse { video = .init(height: 1080, fps: 30) }
        let depth = mode == .portrait || (mode == .photo && activeBeauty.isEnabled && activeBeauty.blur > 0)
        var setup = Setup(front: isFront, mode: mode, isWideFraming: isWideFraming, isUnfolded: isUnfolded,
                          systemRecorder: usesSystemRecorder, video: mode.isStill ? preferences.video : video,
                          hdr: usesSystemRecorder && mode == .video && preferences.hdrVideo,
                          raw: mode == .photo && preferences.photoFormat == .raw && !depth, depth: depth)
        // Other modes and sides start again at 1x.
        if !depth || isFront || applied?.mode != mode || applied?.front != isFront { usesTelephoto = false }
        setup.telephoto = usesTelephoto
        var comparable = setup
        if mode.isStill { comparable.video = .init(height: 0, fps: 0) }
        guard comparable != applied else { return }
        setup.zoomsOut = isWideFraming || (!framesByHand && crowd.framing != .single)
        setup.startZoom = start ?? (usesTelephoto ? zoom : nil)
        applied = comparable
        link = nil
        isFocusLocked = false
        lock.withLock { showsFrames = false }
        renderer.beginTransition()
        sessionQueue.async { [self] in configure(setup) }
        #endif
    }

    nonisolated private func configure(_ setup: Setup) {
        let availableModes = CameraDevices.modes(front: setup.front, isUnfolded: setup.isUnfolded)
        let main = CameraDevices.camera(front: setup.front, mode: setup.mode, isUnfolded: setup.isUnfolded, depth: setup.depth)
            ?? CameraDevices.camera(front: setup.front, mode: .photo, isUnfolded: setup.isUnfolded)
        let pair = setup.depth ? main.flatMap(CameraDevices.depthTelephoto) : nil
        // The zoom factor of the telephoto's device, while in use.
        let close = setup.telephoto ? pair.map { $0.telephoto.zoom * $0.telephoto.scale } : nil
        guard let camera = close == nil ? main : pair?.device,
              let input = device == camera ? currentInput : try? AVCaptureDeviceInput(device: camera) else {
            DispatchQueue.main.async { self.status = .unavailable }
            return
        }
        var setup = setup
        let offered = setup.mode == .slowMotion ? CameraDevices.slowMotionFormats(camera) : CameraDevices.videoFormats(camera)
        if setup.mode == .slowMotion || (setup.mode == .video && setup.systemRecorder) {
            setup.video = CameraDevices.nearest(setup.video, in: offered) ?? .init(height: 1080, fps: 30)
        }
        session.beginConfiguration()
        if !isPrepared { prepare() }

        // Turn off what the next format may not allow, before changing anything.
        if #available(iOS 26, *), let old = currentInput, old.isCinematicVideoCaptureEnabled {
            old.isCinematicVideoCaptureEnabled = false
        }
        if photoOutput.isPortraitEffectsMatteDeliveryEnabled { photoOutput.isPortraitEffectsMatteDeliveryEnabled = false }
        if photoOutput.isDepthDataDeliveryEnabled { photoOutput.isDepthDataDeliveryEnabled = false }
        if session.outputs.contains(depthOutput) { session.removeOutput(depthOutput) }
        if session.outputs.contains(movieOutput), !setup.systemRecorder { session.removeOutput(movieOutput) }
        if input !== currentInput {
            currentInput.map(session.removeInput)
            guard session.canAddInput(input) else {
                session.commitConfiguration()
                DispatchQueue.main.async { self.status = .unavailable }
                return
            }
            session.addInput(input)
        }
        device = camera

        if setup.mode.isStill {
            session.sessionPreset = .photo
        } else if let format = CameraDevices.format(on: camera, for: setup.video, wideFraming: setup.isWideFraming,
                                                    hdr: setup.hdr, cinematic: setup.mode == .cinematic)
                    ?? CameraDevices.format(on: camera, for: .init(height: 1080, fps: 30), wideFraming: setup.isWideFraming,
                                            cinematic: setup.mode == .cinematic) {
            session.sessionPreset = .inputPriority
            session.automaticallyConfiguresCaptureDeviceForWideColor = false
            withDevice {
                $0.activeFormat = format
                let fps = min(Double(setup.video.fps), format.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 30)
                let duration = CMTime(value: 1, timescale: CMTimeScale(fps))
                $0.activeVideoMinFrameDuration = duration
                $0.activeVideoMaxFrameDuration = duration
                let space: AVCaptureColorSpace = setup.hdr && format.supportedColorSpaces.contains(.HLG_BT2020) ? .HLG_BT2020 : .sRGB
                if format.supportedColorSpaces.contains(space) { $0.activeColorSpace = space }
            }
        } else {
            session.sessionPreset = session.canSetSessionPreset(.hd1920x1080) ? .hd1920x1080 : .high
        }
        if setup.mode.isStill { session.automaticallyConfiguresCaptureDeviceForWideColor = true }

        if setup.systemRecorder, !session.outputs.contains(movieOutput), session.canAddOutput(movieOutput) {
            session.addOutput(movieOutput)
        }
        if #available(iOS 26, *), setup.mode == .cinematic, input.isCinematicVideoCaptureSupported {
            // iOS stops the app if Cinematic runs with any detection types but its own, and it needs none.
            session.removeOutput(codeOutput)
            input.isCinematicVideoCaptureEnabled = true
        } else if !session.outputs.contains(codeOutput), session.canAddOutput(codeOutput) {
            session.addOutput(codeOutput)
        }

        // Preview-size frames are enough, unless they are what gets recorded.
        let recordsFrames = setup.mode == .timeLapse || (setup.mode == .video && !setup.systemRecorder)
        videoOutput.automaticallyConfiguresOutputBufferDimensions = false
        videoOutput.deliversPreviewSizedOutputBuffers = !recordsFrames
        if let connection = videoOutput.connection(with: .video), connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = setup.front
        }

        let hasDepth = setup.depth && addDepth(camera, front: setup.front, at: close)
        var support = Support()
        configurePhotos(setup, camera, &support)
        support.torch = camera.hasTorch
        support.videoFormats = CameraDevices.videoFormats(camera)
        support.slowMotionFormats = setup.mode == .slowMotion ? offered : []
        support.video = setup.mode.isStill ? nil : setup.video
        let isSquare = CameraDevices.hasSquareSensor(camera)
        var wanted: [AVMetadataObject.ObjectType] = setup.mode == .photo ? [.qr] : []
        if setup.front, setup.mode.isStill, isSquare { wanted.append(.face) }
        if session.outputs.contains(codeOutput) {
            codeOutput.metadataObjectTypes = wanted.filter(codeOutput.availableMetadataObjectTypes.contains)
        }
        configureControls(camera, scale: close == nil ? 1 : pair?.telephoto.scale ?? 1)
        session.commitConfiguration()

        if #available(iOS 26, *), setup.mode.isStill, isSquare {
            // Named for a phone on its side: measured on iPhone 17 Pro Max, 4x3 gives tall frames when it is upright.
            let ratio: AVCaptureDevice.AspectRatio = setup.isWideFraming ? .ratio3x4 : .ratio4x3
            withDevice {
                if $0.activeFormat.supportedDynamicAspectRatios.contains(ratio) { $0.setDynamicAspectRatio(ratio, completionHandler: nil) }
            }
        }
        let multiplier = CameraDevices.multiplier(camera), widest = camera.displayVideoZoomFactorMultiplier
        let range = CameraDevices.zoomRange(camera, cinematic: isCinematic, depth: hasDepth)
        let start = setup.startZoom ?? (isSquare && setup.zoomsOut ? range.lowerBound : 1 / multiplier)
        let initialZoom = close ?? min(max(start, range.lowerBound), range.upperBound)
        withDevice {
            $0.videoZoomFactor = initialZoom
            if $0.isLowLightBoostSupported { $0.automaticallyEnablesLowLightBoostWhenAvailable = true }
            if !isCinematic, $0.isFocusModeSupported(.continuousAutoFocus) { $0.focusMode = .continuousAutoFocus }
            if $0.isExposureModeSupported(.continuousAutoExposure) { $0.exposureMode = .continuousAutoExposure }
        }
        lock.withLock { frameInterval = setup.mode.isStill ? 1 : max(1, setup.video.fps / 60) }
        frameQueue.async { [self] in
            live.reset()
            disparity = nil
        }
        let telephoto = hasDepth ? pair?.telephoto : nil
        let lenses = CameraDevices.lenses(camera, cinematic: isCinematic, depth: hasDepth, telephoto: telephoto)
        DispatchQueue.main.async { [self] in
            modes = availableModes
            self.support = support
            // The telephoto keeps the zooms of the main camera, so the buttons and dial stay the same.
            if close == nil {
                self.lenses = lenses
                self.telephoto = telephoto
                zoomMultiplier = multiplier
                widestZoom = widest
                depthZooms = hasDepth ? range : nil
                // A zoom that is still moving has already gone further.
                if setup.startZoom == nil { zoom = initialZoom }
            }
            canReframe = isSquare
            exposureBias = 0
            updateTorch()
            follow(camera, front: setup.front)
        }
    }

    /// Photos carry the same depth, plus a finer outline of the person. sessionQueue only.
    nonisolated private func addDepth(_ camera: AVCaptureDevice, front: Bool, at zoom: CGFloat?) -> Bool {
        guard CameraDevices.depthZoomRange(camera, at: zoom) != nil, session.canAddOutput(depthOutput) else { return false }
        session.addOutput(depthOutput)
        guard let connection = depthOutput.connection(with: .depthData), photoOutput.isDepthDataDeliverySupported else {
            session.removeOutput(depthOutput)
            return false
        }
        depthOutput.isFilteringEnabled = true
        depthOutput.alwaysDiscardsLateDepthData = true
        depthOutput.setDelegate(self, callbackQueue: frameQueue)
        if connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = front
        }
        photoOutput.isDepthDataDeliveryEnabled = true
        if photoOutput.isPortraitEffectsMatteDeliverySupported { photoOutput.isPortraitEffectsMatteDeliveryEnabled = true }
        return true
    }

    /// Cinematic chooses focus itself, and iOS stops the app if focus is changed. sessionQueue only.
    nonisolated private var isCinematic: Bool {
        guard #available(iOS 26, *) else { return false }
        return currentInput?.isCinematicVideoCaptureEnabled == true
    }

    nonisolated private var currentInput: AVCaptureDeviceInput? {
        session.inputs.lazy.compactMap { $0 as? AVCaptureDeviceInput }.first { $0.device.hasMediaType(.video) }
    }

    nonisolated private func prepare() {
        // Opening the camera shouldn't stop the user's music.
        session.configuresApplicationAudioSessionToMixWithOthers = true
        if session.isMultitaskingCameraAccessSupported { session.isMultitaskingCameraAccessEnabled = true }
        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.setSampleBufferDelegate(self, queue: frameQueue)
        photoOutput.maxPhotoQualityPrioritization = .quality
        for output in [videoOutput, photoOutput, codeOutput] as [AVCaptureOutput] where session.canAddOutput(output) {
            session.addOutput(output)
        }
        codeOutput.setMetadataObjectsDelegate(self, queue: .main)
        if AVCaptureDevice.authorizationStatus(for: .audio) == .authorized, let microphone = AVCaptureDevice.default(for: .audio),
           let input = try? AVCaptureDeviceInput(device: microphone), session.canAddInput(input) {
            session.addInput(input)
            audioOutput.setSampleBufferDelegate(self, queue: audioQueue)
            if session.canAddOutput(audioOutput) { session.addOutput(audioOutput) }
        }
        isPrepared = true
    }

    nonisolated private func configurePhotos(_ setup: Setup, _ camera: AVCaptureDevice, _ support: inout Support) {
        let sizes = CameraDevices.photoSizes(camera.activeFormat)
        support.megapixels = Array(Set(sizes.map(CameraDevices.megapixels).filter { $0 >= 5 })).sorted()
        if let size = Self.photoSize(sizes, upTo: preferredMegapixels) { photoOutput.maxPhotoDimensions = size }
        let wantsLive = setup.mode == .photo && photoOutput.isLivePhotoCaptureSupported
        if photoOutput.isLivePhotoCaptureEnabled != wantsLive { photoOutput.isLivePhotoCaptureEnabled = wantsLive }
        support.live = wantsLive
        if photoOutput.isAutoDeferredPhotoDeliverySupported, sizes.contains(where: { $0.width == 5712 }) { support.untouchedOnly = 24 }
        updateDeferredDelivery()
        support.raw = photoOutput.isAppleProRAWSupported
        let wantsRaw = setup.raw && photoOutput.isAppleProRAWSupported
        if photoOutput.isAppleProRAWEnabled != wantsRaw { photoOutput.isAppleProRAWEnabled = wantsRaw }
        if photoOutput.isResponsiveCaptureSupported { photoOutput.isResponsiveCaptureEnabled = setup.mode.isStill }
        support.flash = photoOutput.supportedFlashModes.contains(.on)
    }

    /// Photos to be edited need their final pixels at once, so they can't be finished later. sessionQueue only.
    nonisolated private func updateDeferredDelivery() {
        let wanted = lock.withLock { wantsDeferred } && photoOutput.isAutoDeferredPhotoDeliverySupported
        if photoOutput.isAutoDeferredPhotoDeliveryEnabled != wanted { photoOutput.isAutoDeferredPhotoDeliveryEnabled = wanted }
    }

    /// What the next photo will really be saved as.
    var savedMegapixels: Int? {
        let sizes = support.megapixels.filter { $0 != support.untouchedOnly || !editsPhotos }
        return sizes.last { $0 <= preferences.megapixels + 1 } ?? sizes.first
    }

    private var editsPhotos: Bool { activeBeauty.hasEffect || cropRatio != nil }

    nonisolated private var preferredMegapixels: Int {
        lock.withLock { megapixels }
    }
    @ObservationIgnored nonisolated(unsafe) private var megapixels = 24 // guarded by `lock`
    @ObservationIgnored nonisolated(unsafe) private var wantsDeferred = false // guarded by `lock`

    nonisolated static func photoSize(_ sizes: [CMVideoDimensions], upTo megapixels: Int) -> CMVideoDimensions? {
        sizes.last { CameraDevices.megapixels($0) <= megapixels + 1 } ?? sizes.first
    }

    /// Sliders for the Camera Control button, on iPhones that have it.
    /// `scale` turns zooms of the main camera into zoom factors of this one.
    nonisolated private func configureControls(_ camera: AVCaptureDevice, scale: CGFloat) {
        guard session.supportsControls else { return }
        session.controls.forEach(session.removeControl)
        let zoomSlider = AVCaptureSystemZoomSlider(device: camera) { [weak self] factor in
            guard let self else { return }
            framesByHand = true
            let wanted = factor / scale
            if switchesTelephoto(at: wanted) { moveZoom(to: wanted, animated: false) } else { zoom = wanted }
        }
        let exposure = AVCaptureSystemExposureBiasSlider(device: camera) { _ in }
        let beauty = AVCaptureSlider(String(localized: "Beauty"), symbolName: "wand.and.sparkles", in: 0...1)
        beauty.value = lock.withLock { Float(liveSettings.smooth) }
        beauty.setActionQueue(.main) { [weak self] value in
            MainActor.assumeIsolated {
                self?.preferences.beauty.isEnabled = value > 0
                self?.preferences.beauty.smooth = Double(value)
            }
        }
        for control in [zoomSlider, exposure, beauty] as [AVCaptureControl] where session.canAddControl(control) {
            session.addControl(control)
        }
        session.setControlsDelegate(self, queue: sessionQueue)
    }

    // MARK: Rotation

    /// Sensors are mounted differently between iPhones and between their cameras, so every angle
    /// comes from the system instead of being assumed.
    private func follow(_ camera: AVCaptureDevice, front: Bool) {
        let coordinator = AVCaptureDevice.RotationCoordinator(device: camera, previewLayer: renderer.layer)
        rotation = coordinator
        rotationObservers = [\AVCaptureDevice.RotationCoordinator.videoRotationAngleForHorizonLevelPreview, \.videoRotationAngleForHorizonLevelCapture].map {
            coordinator.observe($0) { [weak self] _, _ in
                DispatchQueue.main.async { self?.updateRotation(front: front) }
            }
        }
        updateRotation(front: front)
    }

    private func updateRotation(front: Bool) {
        guard let rotation, front == isFront else { return }
        let upright = rotation.videoRotationAngleForHorizonLevelPreview
        let turn = rotation.videoRotationAngleForHorizonLevelCapture - upright
        previewAngle = upright
        let orientation = Self.previewOrientation(turn: turn, mirrored: front)
        iconAngle = Self.iconAngle(for: orientation)
        sessionQueue.async { [self] in
            // Depth has to be turned the same way, or the wrong parts would be blurred.
            for connection in [videoOutput.connection(with: .video), depthOutput.connection(with: .depthData)].compactMap({ $0 })
            where connection.videoRotationAngle != upright && connection.isVideoRotationAngleSupported(upright) {
                connection.videoRotationAngle = upright
            }
            lock.withLock {
                liveOrientation = orientation
                showsFrames = true
            }
        }
    }

    /// The preview always matches the screen; this says how to turn it to see faces upright.
    /// `turn` is how far the phone is from the screen's orientation, in the camera's own direction.
    nonisolated static func previewOrientation(turn: CGFloat, mirrored: Bool) -> CGImagePropertyOrientation {
        switch (Int(turn.rounded()) % 360 + 360) % 360 {
        case 90: return mirrored ? .left : .right
        case 180: return .down
        case 270: return mirrored ? .right : .left
        default: return .up
        }
    }

    /// Icons turn opposite to the image: if the scene's top is at the screen's right, so is theirs.
    nonisolated static func iconAngle(for orientation: CGImagePropertyOrientation) -> Double {
        switch orientation {
        case .left: 90
        case .right: -90
        case .down: 180
        default: 0
        }
    }

    // MARK: Preferences

    private func preferencesChanged(from old: Preferences) {
        guard preferences != old else { return }
        if savesPreferences { preferences.save() }
        if preferences.beauty != old.beauty { updateLiveSettings() }
        if preferences.portraitBlur != old.portraitBlur { updateLiveSettings() }
        if preferences.flash != old.flash { updateTorch() }
        if preferences.location != old.location { updateLocation() }
        lock.withLock { megapixels = preferences.megapixels }
        if preferences.megapixels != old.megapixels {
            let wanted = preferences.megapixels
            sessionQueue.async { [self] in
                if let device, let size = Self.photoSize(CameraDevices.photoSizes(device.activeFormat), upTo: wanted) {
                    photoOutput.maxPhotoDimensions = size
                }
            }
        }
        updateDeferredWish()
        if preferences.autoFrame, !old.autoFrame { framesByHand = false }
        applySetup()
    }

    private func updateLocation() {
        preferences.location && wantsToRun ? location.start() : location.stop()
    }

    /// The effects for the current mode, as used for both the preview and saved files.
    private var activeBeauty: BeautySettings {
        guard mode.allowsBeauty else { return .off }
        guard mode == .portrait else { return preferences.beauty }
        var settings = preferences.beauty.isEnabled ? preferences.beauty : .off
        settings.isEnabled = true
        settings.blur = preferences.portraitBlur
        return settings
    }

    /// What the Beauty panel shows: Portrait keeps its own blur.
    var panelBeauty: BeautySettings {
        get {
            var settings = preferences.beauty
            if mode == .portrait { settings.blur = preferences.portraitBlur }
            return settings
        }
        set {
            var changed = preferences
            changed.beauty = newValue
            if mode == .portrait {
                changed.portraitBlur = newValue.blur
                changed.beauty.blur = preferences.beauty.blur
            }
            preferences = changed
        }
    }

    var flash: AVCaptureDevice.FlashMode {
        get { .init(rawValue: preferences.flash) ?? .auto }
        set { preferences.flash = newValue.rawValue }
    }

    var timerSeconds: Int {
        get { preferences.timer }
        set { preferences.timer = newValue }
    }

    private func updateLiveSettings() {
        let settings = activeBeauty, split = isComparing
        lock.withLock {
            showsSplit = split
            liveSettings = settings
            megapixels = preferences.megapixels
        }
        updateDeferredWish()
        #if targetEnvironment(simulator)
        showSample()
        #endif
    }

    private func updateDeferredWish() {
        let wanted = mode == .photo && !editsPhotos && preferences.photoFormat != .raw && preferences.megapixels >= 24
        let changed = lock.withLock { () -> Bool in defer { wantsDeferred = wanted }; return wantsDeferred != wanted }
        if changed { sessionQueue.async { [self] in if isPrepared { updateDeferredDelivery() } } }
    }

    // MARK: Controls

    func select(_ newMode: CameraMode) {
        guard newMode != mode, modes.contains(newMode), recording == nil, countdown == nil else { return }
        mode = newMode
        preferences.mode = newMode
        updateLiveSettings()
        applySetup()
    }

    func selectMode(offset: Int) {
        guard let index = modes.firstIndex(of: mode), modes.indices.contains(index + offset) else { return }
        select(modes[index + offset])
    }

    func flip() {
        guard status == .running, !isCapturing, recording == nil else { return }
        isFront.toggle()
        resetFraming()
        flipCount += 1
        let front = isFront, unfolded = isUnfolded
        sessionQueue.async { [self] in
            // The other side may not have this mode.
            let available = CameraDevices.modes(front: front, isUnfolded: unfolded)
            DispatchQueue.main.async { [self] in
                if !available.contains(mode) {
                    mode = mode.isStill ? .photo : .video
                    updateLiveSettings()
                }
                applySetup()
            }
        }
    }

    /// Opens ready in a mode, for Shortcuts. Works before the camera has started.
    func open(_ newMode: CameraMode, front: Bool) {
        guard recording == nil else { return }
        cancelCountdown()
        mode = newMode
        isFront = front
        resetFraming()
        updateLiveSettings()
        applySetup()
    }

    func toggleFraming() {
        guard canReframe, recording == nil else { return }
        framesByHand = true
        isWideFraming.toggle()
        applySetup()
    }

    // MARK: Shape and framing

    /// Long side divided by short side of the saved photo, or nil to keep all of it.
    /// A photo framed wide on an upright phone can't fill the screen, so it is kept whole.
    var cropRatio: CGFloat? {
        guard mode == .photo else { return nil }
        switch preferences.aspect {
        case .standard: return nil
        case .square: return 1
        case .wide: return 16 / 9
        case .full: return isWideFraming ? nil : screenRatio
        }
    }

    private func resetFraming() {
        isWideFraming = false
        framesByHand = false
        crowd = Crowd()
    }

    /// 1x for one person, all the way out for two.
    private func zoomToFit() {
        guard let range = zoomRange else { return }
        moveZoom(to: crowd.framing == .single ? 1 / zoomMultiplier : range.lowerBound, animated: true)
    }

    private func follow(faces: Int) {
        guard preferences.autoFrame, !framesByHand, isFront, canReframe, mode.isStill, status == .running,
              !isCapturing, burstTask == nil, recording == nil, crowd.update(faces: faces, at: Date()) else { return }
        let wide = crowd.framing == .group
        if wide != isWideFraming {
            isWideFraming = wide
            applySetup()
        } else {
            zoomToFit()
        }
    }

    /// Decides how much to fit in from the number of faces, ignoring brief changes.
    struct Crowd {
        enum Framing { case single, pair, group }
        private(set) var framing = Framing.single
        private var candidate: Framing?
        private var since = Date.distantPast

        /// Returns whether the framing changed.
        mutating func update(faces: Int, at now: Date) -> Bool {
            // Nobody in view says nothing about who is about to be.
            let wanted: Framing = faces == 0 ? framing : faces == 1 ? .single : faces == 2 ? .pair : .group
            guard wanted != framing else { candidate = nil; return false }
            if wanted != candidate { (candidate, since) = (wanted, now) }
            // Make room quickly, but close in slowly: people turn away for a moment.
            let isGrowing = wanted == .group || framing == .single
            guard now.timeIntervalSince(since) >= (isGrowing ? 0.6 : 2.5) else { return false }
            (framing, candidate) = (wanted, nil)
            return true
        }
    }

    /// Must run on `sessionQueue`.
    nonisolated private func withDevice(_ change: (AVCaptureDevice) -> Void) {
        guard let device, (try? device.lockForConfiguration()) != nil else { return }
        change(device)
        device.unlockForConfiguration()
    }

    func setZoom(_ factor: CGFloat, animated: Bool = false) {
        framesByHand = true
        moveZoom(to: factor, animated: animated)
    }

    private func moveZoom(to factor: CGFloat, animated: Bool) {
        guard let range = zoomRange else { return }
        var target = min(max(factor, range.lowerBound), range.upperBound)
        let ramps = animated && depthZooms == nil, switches = switchesTelephoto(at: target)
        if switches { usesTelephoto.toggle() }
        if let telephoto, let depthZooms {
            target = usesTelephoto ? telephoto.zoom : min(target, depthZooms.upperBound)
        }
        zoom = target
        if switches { return applySetup(zoom: target) }
        let scale = usesTelephoto ? telephoto?.scale ?? 1 : 1
        sessionQueue.async { [self] in
            withDevice {
                let safe = min(max(target * scale, $0.minAvailableVideoZoomFactor), $0.maxAvailableVideoZoomFactor)
                if ramps { $0.ramp(toVideoZoomFactor: safe, withRate: 16) } else { $0.videoZoomFactor = safe }
            }
        }
    }

    /// Changing cameras rebuilds the session, so it waits while a photo is being taken.
    private func switchesTelephoto(at wanted: CGFloat) -> Bool {
        guard let telephoto, depthZooms != nil, !isCapturing, burstTask == nil else { return false }
        return telephoto.isWanted(at: wanted, inUse: usesTelephoto) != usesTelephoto
    }

    var zoomText: String {
        CameraDevices.zoomLabel(CameraDevices.shownZoom(zoom, multiplier: zoomMultiplier, widest: widestZoom)) + "×"
    }

    var zoomRange: ClosedRange<CGFloat>? {
        #if targetEnvironment(simulator)
        return 1...30
        #else
        if let depthZooms {
            return telephoto.map { depthZooms.lowerBound...max(depthZooms.lowerBound, $0.zoom) } ?? depthZooms
        }
        return rotation?.device.map { CameraDevices.zoomRange($0, cinematic: mode == .cinematic) }
        #endif
    }

    /// `point` is in the preview, 0...1 from its top left.
    func focus(at point: CGPoint, locked: Bool = false) {
        exposureBias = 0
        isFocusLocked = locked
        let sensorPoint = Self.sensorPoint(fromPreview: point, angle: previewAngle, mirrored: isFront)
        setFocus(sensorPoint, focus: .autoFocus, exposure: .autoExpose, monitorsSubject: !locked)
    }

    /// Undoes the preview's mirroring and rotation. Both points are 0...1 from the top left.
    nonisolated static func sensorPoint(fromPreview point: CGPoint, angle: CGFloat, mirrored: Bool) -> CGPoint {
        let x = mirrored ? 1 - point.x : point.x, y = point.y
        switch (Int(angle.rounded()) % 360 + 360) % 360 {
        case 90: return CGPoint(x: y, y: 1 - x)
        case 180: return CGPoint(x: 1 - x, y: 1 - y)
        case 270: return CGPoint(x: 1 - y, y: x)
        default: return CGPoint(x: x, y: y)
        }
    }

    @objc nonisolated private func subjectChanged() {
        DispatchQueue.main.async { [self] in
            guard !isFocusLocked else { return }
            exposureBias = 0
            setFocus(CGPoint(x: 0.5, y: 0.5), focus: .continuousAutoFocus, exposure: .continuousAutoExposure, monitorsSubject: false)
        }
    }

    private func setFocus(_ point: CGPoint, focus: AVCaptureDevice.FocusMode, exposure: AVCaptureDevice.ExposureMode,
                          monitorsSubject: Bool) {
        sessionQueue.async { [self] in
            withDevice {
                if !isCinematic, $0.isFocusPointOfInterestSupported, $0.isFocusModeSupported(focus) {
                    $0.focusPointOfInterest = point
                    $0.focusMode = focus
                }
                if $0.isExposurePointOfInterestSupported, $0.isExposureModeSupported(exposure) {
                    $0.exposurePointOfInterest = point
                    $0.exposureMode = exposure
                }
                $0.isSubjectAreaChangeMonitoringEnabled = monitorsSubject
            }
        }
    }

    private func applyExposureBias() {
        let bias = exposureBias
        sessionQueue.async { [self] in
            withDevice { $0.setExposureTargetBias(min(max(bias, $0.minExposureTargetBias), $0.maxExposureTargetBias)) }
        }
    }

    /// In video modes the flash button is a steady light.
    private func updateTorch() {
        let wanted: AVCaptureDevice.TorchMode = mode.isStill ? .off
            : flash == .on ? .on : flash == .auto && recording != nil ? .auto : .off
        sessionQueue.async { [self] in
            withDevice {
                if $0.hasTorch, $0.isTorchAvailable, $0.torchMode != wanted, $0.isTorchModeSupported(wanted) { $0.torchMode = wanted }
            }
        }
    }

    // MARK: Photos

    /// The shutter, volume buttons and Camera Control all end up here.
    func shutterPressed() {
        guard status == .running else { return }
        if recording != nil { stopRecording(); return }
        if countdown != nil { cancelCountdown(); return }
        guard timerSeconds > 0 else { performShutter(); return }
        countdownTask = Task {
            for second in stride(from: timerSeconds, to: 0, by: -1) {
                countdown = second
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
            }
            countdown = nil
            performShutter()
        }
    }

    private func performShutter() {
        if mode.isStill { capture() } else { startRecording() }
    }

    private func cancelCountdown() {
        countdownTask?.cancel()
        countdown = nil
    }

    func startBurst() {
        guard status == .running, mode == .photo, burstTask == nil, recording == nil else { return }
        burstCount = 0
        burstTask = Task {
            while !Task.isCancelled, burstCount < 50 {
                if capture(isBurst: true) { burstCount += 1 }
                try? await Task.sleep(for: .milliseconds(150))
            }
        }
    }

    func stopBurst() {
        burstTask?.cancel()
        burstTask = nil
        burstCount = 0
    }

    /// Also takes stills while a video is recording.
    @discardableResult
    func capture(isBurst: Bool = false) -> Bool {
        // A limit on waiting photos keeps memory use safe.
        guard isBurst || !isCapturing, pendingPhotos < (isBurst ? 24 : 6) else { return false }
        #if targetEnvironment(simulator)
        captureSample()
        return true
        #else
        isCapturing = true
        pendingPhotos += 1
        var job = PhotoJob(beauty: activeBeauty, ratio: cropRatio,
                           format: preferences.photoFormat, keepsDepth: mode == .portrait, location: location.current, work: BackgroundWork("Saving photo"))
        let needsProcessing = job.beauty.hasEffect || job.ratio != nil
        if needsProcessing, job.format == .raw { job.format = .heif }
        let wantsLive = preferences.live && mode == .photo && !isBurst && !needsProcessing && job.format != .raw && recording == nil
        let flash = recording == nil && !isBurst ? self.flash : .off
        let mirrored = isFront && preferences.mirrorFront
        let angle = rotation?.videoRotationAngleForHorizonLevelCapture ?? previewAngle
        sessionQueue.async { [self] in
            guard session.isRunning, let connection = photoOutput.connection(with: .video), connection.isActive else {
                DispatchQueue.main.async { self.finish(.failure(CameraError.notReady), job) }
                return
            }
            if connection.isVideoRotationAngleSupported(angle) { connection.videoRotationAngle = angle }
            if connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = mirrored
            }
            let settings = photoSettings(format: job.format, live: wantsLive)
            settings.photoQualityPrioritization = isBurst ? .speed : .quality
            settings.maxPhotoDimensions = isBurst
                ? Self.photoSize(device.map { CameraDevices.photoSizes($0.activeFormat) } ?? [], upTo: 12) ?? photoOutput.maxPhotoDimensions
                : photoOutput.maxPhotoDimensions
            if photoOutput.supportedFlashModes.contains(flash) { settings.flashMode = flash }

            if job.keepsDepth || job.beauty.blur > 0, photoOutput.isDepthDataDeliveryEnabled {
                settings.isDepthDataDeliveryEnabled = true
                settings.isPortraitEffectsMatteDeliveryEnabled = photoOutput.isPortraitEffectsMatteDeliveryEnabled
            }

            let id = settings.uniqueID
            captures[id] = PhotoCapture(isPortrait: job.keepsDepth && job.ratio == nil, onShutter: {
                DispatchQueue.main.async { self.isCapturing = false }
            }, completion: { [self] result in
                sessionQueue.async { self.captures[id] = nil }
                switch result {
                case .success(let photo): process(photo, job)
                case .failure(let error): DispatchQueue.main.async { self.finish(.failure(error), job) }
                }
            })
            photoOutput.capturePhoto(with: settings, delegate: captures[id]!)
        }
        return true
        #endif
    }

    private struct PhotoJob {
        var beauty: BeautySettings
        var ratio: CGFloat?
        var format: Preferences.PhotoFormat
        /// Portrait saves its depth, so the blur can still be changed in Photos.
        var keepsDepth: Bool
        var location: CLLocation?
        var work: BackgroundWork
    }

    nonisolated private func photoSettings(format: Preferences.PhotoFormat, live: Bool) -> AVCapturePhotoSettings {
        if format == .raw, photoOutput.isAppleProRAWEnabled,
           let raw = photoOutput.availableRawPhotoPixelFormatTypes.first(where: AVCapturePhotoOutput.isAppleProRAWPixelFormat) {
            return AVCapturePhotoSettings(rawPixelFormatType: raw)
        }
        let codec: AVVideoCodecType = format == .jpeg ? .jpeg : .hevc
        let settings = photoOutput.availablePhotoCodecTypes.contains(codec)
            ? AVCapturePhotoSettings(format: [AVVideoCodecKey: codec]) : AVCapturePhotoSettings()
        if live, photoOutput.isLivePhotoCaptureEnabled {
            settings.livePhotoMovieFileURL = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).mov")
        }
        return settings
    }

    nonisolated private func process(_ photo: CapturedPhoto, _ job: PhotoJob) {
        processingQueue.async { [self] in
            // If an effect fails, keep the original rather than lose the moment.
            var output = photo, lostEffects = false
            if let data = photo.data {
                autoreleasepool {
                    do {
                        output.data = try processor.process(data, settings: job.beauty, ratio: job.ratio, jpeg: job.format == .jpeg,
                                                            keepsDepth: job.keepsDepth)
                    } catch { lostEffects = true }
                    if job.keepsDepth, photo.liveMovie == nil, !photo.isProxy, let data = output.data {
                        output.portrait = try? processor.portraitEdit(data, blur: job.beauty.blur, jpeg: job.format == .jpeg)
                    }
                }
            }
            let thumbnail = (output.portrait?.picture ?? output.data ?? output.raw).flatMap(Self.thumbnail)
            Task { [output, lostEffects] in
                let result: Result<UIImage?, Error>
                do {
                    try await MediaSaver.save(output, location: job.location)
                    result = .success(thumbnail)
                } catch {
                    result = .failure(error)
                }
                await MainActor.run {
                    self.finish(result, job)
                    if lostEffects, case .success = result {
                        self.message = String(localized: "Saved without beauty effects because they couldn't be applied.")
                    }
                }
            }
        }
    }

    nonisolated private static func thumbnail(_ data: Data) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 240
              ] as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }

    /// Shows the newest picture in the library until one is taken here.
    func showLibraryPhoto(_ image: UIImage) {
        if pendingPhotos == 0 { lastPhoto = image }
    }

    private func finish(_ result: Result<UIImage?, Error>, _ job: PhotoJob) {
        isCapturing = false
        pendingPhotos = max(0, pendingPhotos - 1)
        switch result {
        case .success(let image): lastPhoto = image ?? lastPhoto
        case .failure(let error): message = error.localizedDescription
        }
        job.work.end()
    }

    // MARK: Video

    /// - Parameter isLocked: false while the video lasts only as long as the shutter is held.
    func startRecording(isLocked: Bool = true) {
        guard status == .running, recording == nil else { return }
        movieWork = BackgroundWork("Saving video")
        recording = Recording(isLocked: isLocked)
        updateTorch()
        let angle = rotation?.videoRotationAngleForHorizonLevelCapture ?? previewAngle
        let mirrored = isFront && preferences.mirrorFront, front = isFront, isTimeLapse = mode == .timeLapse
        if usesSystemRecorder {
            sessionQueue.async { [self] in
                guard let connection = movieOutput.connection(with: .video), connection.isActive else {
                    DispatchQueue.main.async { self.finishRecording(.failure(CameraError.notReady)) }
                    return
                }
                if connection.isVideoRotationAngleSupported(angle) { connection.videoRotationAngle = angle }
                if connection.isVideoMirroringSupported {
                    connection.automaticallyAdjustsVideoMirroring = false
                    connection.isVideoMirrored = mirrored
                }
                if connection.isVideoStabilizationSupported { connection.preferredVideoStabilizationMode = .auto }
                if movieOutput.availableVideoCodecTypes.contains(.hevc) {
                    movieOutput.setOutputSettings([AVVideoCodecKey: AVVideoCodecType.hevc], for: connection)
                }
                let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).mov")
                movieOutput.startRecording(to: url, recordingDelegate: self)
            }
        } else {
            let hasAudio = session.outputs.contains(audioOutput)
            lock.withLock {
                // Preview frames from the front camera are mirrored; undo that unless it was asked for.
                recorder = FrameRecorder(orientation: liveOrientation, mirrored: front && !mirrored, hasAudio: hasAudio,
                                         isTimeLapse: isTimeLapse, context: recordingContext)
            }
        }
    }

    func lockRecording() { recording?.isLocked = true }

    func togglePause() {
        guard var current = recording, mode != .timeLapse else { return }
        let pause = !current.isPaused
        current.elapsed = current.seconds(at: Date())
        current.since = pause ? nil : Date()
        recording = current
        if let recorder = lock.withLock({ recorder }) {
            recorder.setPaused(pause)
        } else {
            sessionQueue.async { [self] in pause ? movieOutput.pauseRecording() : movieOutput.resumeRecording() }
        }
    }

    func stopRecording() {
        guard recording != nil else { return }
        if let recorder = lock.withLock({ () -> FrameRecorder? in defer { self.recorder = nil }; return self.recorder }) {
            Task {
                let result: Result<URL, Error>
                do { result = .success(try await recorder.finish()) } catch { result = .failure(error) }
                await MainActor.run { self.finishRecording(result) }
            }
        } else {
            sessionQueue.async { [self] in movieOutput.stopRecording() }
        }
    }

    private func finishRecording(_ result: Result<URL, Error>) {
        recording = nil
        updateTorch()
        let work = movieWork
        movieWork = nil
        if !wantsToRun { sessionQueue.async { [self] in session.stopRunning() } }
        switch result {
        case .failure(let error):
            message = error.localizedDescription
            work?.end()
        case .success(let url):
            pendingPhotos += 1
            let place = location.current
            Task {
                let image = try? await AVAssetImageGenerator.thumbnail(of: url)
                let failure: Error?
                do {
                    try await MediaSaver.save(videoAt: url, location: place)
                    failure = nil
                } catch { failure = error }
                await MainActor.run {
                    self.pendingPhotos = max(0, self.pendingPhotos - 1)
                    if let failure { self.message = failure.localizedDescription } else if let image { self.lastPhoto = image }
                    work?.end()
                }
            }
        }
    }
}

private extension AVAssetImageGenerator {
    static func thumbnail(of url: URL) async throws -> UIImage {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 240, height: 240)
        return UIImage(cgImage: try await generator.image(at: .zero).image)
    }
}

// MARK: - Camera callbacks

extension CameraModel: AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    nonisolated func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        if output === audioOutput {
            lock.withLock { self.recorder }?.append(audio: sampleBuffer)
            return
        }
        guard let buffer = sampleBuffer.imageBuffer else { return }
        let (settings, orientation, isReady, interval, recorder, split) = lock.withLock {
            (liveSettings, liveOrientation, showsFrames, frameInterval, self.recorder, showsSplit)
        }
        frameCount += 1
        guard isReady, frameCount % interval == 0 else { return }
        autoreleasepool {
            // Just after switching, depth may still be turned the old way.
            let isTall = CVPixelBufferGetHeight(buffer) > CVPixelBufferGetWidth(buffer)
            let depth = disparity.flatMap { ($0.extent.height > $0.extent.width) == isTall ? $0 : nil }
            let image = live.apply(settings, to: buffer, orientation: orientation, disparity: depth)
            recorder?.append(image, at: sampleBuffer.presentationTimeStamp)
            renderer.show(split ? BeautyPipeline.split(CIImage(cvPixelBuffer: buffer), image) : image)
        }
    }
}

extension CameraModel: AVCaptureDepthDataOutputDelegate {
    nonisolated func depthDataOutput(_ output: AVCaptureDepthDataOutput, didOutput depthData: AVDepthData, timestamp: CMTime, connection: AVCaptureConnection) {
        let near = depthData.converting(toDepthDataType: kCVPixelFormatType_DisparityFloat16)
        disparity = CIImage(cvPixelBuffer: near.depthDataMap, options: [.colorSpace: NSNull()])
    }
}

extension CameraModel: AVCaptureFileOutputRecordingDelegate {
    nonisolated func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo outputFileURL: URL, from connections: [AVCaptureConnection],
                    error: Error?) {
        // Running out of space or an incoming call reports an error, but the video so far is good.
        let isUsable = error == nil || (error as NSError?)?.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool == true
        DispatchQueue.main.async {
            self.finishRecording(isUsable ? .success(outputFileURL) : .failure(error ?? CameraError.recordingFailed))
        }
    }
}

extension CameraModel: AVCaptureMetadataOutputObjectsDelegate {
    nonisolated func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject], from connection: AVCaptureConnection) {
        // Arrives on the main queue, and once with nothing in it when the last face leaves.
        let faces = metadataObjects.lazy.filter { $0.type == .face }.count
        let text = metadataObjects.lazy.compactMap { ($0 as? AVMetadataMachineReadableCodeObject)?.stringValue }.first
        MainActor.assumeIsolated {
            follow(faces: faces)
            if let text { offerLink(in: text) }
        }
    }

    private func offerLink(in text: String) {
        guard preferences.scanCodes, mode == .photo, let url = Self.webLink(text) else { return }
        if link != url { link = url }
        linkTask?.cancel()
        linkTask = Task {
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { link = nil }
        }
    }

    /// Only web pages are offered, so a code can't trigger calls, messages or other apps.
    nonisolated static func webLink(_ text: String) -> URL? {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              ["http", "https"].contains(url.scheme?.lowercased()), url.host()?.isEmpty == false else { return nil }
        return url
    }
}

extension CameraModel: AVCaptureSessionControlsDelegate {
    nonisolated func sessionControlsDidBecomeActive(_ session: AVCaptureSession) {}
    nonisolated func sessionControlsWillEnterFullscreenAppearance(_ session: AVCaptureSession) {}
    nonisolated func sessionControlsWillExitFullscreenAppearance(_ session: AVCaptureSession) {}
    nonisolated func sessionControlsDidBecomeInactive(_ session: AVCaptureSession) {}
}

/// Marks a photo as a Portrait while it is written, without compressing it again.
private final class PortraitTag: NSObject, AVCapturePhotoFileDataRepresentationCustomizer {
    func replacementMetadata(for photo: AVCapturePhoto) -> [String: Any]? { PhotoProcessor.portrait(photo.metadata) }
}

private final class PhotoCapture: NSObject, AVCapturePhotoCaptureDelegate {
    private let isPortrait: Bool
    private let onShutter: () -> Void
    private let completion: (Result<CapturedPhoto, Error>) -> Void
    private var photo = CapturedPhoto()
    private var failure: Error?

    init(isPortrait: Bool, onShutter: @escaping () -> Void, completion: @escaping (Result<CapturedPhoto, Error>) -> Void) {
        self.isPortrait = isPortrait
        self.onShutter = onShutter
        self.completion = completion
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didCapturePhotoFor settings: AVCaptureResolvedPhotoSettings) { onShutter() }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        if let error {
            failure = error
        } else if photo.isRawPhoto {
            self.photo.raw = photo.fileDataRepresentation()
        } else {
            self.photo.data = isPortrait && photo.depthData != nil
                ? photo.fileDataRepresentation(with: PortraitTag()) : photo.fileDataRepresentation()
        }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCapturingDeferredPhotoProxy proxy: AVCaptureDeferredPhotoProxy?, error: Error?) {
        if let error { failure = error; return }
        photo.data = proxy?.fileDataRepresentation()
        photo.isProxy = true
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingLivePhotoToMovieFileAt outputFileURL: URL, duration: CMTime,
                     photoDisplayTime: CMTime, resolvedSettings: AVCaptureResolvedPhotoSettings, error: Error?) {
        // Without its movie it is still a good photo.
        if error == nil { photo.liveMovie = outputFileURL }
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor settings: AVCaptureResolvedPhotoSettings, error: Error?) {
        if photo.data != nil || photo.raw != nil {
            completion(.success(photo))
        } else {
            completion(.failure(failure ?? error ?? CameraError.noData))
        }
    }
}

#if targetEnvironment(simulator)
/// The simulator has no camera, so it shows the photo at BEAUTYCAM_SAMPLE instead.
private extension CameraModel {
    static let environment = ProcessInfo.processInfo.environment

    func showSample() {
        guard let path = Self.environment["BEAUTYCAM_SAMPLE"], let data = FileManager.default.contents(atPath: path) else {
            status = .unavailable
            return
        }
        if status != .running, Self.environment["BEAUTYCAM_CAPTURE"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.shutterPressed() }
        }
        if let wanted = Self.environment["BEAUTYCAM_MODE"].flatMap(CameraMode.init) { mode = wanted }
        if Self.environment["BEAUTYCAM_FRONT"] != nil { (isFront, canReframe) = (true, true) }
        status = .running
        modes = CameraMode.allCases
        let formats = [(1080, 30), (1080, 60), (2160, 30), (2160, 60)].map { Preferences.VideoFormat(height: $0.0, fps: $0.1) }
        support = Support(flash: true, torch: true, live: true, raw: true, megapixels: [12, 24], videoFormats: formats,
                          slowMotionFormats: [.init(height: 1080, fps: 120), .init(height: 1080, fps: 240)])
        lenses = CameraDevices.lenses(factors: isFront ? [1, 2, 4] : [1, 2, 4, 8], multiplier: 0.5, widest: 0.5, range: 1...30)
        (zoomMultiplier, widestZoom) = (0.5, 0.5)
        zoom = 2
        let (settings, split) = lock.withLock { (liveSettings, showsSplit) }, isTall = !mode.isStill
        processingQueue.async { [self] in
            guard let output = try? processor.process(data, settings: settings, ratio: isTall ? 16 / 9 : nil),
                  let edited = CIImage(data: output), let original = CIImage(data: data) else { return }
            renderer.show(split ? BeautyPipeline.split(original, edited) : edited)
        }
    }

    func captureSample() {
        guard let path = Self.environment["BEAUTYCAM_SAMPLE"], let data = FileManager.default.contents(atPath: path) else { return }
        pendingPhotos += 1
        process(CapturedPhoto(data: data), PhotoJob(beauty: activeBeauty, ratio: cropRatio, format: .heif, keepsDepth: mode == .portrait,
                                                    location: nil, work: BackgroundWork("Saving photo")))
    }
}
#endif
