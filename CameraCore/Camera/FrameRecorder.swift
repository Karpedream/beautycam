import AVFoundation
import CoreImage

/// Records already processed frames, so videos include the beauty effects seen in the preview.
/// Also used for time-lapse and for videos started by holding the shutter in Photo mode.
final class FrameRecorder {
    private let isTimeLapse: Bool
    private let orientation: CGImagePropertyOrientation
    private let mirrored: Bool
    private let hasAudio: Bool
    private let context: CIContext
    private let queue = DispatchQueue(label: "camera.recorder", qos: .userInitiated)
    let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).mov")

    // queue
    private var writer: AVAssetWriter?
    private var video: AVAssetWriterInput?
    private var audio: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var isPaused = false
    private var isFinished = false
    private var offset = CMTime.zero
    private var pauseStart: CMTime?
    private var lastTime = CMTime.invalid
    private var frameCount = 0
    private var nextLapse = CMTime.invalid

    /// - Parameter orientation: how to turn the frames so the video plays upright.
    init(orientation: CGImagePropertyOrientation, mirrored: Bool, hasAudio: Bool, isTimeLapse: Bool, context: CIContext) {
        self.isTimeLapse = isTimeLapse
        self.mirrored = mirrored
        // Turning a mirrored frame back also reverses the direction it must be turned.
        self.orientation = mirrored ? orientation.inverse : orientation
        self.hasAudio = hasAudio && !isTimeLapse
        self.context = context
    }

    /// Time-lapse keeps two frames a second, then fewer as it gets longer.
    static func lapseInterval(afterFrames count: Int) -> Double {
        0.5 * pow(2, Double(max(0, count / 1200)))
    }

    func append(_ image: CIImage, at time: CMTime) {
        // Render on the caller's queue, so frames can't pile up in memory.
        queue.sync {
            guard !isFinished else { return }
            if isPaused {
                if pauseStart == nil { pauseStart = time }
                return
            }
            if let start = pauseStart {
                offset = offset + (time - start)
                pauseStart = nil
            }
            guard writer != nil || start(size: image.extent.size, at: time) else { return }
            guard let video, let adaptor, let pool = adaptor.pixelBufferPool, video.isReadyForMoreMediaData else { return }

            var stamp = time - offset
            if isTimeLapse {
                if nextLapse.isValid, time < nextLapse { return }
                nextLapse = time + CMTime(seconds: Self.lapseInterval(afterFrames: frameCount), preferredTimescale: 600)
                stamp = CMTime(value: CMTimeValue(frameCount), timescale: 30)
            }
            guard !lastTime.isValid || stamp > lastTime else { return }
            var buffer: CVPixelBuffer?
            guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let buffer else { return }
            let frame = image.movedToOrigin
            let output = mirrored ? frame.transformed(by: .init(scaleX: -1, y: 1)).movedToOrigin : frame
            context.render(output, to: buffer, bounds: CGRect(x: 0, y: 0, width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer)),
                           colorSpace: CGColorSpace(name: CGColorSpace.itur_709))
            if adaptor.append(buffer, withPresentationTime: stamp) {
                lastTime = stamp
                frameCount += 1
            }
        }
    }

    func append(audio sample: CMSampleBuffer) {
        queue.async { [self] in
            guard !isFinished, !isPaused, pauseStart == nil, lastTime.isValid, let audio, audio.isReadyForMoreMediaData else { return }
            guard offset != .zero else { audio.append(sample); return }
            let timing = CMSampleTimingInfo(duration: sample.duration, presentationTimeStamp: sample.presentationTimeStamp - offset,
                                            decodeTimeStamp: .invalid)
            if let shifted = try? CMSampleBuffer(copying: sample, withNewTiming: [timing]) { audio.append(shifted) }
        }
    }

    func setPaused(_ paused: Bool) { queue.async { self.isPaused = paused } }

    func finish() async throws -> URL {
        let writer: AVAssetWriter? = queue.sync {
            isFinished = true
            guard frameCount > 0 else { return nil }
            video?.markAsFinished()
            audio?.markAsFinished()
            return self.writer
        }
        guard let writer, writer.status == .writing else { throw writer?.error ?? CameraError.recordingFailed }
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? CameraError.recordingFailed }
        return url
    }

    private func start(size: CGSize, at time: CMTime) -> Bool {
        // Video sizes must be even.
        let width = Int(size.width) / 2 * 2, height = Int(size.height) / 2 * 2
        guard width > 0, height > 0, let writer = try? AVAssetWriter(url: url, fileType: .mov) else { return false }
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
            ],
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: width * height * 6]
        ])
        video.expectsMediaDataInRealTime = true
        video.transform = Self.transform(for: orientation)
        guard writer.canAdd(video) else { return false }
        writer.add(video)
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]
        ])
        if hasAudio {
            let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1,
                AVEncoderBitRateKey: 128_000
            ])
            audio.expectsMediaDataInRealTime = true
            if writer.canAdd(audio) {
                writer.add(audio)
                self.audio = audio
            }
        }
        guard writer.startWriting() else { return false }
        writer.startSession(atSourceTime: isTimeLapse ? .zero : time)
        self.writer = writer
        self.video = video
        return true
    }

    static func transform(for orientation: CGImagePropertyOrientation) -> CGAffineTransform {
        switch orientation {
        case .right: CGAffineTransform(rotationAngle: .pi / 2)
        case .left: CGAffineTransform(rotationAngle: -.pi / 2)
        case .down: CGAffineTransform(rotationAngle: .pi)
        default: .identity
        }
    }
}
