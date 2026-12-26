import AVFoundation
import CoreImage
import ImageIO
import Testing
import UIKit
@testable import BeautyCam

/// Runs every suite one test at a time, since many tests keep their thread busy with Vision and Core Image.
@Suite(.serialized) struct AllTests {}

extension AllTests {
    struct SettingsTests {
        @Test func `Values stay within limits`() throws {
            var settings = BeautySettings()
            settings.smooth = 4
            settings.slim = -1
            settings.eyes = .nan
            #expect([settings.smooth, settings.slim, settings.eyes] == [1, 0, 0])

            let json = Data(#"{"isEnabled":true,"smooth":9,"light":-3,"slimFace":0.5,"eyes":0,"blur":0}"#.utf8)
            let decoded = try JSONDecoder().decode(BeautySettings.self, from: json)
            #expect([decoded.smooth, decoded.light, decoded.slim] == [1, 0, 0.5])
        }

        @Test func `Settings from an older version are kept`() throws {
            let json = Data(#"{"isEnabled":false,"smooth":0.8,"tone":0.3,"slim":0.6,"eyes":0.1,"blur":0.4}"#.utf8)
            let decoded = try JSONDecoder().decode(BeautySettings.self, from: json)
            #expect(!decoded.isEnabled)
            #expect([decoded.smooth, decoded.light, decoded.slim, decoded.eyes, decoded.blur] == [0.8, 0, 0, 0, 0])
        }

        @Test func `Settings are remembered`() throws {
            let name = UUID().uuidString
            let defaults = try #require(UserDefaults(suiteName: name))
            defer { defaults.removePersistentDomain(forName: name) }
            #expect(BeautySettings.load(from: defaults) == .default)
            var settings = BeautySettings()
            settings.blur = 0.7
            settings.isEnabled = false
            settings.save(to: defaults)
            #expect(BeautySettings.load(from: defaults) == settings)
        }
    }
}

extension AllTests {
    struct PreferencesTests {
        @Test func `Round trip and bad values`() throws {
            let name = UUID().uuidString
            let defaults = try #require(UserDefaults(suiteName: name))
            defer { defaults.removePersistentDomain(forName: name) }
            #expect(Preferences.load(from: defaults) == Preferences())
            var p = Preferences()
            (p.grid, p.live, p.aspect, p.photoFormat, p.megapixels) = (true, false, .square, .raw, 48)
            p.autoFrame = false
            (p.flash, p.timer, p.portraitBlur) = (0, 5, 0.8)
            (p.video, p.mode, p.quickControls) = (.init(height: 2160, fps: 60), .portrait, ["timer"])
            p.save(to: defaults)
            #expect(Preferences.load(from: defaults) == p)
            #expect(try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(p)) == p)
            defaults.set("huge", forKey: "megapixels")
            defaults.set("x-y", forKey: "video")
            #expect(Preferences.load(from: defaults).megapixels == 24)
            #expect(Preferences.load(from: defaults).video == Preferences().video)
        }

        /// The Settings app shows its own defaults, so they must match the camera's.
        @Test func `Settings page matches the app`() throws {
            let url = try #require(Bundle.main.url(forResource: "Root", withExtension: "plist", subdirectory: "Settings.bundle"))
            let root = try #require(PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any])
            let name = UUID().uuidString
            let defaults = try #require(UserDefaults(suiteName: name))
            defer { defaults.removePersistentDomain(forName: name) }
            Preferences().save(to: defaults)
            for item in try #require(root["PreferenceSpecifiers"] as? [[String: Any]]) {
                guard let key = item["Key"] as? String, !key.hasPrefix("expiry") else { continue }
                #expect(defaults.object(forKey: key) as? NSObject == item["DefaultValue"] as? NSObject, "\(key)")
            }
        }
    }
}

extension AllTests {
    struct RecorderTests {
        private func record(orientation: CGImagePropertyOrientation = .up, timeLapse: Bool = false, pause: Range<Int>? = nil,
                            frames: Int) async throws -> AVURLAsset {
            let recorder = FrameRecorder(orientation: orientation, mirrored: false, hasAudio: false, isTimeLapse: timeLapse, context: CIContext())
            let image = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 360, height: 640))
            for i in 0..<frames {
                if i == pause?.lowerBound { recorder.setPaused(true) }
                if i == pause?.upperBound { recorder.setPaused(false) }
                recorder.append(image, at: CMTime(value: CMTimeValue(i), timescale: 30))
                try await Task.sleep(for: .milliseconds(8))
            }
            return AVURLAsset(url: try await recorder.finish())
        }

