import Foundation

/// Choices the user makes in the Settings app or the camera. Codable so the Lock Screen camera,
/// which can't read the app's defaults, can be handed a copy.
struct Preferences: Codable, Equatable {
    enum PhotoFormat: String, Codable, CaseIterable { case heif, jpeg, raw }
    enum Aspect: String, Codable, CaseIterable {
        case standard = "4:3", square = "1:1", wide = "16:9", full = "Full"

        var label: String { self == .full ? String(localized: "Full") : rawValue }
    }

    struct VideoFormat: Codable, Hashable {
        var height: Int
        var fps: Int
        var id: String { "\(height)-\(fps)" }
        var sizeLabel: String { height >= 2160 ? "4K" : "HD" }

        init(height: Int, fps: Int) {
            self.height = height
            self.fps = fps
        }

        init?(id: String) {
            let parts = id.split(separator: "-").compactMap { Int($0) }
            guard parts.count == 2 else { return nil }
            self.init(height: parts[0], fps: parts[1])
        }
    }

    var grid = false
    var level = false
    var mirrorFront = false
    var location = false
    var scanCodes = true
    var hdrVideo = true
    var preserveMode = true
    var preserveBeauty = true
    var photoFormat = PhotoFormat.heif
    var megapixels = 24
    var video = VideoFormat(height: 1080, fps: 30)
    var slowMotion = VideoFormat(height: 1080, fps: 240)
    var aspect = Aspect.standard
    /// Fits more people in as they join, on front cameras that can frame wide.
    var autoFrame = true
    var live = true
    /// Raw value of `AVCaptureDevice.FlashMode`: 0 off, 1 on, 2 automatic.
    var flash = 2
    /// Seconds before a photo is taken, or 0.
    var timer = 0
    /// Portrait mode's own blur, so that Photo can stay sharp.
    var portraitBlur = BeautySettings.portraitBlur
    var beauty = BeautySettings.default
    var mode = CameraMode.photo
    var quickControls = ["format", "flash", "live", "timer"]
}

extension Preferences {
    /// Keys shared with Settings.bundle.
    private enum Key: String {
        case grid, level, mirrorFront, location, scanCodes, hdrVideo, preserveBeauty
        /// Named anew when it was turned on by default, so an old saved "off" doesn't count.
        case preserveMode = "keepMode"
        case photoFormat, megapixels, video, slowMotion, aspect, autoFrame, live, mode, quickControls, flash, timer, portraitBlur
    }

    static func load(from defaults: UserDefaults = .standard) -> Preferences {
        var p = Preferences()
        func bool(_ key: Key, _ path: WritableKeyPath<Preferences, Bool>) {
            if defaults.object(forKey: key.rawValue) != nil { p[keyPath: path] = defaults.bool(forKey: key.rawValue) }
        }
        bool(.grid, \.grid); bool(.level, \.level); bool(.mirrorFront, \.mirrorFront); bool(.location, \.location)
        bool(.scanCodes, \.scanCodes); bool(.hdrVideo, \.hdrVideo); bool(.live, \.live); bool(.autoFrame, \.autoFrame)
        bool(.preserveMode, \.preserveMode); bool(.preserveBeauty, \.preserveBeauty)
        func string(_ key: Key) -> String? { defaults.string(forKey: key.rawValue) }
        p.photoFormat = string(.photoFormat).flatMap(PhotoFormat.init) ?? p.photoFormat
        p.megapixels = string(.megapixels).flatMap(Int.init) ?? p.megapixels
        p.video = string(.video).flatMap(VideoFormat.init) ?? p.video
        p.slowMotion = string(.slowMotion).flatMap(VideoFormat.init) ?? p.slowMotion
        p.aspect = string(.aspect).flatMap(Aspect.init) ?? p.aspect
        p.mode = string(.mode).flatMap(CameraMode.init) ?? p.mode
        p.flash = (defaults.object(forKey: Key.flash.rawValue) as? Int).flatMap { (0...2).contains($0) ? $0 : nil } ?? p.flash
        p.timer = (defaults.object(forKey: Key.timer.rawValue) as? Int).flatMap { (0...10).contains($0) ? $0 : nil } ?? p.timer
        p.portraitBlur = (defaults.object(forKey: Key.portraitBlur.rawValue) as? Double).flatMap { (0...1).contains($0) ? $0 : nil } ?? p.portraitBlur
        p.quickControls = defaults.stringArray(forKey: Key.quickControls.rawValue) ?? p.quickControls
        p.beauty = BeautySettings.load(from: defaults)
        return p
    }

    func save(to defaults: UserDefaults = .standard) {
        func set(_ key: Key, _ value: Any) { defaults.set(value, forKey: key.rawValue) }
        set(.grid, grid); set(.level, level); set(.mirrorFront, mirrorFront); set(.location, location)
        set(.scanCodes, scanCodes); set(.hdrVideo, hdrVideo); set(.live, live); set(.autoFrame, autoFrame)
        set(.preserveMode, preserveMode); set(.preserveBeauty, preserveBeauty)
        set(.photoFormat, photoFormat.rawValue); set(.megapixels, String(megapixels))
        set(.video, video.id); set(.slowMotion, slowMotion.id); set(.aspect, aspect.rawValue)
        set(.mode, mode.rawValue); set(.quickControls, quickControls)
        set(.flash, flash); set(.timer, timer); set(.portraitBlur, portraitBlur)
        beauty.save(to: defaults)
    }
}

enum CameraMode: String, Codable, CaseIterable, Identifiable {
    case timeLapse, slowMotion, cinematic, video, photo, portrait
    var id: Self { self }

    var title: LocalizedStringResource {
        switch self {
        case .timeLapse: "TIME-LAPSE"
        case .slowMotion: "SLO-MO"
        case .cinematic: "CINEMATIC"
        case .video: "VIDEO"
        case .photo: "PHOTO"
        case .portrait: "PORTRAIT"
        }
    }

    var isStill: Bool { self == .photo || self == .portrait }
    /// These need the system's own recorder, which writes frames before effects can be added.
    var allowsBeauty: Bool { self != .slowMotion && self != .cinematic }
}
