import CoreMotion
import SwiftUI

// MARK: Modes

/// The row of modes. Tap or swipe to change; the current one stays centered.
struct ModePicker: View {
    let camera: CameraModel
    let style: CameraStyle
    let tapCurrent: () -> Void
    /// Widths, not positions: moving the row must not count as a change to measure again.
    @State private var widths: [CameraMode: CGFloat] = [:]
    @State private var width: CGFloat = 0
    @GestureState private var drag: CGFloat = 0

    private var currentCenter: CGFloat {
        let before = camera.modes.prefix { $0 != camera.mode }.reduce(0) { $0 + (widths[$1] ?? 0) }
        return before + (widths[camera.mode] ?? 0) / 2
    }

    var body: some View {
        // The row starts at the leading edge, then moves so the current mode is in the middle.
        Color.clear
            .frame(height: style == .classic ? 34 : 48)
            .overlay(alignment: .leading) {
                HStack(spacing: 0) {
                    ForEach(camera.modes) { mode in
                        Button { mode == camera.mode ? tapCurrent() : camera.select(mode) } label: {
                            Text(mode.title)
                                .font(.system(size: 13, weight: mode == camera.mode ? .semibold : .medium))
                                .foregroundStyle(mode == camera.mode ? .yellow : .white)
                                .fixedSize()
                                .padding(.horizontal, style == .classic ? 10 : 15)
                                .frame(height: style == .classic ? 34 : 40)
                                .background {
                                    if mode == camera.mode, style != .classic {
                                        Capsule().fill(.white.opacity(0.14))
                                    }
                                }
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(mode == camera.mode ? .isSelected : [])
                        .onGeometryChange(for: CGFloat.self) { $0.size.width.rounded() } action: { widths[mode] = $0 }
                    }
                }
                .fixedSize()
                .offset(x: width / 2 - currentCenter + drag)
                .animation(.snappy, value: camera.mode)
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .mask {
                LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.12),
                                       .init(color: .black, location: 0.88), .init(color: .clear, location: 1)],
                               startPoint: .leading, endPoint: .trailing)
            }
            .background { if style != .classic { Capsule().fill(.clear).cameraGlass(in: Capsule(), interactive: false) } }
            .contentShape(Rectangle())
            .simultaneousGesture(DragGesture(minimumDistance: 12)
                .updating($drag) { value, state, _ in state = value.translation.width }
                .onEnded { value in
                    let steps = Int((-value.predictedEndTranslation.width / 90).rounded())
                    if steps != 0 { camera.selectMode(offset: min(max(steps, -2), 2)) }
                })
    }
}

/// Modes in a column, for iPad and an open iPhone Duo.
struct ModeColumn: View {
    let camera: CameraModel