        @Test func `Paused time is left out`() async throws {
            let full = try await record(frames: 60).load(.duration).seconds
            let paused = try await record(pause: 20..<40, frames: 60).load(.duration).seconds
            #expect(abs(full - 2) <= 0.15)
            #expect(abs(paused - 1.33) <= 0.15)
        }

        @Test func `Turned video plays sideways`() async throws {
            let asset = try await record(orientation: .left, frames: 5)
            let tracks = try await asset.loadTracks(withMediaType: .video)
            let track = try #require(tracks.first)
            let (size, transform) = try await track.load(.naturalSize, .preferredTransform)
            let shown = CGRect(origin: .zero, size: size).applying(transform).size
            #expect(abs(shown.width - 640) <= 0.01)
            #expect(abs(shown.height - 360) <= 0.01)
        }

        @Test func `Time lapse keeps few frames`() async throws {
            // Two seconds at two frames a second is four frames.
            let duration = try await record(timeLapse: true, frames: 60).load(.duration).seconds
            #expect(duration < 0.2)
            #expect(FrameRecorder.lapseInterval(afterFrames: 1200) == 1)
        }

        @Test func `Nothing recorded fails`() async {
            let recorder = FrameRecorder(orientation: .up, mirrored: false, hasAudio: false, isTimeLapse: false, context: CIContext())
            await #expect(throws: CameraError.recordingFailed) { try await recorder.finish() }
        }
    }
}

extension AllTests {
    struct CameraMathTests {
        @Test func previewOrientation() {
            #expect(CameraModel.previewOrientation(turn: 0, mirrored: false) == .up)
            #expect(CameraModel.previewOrientation(turn: 90, mirrored: false) == .right)
            #expect(CameraModel.previewOrientation(turn: 90, mirrored: true) == .left)
            #expect(CameraModel.previewOrientation(turn: -90, mirrored: false) == .left)
            #expect(CameraModel.previewOrientation(turn: 180, mirrored: true) == .down)
            #expect(CameraModel.previewOrientation(turn: 270, mirrored: true) == .right)
        }

        @Test func `Icons stay upright`() {
            // Phone turned so its top points left: back camera reports 90 less than portrait, front 90 more.
            #expect(CameraModel.iconAngle(for: CameraModel.previewOrientation(turn: -90, mirrored: false)) == 90)
            #expect(CameraModel.iconAngle(for: CameraModel.previewOrientation(turn: 90, mirrored: true)) == 90)
            #expect(CameraModel.iconAngle(for: .up) == 0)
        }

        @Test func focusPoint() {
            func point(_ angle: CGFloat, _ mirrored: Bool) -> CGPoint {
                CameraModel.sensorPoint(fromPreview: CGPoint(x: 0.25, y: 0), angle: angle, mirrored: mirrored)
            }
            #expect(point(90, false) == CGPoint(x: 0, y: 0.75))
            #expect(point(90, true) == CGPoint(x: 0, y: 0.25))
            #expect(point(0, true) == CGPoint(x: 0.75, y: 0))
            #expect(point(180, false) == CGPoint(x: 0.75, y: 1))
            #expect(point(270, false) == CGPoint(x: 1, y: 0.25))
        }

        @Test func `Rotated points return to source`() {
            // Raw image turned clockwise to be upright: its bottom left ends up at the top left.
            #expect(FaceAnalyzer.toSource(CGPoint(x: 0, y: 1), from: .right) == .zero)
            #expect(FaceAnalyzer.toSource(CGPoint(x: 1, y: 0), from: .left) == .zero)
            #expect(FaceAnalyzer.toSource(CGPoint(x: 1, y: 1), from: .down) == .zero)
        }

