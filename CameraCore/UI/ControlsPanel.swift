import AVFoundation
import SwiftUI

/// The panel of controls, and the options for one of them once chosen.
struct ControlsPanel: View {
    let camera: CameraModel
    let style: CameraStyle
    @Binding var detail: ControlItem?
    @Binding var isEditing: Bool
    let close: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Capsule().fill(.white.opacity(0.4)).frame(width: 36, height: 5).padding(.top, 8)
                .accessibilityHidden(true)
            if let detail {
                header(detail.title(camera)) { self.detail = nil }
                ControlOptions(item: detail, camera: camera)
            } else {
                if style == .strip {
                    HStack {
                        Button(isEditing ? "Done" : "Edit") { withAnimation { isEditing.toggle() } }
                            .foregroundStyle(.yellow)
                        Spacer()
                        if isEditing { Text("Choose controls for the top").foregroundStyle(.secondary) }
                    }
                    .font(.subheadline)
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3), spacing: 18) {
                    ForEach(ControlItem.available(in: camera), content: button)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 22)
        .frame(maxWidth: 420)
        .cameraGlass(in: RoundedRectangle(cornerRadius: 36), interactive: false)
        .contentShape(RoundedRectangle(cornerRadius: 36))
        .gesture(DragGesture(minimumDistance: 20).onEnded { if $0.translation.height > 40 { close() } })
        .accessibilityAction(.escape, close)
    }

    private func header(_ title: LocalizedStringResource, back: @escaping () -> Void) -> some View {
        ZStack {
            Text(title).font(.footnote.weight(.semibold))
            HStack {
                Button(action: back) { Image(systemName: "chevron.left").frame(width: 44, height: 36) }
                    .accessibilityLabel("Back")
                Spacer()
            }
        }
        .foregroundStyle(.white)
    }

    private func button(_ item: ControlItem) -> some View {
        let isPinned = camera.preferences.quickControls.contains(item.rawValue)
        return Button {
            if isEditing {
                if isPinned {
                    camera.preferences.quickControls.removeAll { $0 == item.rawValue }
                } else if camera.preferences.quickControls.count < 5 {
                    camera.preferences.quickControls.append(item.rawValue)
                }
            } else if item.tap(camera) {
                withAnimation(.snappy) { detail = item }
            }
        } label: {
            VStack(spacing: 7) {
                ControlGlyph(item: item, camera: camera, size: 24)
                    .frame(width: 62, height: 62)
                    .background(.black.opacity(0.45), in: Circle())
                    .overlay(alignment: .topTrailing) {
                        if isEditing {
                            Image(systemName: isPinned ? "checkmark.circle.fill" : "plus.circle.fill")
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(isPinned ? .black : .white, isPinned ? .yellow : .gray)
                        }
                    }
                Text(item.title(camera)).font(.system(size: 11, weight: .medium)).foregroundStyle(.white)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(item.name(camera)))
        .accessibilityValue(isEditing ? Text(isPinned ? "Shown at the top" : "Not shown") : Text(item.accessibilityValue(camera)))
    }
}

/// Choices or a slider for one control. Shared by every layout.
struct ControlOptions: View {
    let item: ControlItem
    @Bindable var camera: CameraModel