    var body: some View {
        VStack(spacing: 2) {
            ForEach(camera.modes) { mode in
                Button { camera.select(mode) } label: {
                    Text(mode.title)
                        .font(.system(size: 12, weight: mode == camera.mode ? .semibold : .medium))
                        .foregroundStyle(mode == camera.mode ? .yellow : .white)
                        .fixedSize()
                        .frame(minWidth: 88, minHeight: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(mode == camera.mode ? .isSelected : [])
            }
        }
        .padding(.vertical, 8)
        .cameraGlass(in: RoundedRectangle(cornerRadius: 22), interactive: false)
    }
}

// MARK: Shutter

/// Tap to take a photo. In Photo mode, hold for a video, or slide left for a burst.
struct ShutterButton: View {
    let camera: CameraModel
    let style: CameraStyle
    let didCapture: () -> Void
    @State private var isPressed = false
    @State private var action = Action.none
    @State private var holdTask: Task<Void, Never>?

    private enum Action { case none, video, burst }

    private var isRecording: Bool { camera.recording != nil }
    private var isStill: Bool { camera.mode.isStill }

    var body: some View {
        ZStack {
            ShutterRing(mode: camera.mode, style: style, isRecording: isRecording)
            RoundedRectangle(cornerRadius: isRecording ? 7 : 31)
                .fill(isStill && !isRecording ? .white : .red)
                .frame(width: isRecording ? 30 : 62, height: isRecording ? 30 : 62)
                .scaleEffect(isPressed && !isRecording ? 0.9 : 1)
            if camera.countdown != nil {
                RoundedRectangle(cornerRadius: 5).fill(.black).frame(width: 22, height: 22)
            } else if camera.burstCount > 0 {
                Text(camera.burstCount, format: .number).font(.title2.weight(.medium)).foregroundStyle(.black)
            }
        }
        .animation(.snappy(duration: 0.2), value: isRecording)
        .animation(.easeOut(duration: 0.1), value: isPressed)
        .opacity(camera.status == .running ? 1 : 0.4)
        .contentShape(Circle())
        .gesture(DragGesture(minimumDistance: 0).onChanged(moved).onEnded { _ in released() })
        .accessibilityElement()
        .accessibilityLabel(isRecording ? "Stop recording" : camera.countdown != nil ? "Cancel timer" : isStill ? "Take photo" : "Record video")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { press() }
        .disabled(camera.status != .running)
        .sensoryFeedback(.impact(weight: .light), trigger: isPressed) { _, now in now }
        .sensoryFeedback(.start, trigger: isRecording) { _, now in now }
        .sensoryFeedback(.stop, trigger: isRecording) { _, now in !now }
    }

    private func moved(_ drag: DragGesture.Value) {
        if !isPressed {
            isPressed = true
            action = .none
            guard camera.mode == .photo, !isRecording, camera.countdown == nil, camera.timerSeconds == 0 else { return }
            holdTask = Task {
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled, action == .none else { return }
                action = .video
                camera.startRecording(isLocked: false)
            }
        }
        if action == .none, drag.translation.width < -30, holdTask != nil {
            holdTask?.cancel()
            action = .burst
            camera.startBurst()
        } else if action == .video, drag.translation.width > 60 {
            // Sliding right keeps recording after letting go.
            camera.lockRecording()
        }
    }

    private func released() {
        isPressed = false
        holdTask?.cancel()
        holdTask = nil
        switch action {
        case .none: press()
        case .video: if camera.recording?.isLocked == false { camera.stopRecording() }
        case .burst: camera.stopBurst()
        }
        action = .none
    }

    private func press() {
        if isStill, !isRecording, camera.countdown == nil, camera.timerSeconds == 0 { didCapture() }
        camera.shutterPressed()
    }
}

/// Drawn like the native camera: glass or solid white, or ticks where time runs at another speed.
struct ShutterRing: View {
    let mode: CameraMode
    let style: CameraStyle
    let isRecording: Bool

    var body: some View {
        switch mode {
        case .slowMotion:
            TickRing(count: 90, length: 7).stroke(.white, lineWidth: 1.2).frame(width: 80, height: 80)
        case .timeLapse:
            // While recording, the ticks light up around the ring like a clock.
            TimelineView(.animation(minimumInterval: 1 / 30, paused: !isRecording)) { time in
                let progress = isRecording ? time.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 4) / 4 : 1
                ZStack {
                    TickRing(count: 48, length: 7).stroke(.white.opacity(0.35), lineWidth: 1.8)
                    TickRing(count: 48, length: 7, portion: progress).stroke(.white, lineWidth: 1.8)
                }
            }
            .frame(width: 80, height: 80)
        default:
            if style == .classic {
                Circle().stroke(.white, lineWidth: 4).frame(width: 74, height: 74)
            } else {
                Circle().fill(.clear).frame(width: 78, height: 78).cameraGlass(in: Circle(), interactive: false)
                Circle().strokeBorder(.white.opacity(0.3), lineWidth: 1).frame(width: 78, height: 78)
            }
        }
    }
}

/// Short lines pointing outward, clockwise from the top.
struct TickRing: Shape {
    let count: Int
    let length: CGFloat
    var portion = 1.0