        @Test func zoomLabels() {
            let zooms: [CGFloat] = [0.5, 1.02, 2, 4.26]
            #expect(zooms.map { CameraDevices.zoomLabel($0, locale: Locale(identifier: "en_US")) } == [".5", "1", "2", "4.3"])
            #expect(zooms.map { CameraDevices.zoomLabel($0, locale: Locale(identifier: "es_ES")) } == [",5", "1", "2", "4,3"])
        }

        @Test func `Lenses are sorted, unique and within range`() {
            let lenses = CameraDevices.lenses(factors: [2, 1, 8, 4, 2, 64], multiplier: 0.5, widest: 0.5, range: 1...50)
            #expect(lenses.map(\.label) == [0.5, 1, 2, 4].map { CameraDevices.zoomLabel($0) })
            #expect(lenses.map(\.zoom) == [1, 2, 4, 8])
        }

        /// Measured on iPhone 17 Pro Max: 4x is factor 8 of the triple camera and 4 of the wide and telephoto pair.
        @Test func `Telephoto takes over at its own zoom`() {
            let telephoto = CameraDevices.Telephoto(zoom: 8, scale: 0.5)
            #expect(telephoto.zoom * telephoto.scale == 4)
            #expect([2, 7.9, 8, 10].map { telephoto.isWanted(at: $0, inUse: false) } == [false, false, true, true])
            #expect([2, 7, 7.9, 8].map { telephoto.isWanted(at: $0, inUse: true) } == [false, false, true, true], "small moves keep it")
        }

        /// Measured on iPhone 17 Pro Max: 84 degrees across the square sensor, and 73 across the usual front view.
        @Test func `Front camera starts at the usual view`() {
            let normal = CameraDevices.normalZoom(view: 84.083, width: 4032, height: 4032, matching: 73.194)
            #expect(abs(normal - 1.214) <= 0.001)
            #expect(CameraDevices.normalZoom(view: 60, width: 4032, height: 3024, matching: 73.194) == 1, "never closer than the camera allows")
            let lenses = CameraDevices.lenses(factors: [1, normal, 2 * normal], multiplier: 1 / normal, widest: 0.5, range: 1...30)
            #expect(lenses.map(\.label) == [0.5, 1, 2].map { CameraDevices.zoomLabel($0) })
            #expect(CameraDevices.shownZoom(1.5, multiplier: 0.5, widest: 0.5) == 0.75, "other cameras are unchanged")
        }

        @Test func `Video format falls back to the nearest offered`() {
            func format(_ height: Int, _ fps: Int) -> Preferences.VideoFormat { .init(height: height, fps: fps) }
            let front = [format(1080, 120)], back = [format(1080, 120), format(1080, 240), format(2160, 120)]
            #expect(CameraDevices.nearest(format(1080, 240), in: front) == format(1080, 120))
            #expect(CameraDevices.nearest(format(2160, 120), in: front) == format(1080, 120))
            #expect(CameraDevices.nearest(format(1080, 240), in: back) == format(1080, 240))
            #expect(CameraDevices.nearest(format(2160, 120), in: [format(1080, 60), format(2160, 24), format(2160, 60)]) == format(2160, 60))
            #expect(CameraDevices.nearest(format(1080, 240), in: []) == nil)
        }

        @Test func `Photo size stays within choice`() {
            let sizes = [(4032, 3024), (5712, 4284), (8064, 6048)].map { CMVideoDimensions(width: $0.0, height: $0.1) }
            #expect([12, 24, 48, 5].map { CameraModel.photoSize(sizes, upTo: $0)?.width } == [4032, 5712, 8064, 4032])
            #expect(CameraModel.photoSize([], upTo: 12) == nil)
        }

        @Test func `Web links are offered`() {
            #expect(CameraModel.webLink(" https://example.com/a ")?.host() == "example.com")
        }

        @Test(arguments: ["tel:123", "javascript:alert(1)", "https://", "hello", "shortcuts://run"])
        func `Other links are not offered`(text: String) {
            #expect(CameraModel.webLink(text) == nil)
        }

