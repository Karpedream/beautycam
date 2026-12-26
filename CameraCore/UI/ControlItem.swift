import AVFoundation
import SwiftUI

/// Everything that can appear in the controls panel or the strip at the top.
@MainActor
enum ControlItem: String, CaseIterable, Identifiable {
    case format, flash, beauty, live, timer, exposure, depth, aspect, people, grid, level
    nonisolated var id: Self { self }

    static func available(in camera: CameraModel) -> [ControlItem] {
        allCases.filter { $0.isAvailable(in: camera) }
    }

    func isAvailable(in camera: CameraModel) -> Bool {
        switch self {
        case .format: camera.mode == .photo || camera.mode == .video || camera.mode == .slowMotion
        case .flash: camera.mode.isStill ? camera.support.flash : camera.support.torch
        case .beauty: camera.mode.allowsBeauty
        case .live: camera.mode == .photo && camera.support.live
        case .aspect: camera.mode == .photo
        case .people: camera.isFront && camera.canReframe && camera.mode.isStill
        case .depth: camera.mode == .portrait
        case .timer, .exposure, .grid, .level: true
        }
    }

    func title(_ camera: CameraModel) -> LocalizedStringResource {
        switch self {
        case .format: camera.mode == .photo ? "FORMAT" : "QUALITY"
        case .flash: "FLASH"
        case .beauty: "BEAUTY"
        case .live: "LIVE"
        case .timer: "TIMER"
        case .exposure: "EXPOSURE"
        case .depth: "DEPTH"
        case .aspect: "ASPECT"
        case .people: "AUTO FRAME"
        case .grid: "GRID"
        case .level: "LEVEL"
        }
    }

    /// The title as VoiceOver reads it.
    func name(_ camera: CameraModel) -> LocalizedStringResource {
        switch self {
        case .format: camera.mode == .photo ? "Format" : "Quality"
        case .flash: "Flash"
        case .beauty: "Beauty"
        case .live: "Live"
        case .timer: "Timer"
        case .exposure: "Exposure"
        case .depth: "Depth"
        case .aspect: "Aspect"
        case .people: "Auto Frame"
        case .grid: "Grid"
        case .level: "Level"
        }
    }

    func icon(_ camera: CameraModel) -> String {
        switch self {
        case .format: "gearshape"
        case .flash:
            switch camera.flash {
            case .on: "bolt.fill"
            case .off: "bolt.slash.fill"
            default: camera.mode.isStill ? "bolt.badge.automatic.fill" : "bolt.badge.automatic.fill"
            }
        case .beauty: "wand.and.sparkles"
        case .live: Self.isLiveActive(camera) ? "livephoto" : "livephoto.slash"
        case .timer: camera.timerSeconds == 0 ? "timer" : "\(camera.timerSeconds).circle"
        case .exposure: "plusminus"
        case .depth: "f.cursive"
        case .aspect: "aspectratio"
        case .people: "person.2.crop.square.stack"
        case .grid: "grid"
        case .level: "level"
        }
    }

    /// Short text drawn instead of an icon.
    func text(_ camera: CameraModel) -> (String, String)? {
        let p = camera.preferences
        switch self {
        case .format where camera.mode == .photo:
            return (p.photoFormat == .heif ? "HEIF" : p.photoFormat.rawValue.uppercased(), camera.savedMegapixels.map(String.init) ?? "")
        case .format:
            let video = camera.support.video ?? (camera.mode == .slowMotion ? p.slowMotion : p.video)
            let isLimited = camera.mode == .video && p.beauty.hasEffect
            return isLimited ? ("HD", String(min(video.fps, 30))) : (video.sizeLabel, String(video.fps))
        case .aspect: return (camera.preferences.aspect.label, "")
        case .depth: return (Self.apertureLabel(camera), "")
        default: return nil
        }
    }

    /// Portrait's blur written as a lens opening, like Apple's Camera.
    static func apertureLabel(_ camera: CameraModel) -> String {
        let blur = camera.preferences.portraitBlur, aperture = BeautySettings.aperture(blur: blur)
        guard blur >= 0.005 else { return String(localized: "Off") }
        return "ƒ" + aperture.formatted(.number.precision(.fractionLength(aperture < 9.95 ? 1 : 0)))
    }

    func isOn(_ camera: CameraModel) -> Bool {
        switch self {
        case .flash: camera.flash == .on
        case .beauty: camera.preferences.beauty.isEnabled
        case .live: Self.isLiveActive(camera)
        case .timer: camera.timerSeconds > 0
        case .exposure: abs(camera.exposureBias) > 0.05
        case .aspect: camera.preferences.aspect != .standard
        case .people: camera.preferences.autoFrame
        case .grid: camera.preferences.grid
        case .level: camera.preferences.level
        case .format, .depth: false
        }
    }

    static func isLiveActive(_ camera: CameraModel) -> Bool {
        camera.preferences.live && !liveIsBlocked(camera)
    }

    /// Effects and cropping change the still, which would no longer match its movie.
    static func liveIsBlocked(_ camera: CameraModel) -> Bool {
        camera.preferences.beauty.hasEffect || camera.cropRatio != nil || camera.preferences.photoFormat == .raw
    }

    /// Simple switches act at once; the rest open their options.
    func tap(_ camera: CameraModel) -> Bool {
        switch self {
        case .grid: camera.preferences.grid.toggle()
        case .level: camera.preferences.level.toggle()
        case .people: camera.preferences.autoFrame.toggle()
        case .live:
            if Self.liveIsBlocked(camera) {
                camera.message = String(localized: "Live Photos can be taken with Beauty off, 4:3 and HEIF or JPEG.")
            } else {
                camera.preferences.live.toggle()
            }
        default: return true
        }
        return false
    }

    func accessibilityValue(_ camera: CameraModel) -> String {
        if let text = text(camera) { return "\(text.0) \(text.1)" }
        switch self {
        case .flash where camera.flash == .auto: return String(localized: "Auto")
        case .timer where camera.timerSeconds > 0: return Duration.seconds(camera.timerSeconds).formatted(.units(allowed: [.seconds], width: .wide))
        case .exposure: return camera.exposureBias.formatted(.number.precision(.fractionLength(1)))
        default: return isOn(camera) ? String(localized: "On") : String(localized: "Off")
        }
    }
}

struct ControlGlyph: View {
    let item: ControlItem
    let camera: CameraModel
    var size: CGFloat = 22

    var body: some View {
        Group {
            if let (title, detail) = item.text(camera) {
                VStack(spacing: 0) {
                    Text(title).font(.system(size: size * 0.66, weight: .medium))
                    if !detail.isEmpty { Text(detail).font(.system(size: size * 0.48, weight: .medium)) }
                }
            } else {
                Image(systemName: item.icon(camera)).font(.system(size: size, weight: .regular))
            }
        }
        .foregroundStyle(item.isOn(camera) ? .yellow : .white)
        .turned(camera.iconAngle)
    }
}