    func path(in rect: CGRect) -> Path {
        let radius = min(rect.width, rect.height) / 2
        return Path { path in
            for tick in 0..<Int((Double(count) * min(max(portion, 0), 1)).rounded()) {
                let angle = 2 * .pi * Double(tick) / Double(count)
                let direction = CGPoint(x: sin(angle), y: -cos(angle))
                path.move(to: CGPoint(x: rect.midX + direction.x * (radius - length), y: rect.midY + direction.y * (radius - length)))
                path.addLine(to: CGPoint(x: rect.midX + direction.x * radius, y: rect.midY + direction.y * radius))
            }
        }
    }
}

struct Thumbnail: View {
    let camera: CameraModel
    let style: CameraStyle
    let open: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: style == .classic ? 8 : 24)
        Button(action: open) {
            ZStack {
                Color.white.opacity(0.12)
                if let photo = camera.lastPhoto {
                    Image(uiImage: photo).resizable().scaledToFill().turned(camera.iconAngle)
                } else {
                    Image(systemName: "photo.on.rectangle").foregroundStyle(.white.opacity(0.7)).turned(camera.iconAngle)
                }
                if camera.pendingPhotos > 0 {
                    Color.black.opacity(0.35)
                    ProgressView().tint(.white)
                }
            }
            .frame(width: 48, height: 48)
            .clipShape(shape)
            .overlay { shape.stroke(.white.opacity(0.2), lineWidth: 0.5) }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Last photo or video")
        .accessibilityValue(camera.pendingPhotos > 0 ? "Saving" : "")
    }
}

// MARK: Zoom

/// Lens buttons. Drag across them for any zoom in between.
struct LensPicker: View {
    let camera: CameraModel
    var isVertical = false
    @State private var startZoom: CGFloat?