        @Test func cropShapes() {
            let tall = CGRect(x: 0, y: 0, width: 3024, height: 4032)
            #expect(PhotoProcessor.crop(tall, to: nil) == tall)
            #expect(PhotoProcessor.crop(tall, to: 1) == CGRect(x: 0, y: 504, width: 3024, height: 3024))
            let wide = PhotoProcessor.crop(CGRect(x: 0, y: 0, width: 4032, height: 3024), to: 16 / 9)
            #expect(wide.size == CGSize(width: 4032, height: 2268))
            #expect(PhotoProcessor.crop(tall, to: 16 / 9).size == CGSize(width: 2268, height: 4032))
        }

        @Test func `Framing follows the number of people`() {
            var crowd = CameraModel.Crowd(), now = Date()
            func see(_ faces: Int, for seconds: Double) {
                for _ in 0..<Int(seconds * 10) { _ = crowd.update(faces: faces, at: now); now += 0.1 }
            }
            see(1, for: 2); #expect(crowd.framing == .single)
            see(3, for: 0.4); see(1, for: 1); #expect(crowd.framing == .single, "a brief change is ignored")
            see(2, for: 1); #expect(crowd.framing == .pair)
            see(4, for: 1); #expect(crowd.framing == .group)
            see(1, for: 1.5); #expect(crowd.framing == .group, "someone turned away")
            see(0, for: 5); #expect(crowd.framing == .group)
            see(1, for: 3); #expect(crowd.framing == .single)
        }

        @Test func levelAndTime() throws {
            #expect(try abs(#require(LevelLine.tilt(x: 0, y: -1)) - 0) <= 0.001)
            #expect(try abs(#require(LevelLine.tilt(x: 1, y: 0)) - 0) <= 0.001)
            #expect(LevelLine.tilt(x: 0.1, y: 0.1) == nil)
            #expect(RecordingTime.text(3725.9) == "01:02:05")
        }
    }
}

extension AllTests {
    struct TrackerTests {
        @Test func `Face fades in and out and settles`() throws {
            var tracker = FaceTracker()
            let face = TestFace.landmarks
            let first = try #require(tracker.update(with: [face]).first)
            #expect(abs(first.presence - 0.2) <= 0.001)
            for _ in 0..<5 { _ = tracker.update(with: [face]) }
            #expect(try abs(#require(tracker.update(with: [face]).first).presence - 1) <= 0.001)

            let nudged = face.mapPoints { CGPoint(x: $0.x + 0.001, y: $0.y) }
            let moved = try #require(tracker.update(with: [nudged]).first).center.x - face.center.x
            #expect(moved > 0)
            #expect(moved < 0.001)

            for _ in 0..<6 { _ = tracker.update(with: []) }
            #expect(tracker.update(with: []).isEmpty)
        }
    }
}

extension AllTests {
    struct PipelineTests {
        private let context = CIContext()

        @Test func `Zero strength and off leave image untouched`() {
            let image = TestFace.image
            let analysis = FaceAnalysis(faces: [TestFace.landmarks], personMask: TestFace.image)
            #expect(BeautyPipeline().apply(.only(), to: image, analysis: analysis) === image)
            var off = BeautySettings.only(smooth: 1, light: 1, slim: 1, eyes: 1, blur: 1)
            off.isEnabled = false
            #expect(BeautyPipeline().apply(off, to: image, analysis: analysis) === image)
        }

        @Test func `No face leaves pixels unchanged`() {
            let output = BeautyPipeline().apply(.only(smooth: 1, light: 1, slim: 1, eyes: 1, blur: 1),
                                                to: TestFace.image, analysis: FaceAnalysis())
            #expect(pixels(output) == pixels(TestFace.image))
        }

        @Test func `Each face effect changes only the face area`() throws {
            let original = pixels(TestFace.image)
            let frame = try #require(FaceFrame(TestFace.landmarks, imageSize: TestFace.size))
            for settings in [BeautySettings.only(smooth: 1), .only(light: 1), .only(slim: 1), .only(eyes: 1)] {
                let output = BeautyPipeline().apply(settings, to: TestFace.image, analysis: FaceAnalysis(faces: [TestFace.landmarks]))
                #expect(output.extent == TestFace.image.extent)
                let result = pixels(output)
                var inside = 0, outside = 0
                for y in 0..<Int(TestFace.size.height) {
                    for x in 0..<Int(TestFace.size.width) {
                        let i = (y * Int(TestFace.size.width) + x) * 4
                        guard (0..<3).contains(where: { abs(Int(original[i + $0]) - Int(result[i + $0])) > 2 }) else { continue }
                        let point = CGPoint(x: CGFloat(x), y: TestFace.size.height - CGFloat(y))
                        if frame.bounds.insetBy(dx: -2, dy: -2).contains(point) { inside += 1 } else { outside += 1 }
                    }
                }
                #expect(inside > 50, "\(settings)")
                #expect(outside == 0, "\(settings)")
            }
        }