    var body: some View {
        switch item {
        case .flash:
            choices([(String(localized: "Auto"), .auto), (String(localized: "On"), .on), (String(localized: "Off"), .off)], selected: camera.flash) { camera.flash = $0 }
        case .timer:
            choices([0, 3, 5, 10].map { (Self.timerLabel($0), $0) }, selected: camera.timerSeconds) { camera.timerSeconds = $0 }
        case .aspect:
            choices(Preferences.Aspect.allCases.map { ($0.label, $0) }, selected: camera.preferences.aspect) { camera.preferences.aspect = $0 }
        case .exposure:
            slider("Exposure", value: $camera.exposureBias, in: -2...2, text: camera.exposureBias.formatted(.number.precision(.fractionLength(1)).sign(strategy: .always()))) { camera.exposureBias = 0 }
        case .depth:
            slider("Background blur", value: $camera.preferences.portraitBlur, in: 0...1, text: ControlItem.apertureLabel(camera)) {
                camera.preferences.portraitBlur = BeautySettings.portraitBlur
            }
        case .beauty:
            BeautyPanel(settings: $camera.panelBeauty, isComparing: $camera.isComparing, isPortrait: camera.mode == .portrait)
        case .format where camera.mode == .photo:
            VStack(spacing: 12) {
                choices(Preferences.PhotoFormat.allCases.filter { $0 != .raw || camera.support.raw }
                    .map { ($0 == .heif ? "HEIF" : $0 == .raw ? "ProRAW" : "JPEG", $0) }, selected: camera.preferences.photoFormat) {
                        camera.preferences.photoFormat = $0
                    }
                if camera.support.megapixels.count > 1 {
                    let current = camera.support.megapixels.last { $0 <= camera.preferences.megapixels + 1 }
                    choices(camera.support.megapixels.map { ("\($0) MP", $0) }, selected: current ?? 12) { camera.preferences.megapixels = $0 }
                }
                if let saved = camera.savedMegapixels, camera.preferences.megapixels == camera.support.untouchedOnly, saved < camera.preferences.megapixels {
                    note("With Beauty or cropping, photos are saved at \(saved) MP.")
                }
                if camera.preferences.photoFormat == .raw { note("ProRAW keeps the untouched photo, so Beauty and cropping save as HEIF instead.") }
            }
        case .format where camera.mode == .slowMotion:
            choices(camera.support.slowMotionFormats.map { ("\($0.sizeLabel) \($0.fps)", $0) }, selected: camera.support.video ?? camera.preferences.slowMotion) {
                camera.preferences.slowMotion = $0
            }
        case .format:
            VStack(spacing: 12) {
                let current = camera.preferences.beauty.hasEffect ? camera.preferences.video : camera.support.video ?? camera.preferences.video
                choices(camera.support.videoFormats.map { ("\($0.sizeLabel) \($0.fps)", $0) }, selected: current) {
                    camera.preferences.video = $0
                }
                if camera.preferences.beauty.hasEffect { note("With Beauty on, video records in HD at up to 30 fps.") }
            }
        case .live, .grid, .level, .people:
            EmptyView()
        }
    }

    private static func timerLabel(_ seconds: Int) -> String {
        seconds == 0 ? String(localized: "Off") : Duration.seconds(seconds).formatted(.units(allowed: [.seconds], width: .narrow))
    }

    private func note(_ text: LocalizedStringKey) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
    }

    private func choices<Value: Hashable>(_ options: [(String, Value)], selected: Value, pick: @escaping (Value) -> Void) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 66), spacing: 8)], spacing: 8) {
            ForEach(options, id: \.1) { title, value in
                Button { pick(value) } label: {
                    Text(title)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .foregroundStyle(value == selected ? .black : .white)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(value == selected ? AnyShapeStyle(.yellow) : AnyShapeStyle(.white.opacity(0.14)), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(value == selected ? .isSelected : [])
            }
        }
    }

    private func slider<Value: BinaryFloatingPoint>(_ label: LocalizedStringKey, value: Binding<Value>, in range: ClosedRange<Value>, text: String,
                                                    reset: @escaping () -> Void) -> some View where Value.Stride: BinaryFloatingPoint {
        HStack(spacing: 12) {
            Slider(value: value, in: range).tint(.yellow).accessibilityLabel(label)
            Text(text).font(.footnote.monospacedDigit()).frame(width: 40, alignment: .trailing).accessibilityHidden(true)
            Button(action: reset) { Image(systemName: "arrow.counterclockwise").frame(width: 44, height: 44) }
                .foregroundStyle(.white)
                .accessibilityLabel("Reset")
        }
    }
}
