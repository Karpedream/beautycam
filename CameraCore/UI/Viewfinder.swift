import SwiftUI

/// The live picture with focus, zoom and swipe gestures, and the flip animation.
struct Viewfinder: View {
    let camera: CameraModel
    let size: CGSize
    @Binding var blink: Bool
    let openControls: () -> Void
    @State private var focusPoint: CGPoint?
    @State private var focusID = 0
    @State private var pinchStart: CGFloat?
    @State private var angle = 0.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            PreviewView(renderer: camera.renderer)
                .accessibilityLabel("Camera preview")
            if camera.preferences.grid { GridLines().stroke(.white.opacity(0.35), lineWidth: 0.5) }
            if camera.preferences.level { LevelLine() }
            if camera.isComparing {
                HStack {
                    Text("Before").frame(maxWidth: .infinity)
                    Text("After").frame(maxWidth: .infinity)
                }
                .font(.system(size: 13, weight: .semibold)).shadow(radius: 4)
                .frame(maxHeight: .infinity, alignment: .top).padding(.top, size.height > size.width * 1.9 ? 120 : size.height > size.width * 1.7 ? 72 : 16)
                .allowsHitTesting(false)
            }
            if blink { Color.black }
            if let countdown = camera.countdown {
                Text(countdown, format: .number)
                    .font(.system(size: 130, weight: .thin))
                    .contentTransition(.numericText(countsDown: true))
                    .animation(.default, value: countdown)
                    .turned(camera.iconAngle)
                    .shadow(radius: 8)
            }
            if let focusPoint { FocusMarker(camera: camera).id(focusID).position(focusPoint) }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .contentShape(Rectangle())
        .rotation3DEffect(.degrees(angle), axis: (0, 1, 0), perspective: 0.4)
        .gesture(gestures)
        .overlay(alignment: .top) {
            if camera.isFocusLocked {
                Text("AE/AF LOCK").font(.system(size: 13, weight: .semibold)).foregroundStyle(.black)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(.yellow, in: RoundedRectangle(cornerRadius: 4)).padding(.top, 12)
            }
        }
        .task(id: focusID) {
            guard focusPoint != nil, !camera.isFocusLocked else { return }
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { focusPoint = nil }
        }
        .onChange(of: camera.isFocusLocked) { _, isLocked in if !isLocked { focusPoint = nil } }
        .onChange(of: camera.mode) { focusPoint = nil }
        .onChange(of: camera.flipCount) {
            focusPoint = nil
            Task { await turnOver() }
        }
    }

    /// Turns the picture away like a card, then brings in the other camera from behind.
    private func turnOver() async {
        guard !reduceMotion else { return }
        withAnimation(.easeIn(duration: 0.2)) { angle = 90 }
        try? await Task.sleep(for: .milliseconds(200))
        var instantly = Transaction()
        instantly.disablesAnimations = true
        withTransaction(instantly) { angle = -90 }
        try? await Task.sleep(for: .milliseconds(20))
        withAnimation(.easeOut(duration: 0.28)) { angle = 0 }
    }

    private var gestures: some Gesture {
        let tap = SpatialTapGesture().onEnded { focus(at: $0.location, locked: false) }
        let hold = LongPressGesture(minimumDuration: 0.7).sequenced(before: DragGesture(minimumDistance: 0))
            .onChanged { value in
                if case .second(true, let drag?) = value, !camera.isFocusLocked { focus(at: drag.startLocation, locked: true) }
            }
        let swipe = DragGesture(minimumDistance: 35).onEnded { drag in
            let x = drag.translation.width, y = drag.translation.height
            guard camera.recording == nil, pinchStart == nil else { return }
            if abs(x) > abs(y) * 1.5 { camera.selectMode(offset: x < 0 ? 1 : -1) } else if y < -50 { openControls() }
        }
        let pinch = MagnifyGesture().onChanged { value in
            let start = pinchStart ?? camera.zoom
            pinchStart = start
            camera.setZoom(start * value.magnification)
        }.onEnded { _ in pinchStart = nil }
        return pinch.simultaneously(with: swipe.exclusively(before: hold.exclusively(before: tap)))
    }

    private func focus(at point: CGPoint, locked: Bool) {
        guard camera.status == .running, CGRect(origin: .zero, size: size).contains(point) else { return }
        focusPoint = point
        focusID += 1
        // The preview fills this area, so part of the picture may be cut off at the edges.
        let shape = size.width / size.height, frame = camera.frameAspect
        var x = point.x / size.width, y = point.y / size.height
        if frame > shape { x = 0.5 + (x - 0.5) * shape / frame } else { y = 0.5 + (y - 0.5) * frame / shape }
        camera.focus(at: CGPoint(x: x, y: y), locked: locked)
    }
}

private struct FocusMarker: View {
    let camera: CameraModel
    @State private var isSettled = false
    @State private var startBias: Float?

    var body: some View {
        HStack(spacing: 8) {
            Rectangle().stroke(.yellow, lineWidth: 1).frame(width: 74, height: 74)
                .scaleEffect(isSettled ? 1 : 1.4)
            ZStack {
                Rectangle().fill(.yellow.opacity(0.8)).frame(width: 1, height: 110).opacity(startBias == nil ? 0 : 1)
                Image(systemName: "sun.max.fill").foregroundStyle(.yellow).offset(y: CGFloat(-camera.exposureBias) * 24)
            }
            .frame(width: 44, height: 130)
            .contentShape(Rectangle())
            .highPriorityGesture(DragGesture(minimumDistance: 2).onChanged { drag in
                let start = startBias ?? camera.exposureBias
                startBias = start
                camera.exposureBias = min(max(start - Float(drag.translation.height / 50), -2), 2)
            }.onEnded { _ in startBias = nil })
            .accessibilityElement()
            .accessibilityLabel("Exposure")
            .accessibilityValue(Text(camera.exposureBias, format: .number.precision(.fractionLength(1))))
            .accessibilityAdjustableAction { direction in
                camera.exposureBias = min(max(camera.exposureBias + (direction == .increment ? 0.3 : -0.3), -2), 2)
            }
        }
        .offset(x: 26)
        .onAppear { withAnimation(.easeOut(duration: 0.2)) { isSettled = true } }
    }
}