        @Test func `Blur keeps the person sharp with and without depth`() throws {
            let area = TestFace.image.extent, width = Int(TestFace.size.width)
            let person = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: area.width / 2, height: area.height))
                .composited(over: CIImage(color: .black).cropped(to: area))
            let stripes = CIFilter(name: "CIStripesGenerator", parameters: ["inputWidth": 6])!.outputImage!.cropped(to: area)
            let original = pixels(stripes)
            for disparity in [nil, person] {
                let output = BeautyPipeline().apply(.only(blur: 1), to: stripes, analysis: FaceAnalysis(personMask: person, disparity: disparity))
                #expect(output.extent == area)
                let result = pixels(output)
                func change(_ columns: Range<Int>) -> Int {
                    columns.reduce(0) { $0 + abs(Int(result[(150 * width + $1) * 4]) - Int(original[(150 * width + $1) * 4])) } / columns.count
                }
                #expect(change(20..<width / 2 - 40) < 12)
                #expect(change(width / 2 + 40..<width - 20) > 60)
            }
        }

        @Test func `Late depth leaves no ghost around a person`() {
            let area = TestFace.image.extent, black = CIImage(color: .black).cropped(to: area)
            func band(_ width: CGFloat) -> CIImage {
                CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: width, height: area.height)).composited(over: black)
            }
            let person = band(area.width / 2), late = band(area.width / 2 + 40)
            func blurred(_ depth: CIImage?) -> [UInt8] {
                pixels(BeautyPipeline().apply(.only(blur: 1), to: TestFace.image, analysis: FaceAnalysis(personMask: person, disparity: depth)))
            }
            #expect(blurred(late) == blurred(nil))
        }

        @Test func `Lighten covers only skin of people found`() {
            let analysis = FaceAnalysis(faces: [TestFace.landmarks], personMask: CIImage(color: .white).cropped(to: TestFace.image.extent))
            let original = pixels(TestFace.image)
            func brightness(_ light: Double) -> Int {
                pixels(BeautyPipeline().apply(.only(light: light), to: TestFace.image, analysis: analysis)).reduce(0) { $0 + Int($1) }
            }
            #expect(brightness(0.5) > brightness(0))
            #expect(brightness(1) > brightness(0.5))
            // Nothing gets darker.
            let lighter = pixels(BeautyPipeline().apply(.only(light: 1), to: TestFace.image, analysis: analysis))
            let luma = { (p: [UInt8], i: Int) in 0.299 * Double(p[i]) + 0.587 * Double(p[i + 1]) + 0.114 * Double(p[i + 2]) }
            #expect(!stride(from: 0, to: original.count, by: 4).contains { luma(lighter, $0) < luma(original, $0) - 3 })
        }

        @Test func `Compare shows both halves`() {
            let size = TestFace.size, area = CGRect(origin: .zero, size: size)
            let result = pixels(BeautyPipeline.split(CIImage(color: .red).cropped(to: area), CIImage(color: .blue).cropped(to: area)))
            let row = Int(size.width) * 4 * 100
            #expect(Array(result[row + 40..<row + 43]) == [255, 0, 0])
            #expect(Array(result[row + 1560..<row + 1563]) == [0, 0, 255])
        }

        @Test func `Sideways face has same shape`() throws {
            let size = TestFace.size
            let upright = try #require(FaceFrame(TestFace.landmarks, imageSize: size))
            let sideways = try #require(FaceFrame(TestFace.landmarks.mapPoints { FaceAnalyzer.toSource($0, from: .right) },
                                                   imageSize: CGSize(width: size.height, height: size.width)))
            #expect(abs(upright.width - sideways.width) <= 0.01)
            #expect(abs(upright.chinDistance - sideways.chinDistance) <= 0.01)
        }

        private func pixels(_ image: CIImage) -> [UInt8] {
            let width = Int(TestFace.size.width), height = Int(TestFace.size.height)
            var data = [UInt8](repeating: 0, count: width * height * 4)
            context.render(image, toBitmap: &data, rowBytes: width * 4, bounds: CGRect(origin: .zero, size: TestFace.size),
                           format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
            return data
        }
    }
}