    var body: some View {
        let selected = camera.lenses.last { $0.zoom <= camera.zoom + 0.01 } ?? camera.lenses.first
        let layout = isVertical ? AnyLayout(VStackLayout(spacing: 2)) : AnyLayout(HStackLayout(spacing: 2))
        VStack(spacing: 6) {
            if startZoom != nil { ZoomDial(camera: camera).transition(.opacity) }
            layout {
                if camera.canReframe {
                    Button { camera.toggleFraming() } label: {
                        Image(systemName: camera.isWideFraming ? "rectangle.portrait.rotate" : "rectangle.landscape.rotate")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(camera.isWideFraming ? .yellow : .white)
                            .turned(camera.iconAngle)
                            .frame(width: 34, height: 34)
                            .background(.black.opacity(0.45), in: Circle())
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(camera.isWideFraming ? "Frame tall" : "Frame wide")
                }
                ForEach(camera.lenses) { lens in
                    let isSelected = lens == selected
                    Button { camera.setZoom(lens.zoom, animated: true) } label: {
                        Text(isSelected ? camera.zoomText : lens.label)
                            .font(.system(size: isSelected ? 13 : 12, weight: .semibold))
                            .foregroundStyle(isSelected ? .yellow : .white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .turned(camera.iconAngle)
                            .frame(width: isSelected ? 38 : 28, height: isSelected ? 38 : 28)
                            .background(.black.opacity(0.45), in: Circle())
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Zoom \(lens.label)×")
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
        }
        .simultaneousGesture(DragGesture(minimumDistance: 10)
            .onChanged { drag in
                let start = startZoom ?? camera.zoom
                if startZoom == nil { withAnimation(.easeOut(duration: 0.15)) { startZoom = start } }
                let distance = isVertical ? drag.translation.height : -drag.translation.width
                camera.setZoom(start * pow(2, distance / 90))
            }
            .onEnded { _ in withAnimation(.easeOut(duration: 0.3)) { startZoom = nil } })
        .sensoryFeedback(.selection, trigger: selected?.zoom)
    }
}

/// A ruler that slides under a fixed pointer. Each doubling of zoom takes the same distance.
private struct ZoomDial: View {
    let camera: CameraModel

    var body: some View {
        // Read here, because what a canvas reads while drawing isn't observed.
        let range = camera.zoomRange, current = log2(camera.zoom)
        Canvas { context, size in
            guard let range else { return }
            let first = Int((log2(range.lowerBound) * 10).rounded(.up)), last = Int((log2(range.upperBound) * 10).rounded(.down))
            guard first <= last else { return }
            for step in first...last {
                let x = size.width / 2 + (Double(step) / 10 - current) * 90
                guard x > 0, x < size.width else { continue }
                let isMajor = step % 10 == 0, height: Double = isMajor ? 14 : 8
                let fade = 1 - abs(x - size.width / 2) / (size.width / 2)
                context.fill(Path(CGRect(x: x, y: size.height - height, width: 1, height: height)), with: .color(.white.opacity(fade)))
            }
            context.fill(Path(CGRect(x: size.width / 2 - 1, y: size.height - 20, width: 2, height: 20)), with: .color(.yellow))
        }
        .frame(width: 260, height: 26)
        .accessibilityHidden(true)
    }
}

// MARK: Overlays

struct GridLines: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            for i in 1...2 {
                let x = rect.width * CGFloat(i) / 3, y = rect.height * CGFloat(i) / 3
                path.move(to: CGPoint(x: x, y: 0))
                path.addLine(to: CGPoint(x: x, y: rect.height))
                path.move(to: CGPoint(x: 0, y: y))
                path.addLine(to: CGPoint(x: rect.width, y: y))
            }
        }
    }
}

/// Shows how far the phone is tilted, and turns yellow when it is straight.
struct LevelLine: View {
    @State private var motion = Motion()

    @MainActor @Observable final class Motion {
        @ObservationIgnored private let manager = CMMotionManager()
        /// Degrees from the nearest straight position, or nil when lying flat.
        var tilt: Double?

        func start() {
            guard manager.isDeviceMotionAvailable, !manager.isDeviceMotionActive else { return }
            manager.deviceMotionUpdateInterval = 1 / 30
            manager.startDeviceMotionUpdates(to: .main) { [weak self] data, _ in
                let tilt = data.flatMap { LevelLine.tilt(x: $0.gravity.x, y: $0.gravity.y) }
                MainActor.assumeIsolated { self?.tilt = tilt }
            }
        }

        func stop() { manager.stopDeviceMotionUpdates() }
    }

    nonisolated static func tilt(x: Double, y: Double) -> Double? {
        guard (x * x + y * y).squareRoot() > 0.35 else { return nil }
        let angle = atan2(x, -y) * 180 / .pi
        return angle - (angle / 90).rounded() * 90
    }

    var body: some View {
        ZStack {
            if let tilt = motion.tilt, abs(tilt) < 12 {
                let isStraight = abs(tilt) < 0.6
                HStack(spacing: 108) {
                    Rectangle().frame(width: 22, height: 1)
                    Rectangle().frame(width: 22, height: 1)
                }
                Rectangle().frame(width: 100, height: 1).rotationEffect(.degrees(isStraight ? 0 : -tilt))
                    .foregroundStyle(isStraight ? .yellow : .white)
            }
        }
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.5), radius: 1)
        .onAppear { motion.start() }
        .onDisappear { motion.stop() }
        .accessibilityHidden(true)
    }
}

struct RecordingTime: View {
    let recording: CameraModel.Recording

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { timeline in
            Text(Self.text(recording.seconds(at: timeline.date)))
                .font(.system(size: 17, weight: .medium).monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(recording.isPaused ? .gray : .red, in: RoundedRectangle(cornerRadius: 6))
        }
        .accessibilityLabel(recording.isPaused ? "Paused" : "Recording")
    }

    nonisolated static func text(_ seconds: TimeInterval) -> String {
        Duration.seconds(Int(max(0, seconds))).formatted(.time(pattern: .hourMinuteSecond(padHourToLength: 2)))
    }
}