/// Finds the test bundle.
private final class BundleToken {}

extension AllTests {
    struct PhotoTests {
        private let everything = BeautySettings.only(smooth: 1, light: 1, slim: 1, eyes: 1)

        @Test(arguments: [("portrait", 1), ("group", 3)])
        func `Finds faces in real photos`(name: String, count: Int) throws {
            let source = try #require(CGImageSourceCreateWithData(fixture(name) as CFData, nil))
            let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            #expect(try FaceAnalyzer().faces(in: image).count == count)
        }

        @Test(arguments: ["portrait", "group"]) func `Output keeps size and is upright`(name: String) throws {
            let data = try fixture(name)
            let output = try PhotoProcessor().process(data, settings: everything)
            #expect(output != data)
            let before = try info(data), after = try info(output)
            #expect(before.size == after.size)
            #expect(after.orientation == 1)
        }

        @Test func `Rotated photo is saved upright`() throws {
            let rotated = try reencode(fixture("portrait"), orientation: 6)
            let before = try info(rotated)
            #expect(before.orientation == 6)
            let after = try info(PhotoProcessor().process(rotated, settings: everything))
            #expect(after.size == CGSize(width: before.size.height, height: before.size.width))
            #expect(after.orientation == 1)
        }

        @Test func `Rotated HEIC keeps pixels upright`() throws {
            // Same picture stored upright, and stored sideways with a rotation tag, must come out alike.
            let upright = try #require(CIImage(data: fixture("portrait")))
            let context = CIContext()
            let sideways = upright.oriented(.left).movedToOrigin.settingProperties([kCGImagePropertyOrientation as String: 6])
            let space = try #require(CGColorSpace(name: CGColorSpace.displayP3))
            let heic = try #require(context.heifRepresentation(of: sideways, format: .RGBA8, colorSpace: space))
            #expect(try info(heic).orientation == 6)
            let output = try #require(CIImage(data: PhotoProcessor().process(heic, settings: .only(light: 0.01)),
                                               options: [.applyOrientationProperty: true]))
            #expect(output.extent.size == upright.extent.size)
            let difference = output.applyingFilter("CIDifferenceBlendMode", parameters: [kCIInputBackgroundImageKey: upright])
                .applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: upright.extent)])
            var pixel = [UInt8](repeating: 0, count: 4)
            context.render(difference, toBitmap: &pixel, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                           format: .RGBA8, colorSpace: nil)
            #expect(pixel[0] < 6)
        }

        @Test func `No effects returns original file`() throws {
            let data = try fixture("portrait")
            #expect(try PhotoProcessor().process(data, settings: .only()) == data)
        }

        @Test func `Portrait keeps depth so its blur can be changed later`() throws {
            for orientation in [1, 6] {
                let data = try withDepth(fixture("portrait"), orientation: orientation)
                var settings = BeautySettings.only(blur: BeautySettings.portraitBlur)
                #expect(try PhotoProcessor().process(data, settings: settings, jpeg: true, keepsDepth: true) == data, "nothing to change")

                settings = .only(smooth: 1, blur: 0.8)
                let output = try PhotoProcessor().process(data, settings: settings, jpeg: true, keepsDepth: true)
                #expect(try info(output).size == info(data).size)
                #expect(try info(output).orientation == orientation)
                #expect(try depth(output) == depth(data))
                let exif = CIImage(data: output)?.properties[kCGImagePropertyExifDictionary as String] as? [String: Any]
                #expect(exif?[kCGImagePropertyExifCustomRendered as String] as? Int == 8, "gives it the Portrait label in Photos")
                let filter = try #require(CIContext().depthBlurEffectFilter(forImageData: output, options: nil))
                #expect(try abs(#require(filter.value(forKey: "inputAperture") as? Double) - BeautySettings.aperture(blur: 0.8)) <= 0.01)

                // Photos shows the blur from the start, over the sharp photo.
                let edit = try #require(try PhotoProcessor().portraitEdit(output, blur: 0.8))
                let upright = try info(edit.picture)
                #expect(upright.orientation == 1)
                let shown = try info(output).size
                #expect(upright.size.width == (orientation == 6 ? shown.height : shown.width))
                #expect(try depth(edit.picture) == nil, "blurring it again would be too much")
                #expect(abs(edit.aperture - BeautySettings.aperture(blur: 0.8)) <= 0.01)
                _ = try JSONSerialization.jsonObject(with: edit.settings)
                #expect(try PhotoProcessor().portraitEdit(output, blur: 0) == nil)
            }
            // Without depth, the blur is part of the picture as before.
            let plain = try PhotoProcessor().process(fixture("portrait"), settings: .only(blur: 1), keepsDepth: true)
            #expect(try depth(plain) == nil)
            #expect(try PhotoProcessor().portraitEdit(plain, blur: 1) == nil)
        }

        @Test func `Unreadable data throws`() {
            #expect(throws: PhotoProcessor.Failure.unreadable) { try PhotoProcessor().process(Data("no".utf8), settings: .default) }
        }

        private func fixture(_ name: String) throws -> Data {
            try Data(contentsOf: try #require(Bundle(for: BundleToken.self).url(forResource: name, withExtension: "jpg")))
        }

        private func depth(_ data: Data) throws -> Data? {
            let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
            let info = CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, kCGImageAuxiliaryDataTypeDisparity) as NSDictionary?
            return info?[kCGImageAuxiliaryDataInfoData] as? Data
        }

        /// Adds a made-up slope of depth, as a Portrait photo has. The simulator can only write 32-bit depth.
        private func withDepth(_ data: Data, orientation: Int) throws -> Data {
            let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
            let output = NSMutableData()
            let file = try #require(CGImageDestinationCreateWithData(output, "public.jpeg" as CFString, 1, nil))
            CGImageDestinationAddImage(file, try #require(CGImageSourceCreateImageAtIndex(source, 0, nil)),
                                       [kCGImagePropertyOrientation: orientation] as CFDictionary)
            let values = (0..<256 * 256).map { Float32($0 / 256) / 256 }
            let description: NSDictionary = ["Width": 256, "Height": 256, "BytesPerRow": 1024, "PixelFormat": kCVPixelFormatType_DisparityFloat32]
            let metadata = CGImageMetadataCreateMutable()
            CGImageMetadataRegisterNamespaceForPrefix(metadata, "http://ns.apple.com/depthData/1.0/" as CFString, "depthData" as CFString, nil)
            CGImageMetadataSetValueWithPath(metadata, nil, "depthData:DepthDataVersion" as CFString, "125537" as CFString)
            CGImageDestinationAddAuxiliaryDataInfo(file, kCGImageAuxiliaryDataTypeDisparity, [
                kCGImageAuxiliaryDataInfoData: values.withUnsafeBytes { Data($0) }, kCGImageAuxiliaryDataInfoDataDescription: description,
                kCGImageAuxiliaryDataInfoMetadata: metadata
            ] as NSDictionary)
            #expect(CGImageDestinationFinalize(file))
            return output as Data
        }

        private func info(_ data: Data) throws -> (size: CGSize, orientation: Int) {
            let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
            let p = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
            return (CGSize(width: try #require(p[kCGImagePropertyPixelWidth] as? Int),
                           height: try #require(p[kCGImagePropertyPixelHeight] as? Int)),
                    p[kCGImagePropertyOrientation] as? Int ?? 1)
        }

        private func reencode(_ data: Data, orientation: Int) throws -> Data {
            let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
            let output = NSMutableData()
            let destination = try #require(CGImageDestinationCreateWithData(output, "public.jpeg" as CFString, 1, nil))
            CGImageDestinationAddImageFromSource(destination, source, 0, [kCGImagePropertyOrientation: orientation] as CFDictionary)
            #expect(CGImageDestinationFinalize(destination))
            return output as Data
        }
    }
}

extension AllTests {
    struct LocalizationTests {
        /// The Settings app shows English for anything missing here, without a warning.
        @Test(arguments: ["en", "es"]) func `Settings page is translated`(language: String) throws {
            let bundle = try #require(Bundle.main.url(forResource: "Settings", withExtension: "bundle"))
            func plist(_ path: String) throws -> [String: Any] {
                try #require(PropertyListSerialization.propertyList(from: Data(contentsOf: bundle.appending(path: path)), format: nil) as? [String: Any])
            }
            let strings = try plist("\(language).lproj/Root.strings")
            for item in try #require(plist("Root.plist")["PreferenceSpecifiers"] as? [[String: Any]]) {
                let texts = [item["Title"], item["FooterText"]].compactMap { $0 as? String } + (item["Titles"] as? [String] ?? [])
                for text in texts { #expect(strings[text] != nil, "\(text)") }
            }
        }

        @Test func `Camera is translated`() throws {
            let spanish = try #require(Bundle.main.path(forResource: "es", ofType: "lproj").flatMap(Bundle.init))
            #expect(spanish.localizedString(forKey: "PORTRAIT", value: nil, table: nil) == "RETRATO")
            #expect(spanish.localizedString(forKey: "NSCameraUsageDescription", value: "", table: "InfoPlist") != "")
        }
    }
}

extension AllTests {
    struct ExpiryTests {
        @Test func `Reads date from profile`() throws {
            let expiry = Date(timeIntervalSince1970: 1_800_000_000)
            let plist = try PropertyListSerialization.data(fromPropertyList: ["ExpirationDate": expiry], format: .xml, options: 0)
            #expect(AppExpiry.date(inProfile: Data([0x30, 0x82, 0xFF]) + plist + Data([0x00, 0xFE])) == expiry)
            #expect(AppExpiry.date(inProfile: Data("nothing".utf8)) == nil)
            #expect(expiry.timeIntervalSince(AppExpiry.reminderDate(for: expiry)) == 2 * 86_400)
        }
    }
}

private extension BeautySettings {
    static func only(smooth: Double = 0, light: Double = 0, slim: Double = 0, eyes: Double = 0, blur: Double = 0) -> Self {
        var settings = BeautySettings()
        (settings.smooth, settings.light, settings.slim, settings.eyes, settings.blur) = (smooth, light, slim, eyes, blur)
        return settings
    }
}

/// A made-up face and a softly textured image, so these tests don't depend on Vision.
private enum TestFace {
    static let size = CGSize(width: 400, height: 500)

    static let landmarks: FaceLandmarks = {
        func ring(_ x: CGFloat, _ y: CGFloat, _ rx: CGFloat, _ ry: CGFloat) -> [CGPoint] {
            (0..<8).map { let a = CGFloat($0) / 8 * 2 * .pi; return CGPoint(x: x + cos(a) * rx, y: y + sin(a) * ry) }
        }
        let contour = (0...16).map { i -> CGPoint in
            let a = CGFloat.pi + CGFloat(i) / 16 * .pi
            return CGPoint(x: 0.5 + cos(a) * 0.12, y: 0.56 + sin(a) * 0.12)
        }
        return FaceLandmarks(contour: contour, leftEye: ring(0.45, 0.56, 0.02, 0.008), rightEye: ring(0.55, 0.56, 0.02, 0.008),
                             leftBrow: ring(0.45, 0.585, 0.025, 0.004), rightBrow: ring(0.55, 0.585, 0.025, 0.004),
                             lips: ring(0.5, 0.48, 0.03, 0.01))
    }()

    static let image: CIImage = {
        let bounds = CGRect(origin: .zero, size: size)
        let checks = CIFilter(name: "CICheckerboardGenerator", parameters: [
            "inputColor0": CIColor(red: 0.70, green: 0.52, blue: 0.42), "inputColor1": CIColor(red: 0.66, green: 0.48, blue: 0.38),
            "inputWidth": 5, "inputSharpness": 1
        ])!.outputImage!
        return checks.cropped(to: bounds)
    }()
}
