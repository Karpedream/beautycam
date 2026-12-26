import AVFoundation
import AVKit
import SwiftUI

struct CameraScreen: View {
    @Bindable var camera: CameraModel
    let openPhotos: () -> Void
    var openLink: ((URL) -> Void)?
    var openSettings: (() -> Void)?
    /// Off while something covers the camera, so the volume buttons don't take photos.
    var takesButtons = true

    @State private var showsPanel = false
    @State private var detail: ControlItem?
    @State private var isEditing = false
    @State private var blink = false
    @State private var panelHeight: CGFloat = 0
    private let style = CameraStyle.current

    var body: some View {
        GeometryReader { geometry in
            let full = CGSize(width: geometry.size.width + geometry.safeAreaInsets.leading + geometry.safeAreaInsets.trailing,
                              height: geometry.size.height + geometry.safeAreaInsets.top + geometry.safeAreaInsets.bottom)
            // iPad and an open iPhone Duo have room for controls at the side.
            let isWide = min(full.width, full.height) >= 580
            ZStack {
                Color.black
                if isWide { wideLayout(full, geometry.safeAreaInsets) } else { tallLayout(full, geometry.safeAreaInsets) }
            }
            .ignoresSafeArea()
            .onChange(of: full, initial: true) { _, size in camera.setScreen(size, isUnfolded: min(size.width, size.height) >= 580) }
        }
        .background(.black)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .onCameraCaptureEvent(isEnabled: takesButtons && camera.status == .running) { event in
            if event.phase == .ended { capture() }
        }
        .alert(AppInfo.name, isPresented: $camera.showsMessage) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(camera.message ?? "")
        }
        .onChange(of: camera.mode) { closePanel() }
        .onChange(of: camera.recording != nil) { closePanel() }
        .onAppear(perform: openForScreenshot)
    }

    // MARK: iPhone

    private func tallLayout(_ full: CGSize, _ insets: EdgeInsets) -> some View {
        let top = max(insets.top, 12) + 46
        let bottom = max(insets.bottom, 10) + (style == .classic ? 140 : 144)
        let picture = pictureSize(in: full, below: top, above: bottom, modesTop: full.height - max(insets.bottom, 10) - Self.modeRowHeight - 5)
        // Where there is a border over the picture, the controls sit just inside it rather than across its edge.
        let barTop = picture.isFramed ? max(max(insets.top, 12), picture.center - picture.size.height / 2 + 4) : max(insets.top, 12)
        let showsMenu = showsPanel && style != .classic, menuBottom = max(insets.bottom - 14, 8)
        // The shutter and what is beside and above it rise to sit just over an open menu, and stay usable.
        let shutterBottom = max(insets.bottom, 10) + Self.modeRowHeight
        // Over framed video they also keep clear of the picture's lower edge.
        let resting: CGFloat = picture.isFramed ? 18 : 0
        let lift = showsMenu && panelHeight > 0 ? max(resting, menuBottom + panelHeight + 14 - shutterBottom) : resting
        return ZStack {
            Viewfinder(camera: camera, size: picture.size, blink: $blink, openControls: openPanel)
                .overlay { if picture.isUnderControls, !picture.isFramed { shading(top: top, bottom: bottom) } }
                .position(x: full.width / 2, y: picture.center)
            statusOverlay.frame(width: full.width, height: max(0, full.height - top - bottom)).position(x: full.width / 2, y: top + (full.height - top - bottom) / 2)

            if showsMenu { closingLayer }
            VStack(spacing: 0) {
                topBar.frame(height: 46).shadow(color: .black.opacity(picture.isFramed ? 0.5 : 0), radius: 3).padding(.top, barTop)
                Spacer(minLength: 0)
                linkButton.offset(y: -lift)
                if style == .classic, showsPanel, let detail {
                    ControlOptions(item: detail, camera: camera)
                        .padding(12)
                        .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 18))
                        .padding(.horizontal, 10)
                } else if camera.recording == nil || camera.mode != .slowMotion {
                    // Over the tall grid of controls, zoom would cover the middle of the picture.
                    let isCovering = showsMenu && detail == nil
                    lensRow.offset(y: -lift).opacity(isCovering ? 0 : 1).allowsHitTesting(!isCovering)
                }
                bottomControls(lift: lift)
                    .padding(.top, 8)
                    .frame(height: style == .classic ? 140 : 144)
                    .padding(.bottom, max(insets.bottom, 10))
            }
            if showsMenu {
                panel.padding(.horizontal, 10).padding(.bottom, menuBottom)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .frame(width: full.width, height: full.height)
        .animation(.snappy, value: lift)
    }

    /// The modes and the gap over them, below the shutter.
    private static let modeRowHeight: CGFloat = 59

    private struct Picture {
        var size: CGSize
        var center: CGFloat
        var isUnderControls: Bool
        /// Shown whole with a border above and below, though controls sit on it.
        var isFramed = false
    }

    /// Fits the picture between the bars, or lets tall video run underneath them.
    private func pictureSize(in full: CGSize, below top: CGFloat, above bottom: CGFloat, modesTop: CGFloat) -> Picture {
        var shape = camera.frameAspect
        if let ratio = camera.cropRatio { shape = shape < 1 ? 1 / ratio : ratio }
        let natural = CGSize(width: full.width, height: full.width / max(shape, 0.3))
        let room = full.height - top - bottom
        if natural.height <= room + 1 {
            // Short pictures sit where a 4:3 one would be centered, so switching doesn't jump around.
            let slot = min(room, full.width * 4 / 3)
            return Picture(size: natural, center: top + slot / 2, isUnderControls: false)
        }
        // Tall video ends just above the modes, leaving a border at the top too, if the screen is long enough.
        if style != .classic, !camera.mode.isStill, modesTop - natural.height > 20 {
            return Picture(size: natural, center: modesTop - natural.height / 2, isUnderControls: true, isFramed: true)
        }
        if natural.height <= full.height {
            let center = max(natural.height / 2, min(top + natural.height / 2, full.height - natural.height / 2))
            return Picture(size: natural, center: shape > 0.6 ? center : full.height / 2, isUnderControls: true)
        }
        return Picture(size: CGSize(width: full.height * shape, height: full.height), center: full.height / 2, isUnderControls: true)
    }

    private func shading(top: CGFloat, bottom: CGFloat) -> some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.black.opacity(0.45), .clear], startPoint: .top, endPoint: .bottom).frame(height: top)
            Spacer(minLength: 0)
            LinearGradient(colors: [.clear, .black.opacity(0.5)], startPoint: .top, endPoint: .bottom).frame(height: bottom)
        }
        .allowsHitTesting(false)
    }

    private var lensRow: some View {
        ZStack {
            if camera.lenses.count > 1 || camera.canReframe { LensPicker(camera: camera) }
        }
        .frame(minHeight: 44)
        .padding(.bottom, 4)
    }

    // MARK: Top

    @ViewBuilder private var topBar: some View {
        if let recording = camera.recording {
            RecordingTime(recording: recording)
        } else {
            switch style {
            case .classic:
                HStack {
                    quickButton(.flash)
                    Spacer()
                    Button { withAnimation(.snappy) { showsPanel.toggle(); detail = nil } } label: {
                        Image(systemName: "chevron.up").rotationEffect(.degrees(showsPanel ? 180 : 0))
                            .font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                            .frame(width: 30, height: 30).background(.white.opacity(0.15), in: Circle()).frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Camera controls")
                    Spacer()
                    quickButton(camera.mode == .photo ? .live : camera.mode == .portrait ? .depth : .format)
                }
                .padding(.horizontal, 14)
            case .glass:
                HStack {
                    let leading = camera.mode == .portrait ? ControlItem.depth : .format
                    if leading.isAvailable(in: camera) {
                        quickButton(leading).frame(minWidth: 56).cameraGlass(in: Capsule())
                    }
                    Spacer()
                    HStack(spacing: 2) {
                        quickButton(.flash)
                        Button(action: togglePanel) {
                            Image(systemName: "circle.grid.3x3.fill").font(.system(size: 15)).foregroundStyle(.white)
                                .turned(camera.iconAngle).frame(width: 44, height: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Camera controls")
                    }
                    .padding(.horizontal, 4)
                    .cameraGlass(in: Capsule())
                }
                .padding(.horizontal, 16)
            case .strip:
                strip
            }
        }
    }

    private var strip: some View {
        // Portrait always offers its blur, like Apple's Camera.
        let items = [ControlItem.depth] + camera.preferences.quickControls.compactMap(ControlItem.init).filter { $0 != .depth }
        let chosen = items.filter { $0.isAvailable(in: camera) }
        return HStack(spacing: 14) { ForEach(chosen, content: quickButton) }
    }

    /// Opens a control's options from outside the panel, or changes it at once.
    @ViewBuilder private func quickButton(_ item: ControlItem) -> some View {
        if item.isAvailable(in: camera) {
            Button {
                if item == .flash {
                    camera.flash = camera.flash == .auto ? .on : camera.flash == .on ? .off : .auto
                } else if item.tap(camera) {
                    withAnimation(.snappy) {
                        if showsPanel, detail == item { closePanel() } else { (detail, showsPanel, isEditing) = (item, true, false) }
                    }
                }
            } label: {
                ControlGlyph(item: item, camera: camera, size: 19).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(item.name(camera)))
            .accessibilityValue(item.accessibilityValue(camera))
        } else {
            Color.clear.frame(width: 44, height: 44).accessibilityHidden(true)
        }
    }

    // MARK: Bottom

    private func bottomControls(lift: CGFloat) -> some View {
        let isRecording = camera.recording != nil, hidesModes = isRecording || (showsPanel && style != .classic)
        return VStack(spacing: style == .classic ? 8 : 14) {
            if style == .classic {
                Group {
                    if showsPanel { classicControls } else { ModePicker(camera: camera, style: style, tapCurrent: openPanel) }
                }
                .frame(height: 40)
                .opacity(isRecording ? 0 : 1)
                .allowsHitTesting(!isRecording)
                HStack {
                    leadingButton { Thumbnail(camera: camera, style: style, open: openPhotos) }
                    Spacer()
                    shutter
                    Spacer()
                    trailingButton { flipButton }
                }
                .padding(.horizontal, 24)
            } else {
                HStack {
                    leadingButton { beautyButton }
                    Spacer()
                    shutter
                    Spacer()
                    trailingButton {
                        if style == .strip {
                            RoundButton(icon: "circle.grid.3x3.fill", label: "Camera controls", angle: camera.iconAngle, action: togglePanel)
                        } else {
                            Color.clear.frame(width: 48, height: 48)
                        }
                    }
                }
                .padding(.horizontal, 32)
                .offset(y: -lift)
                HStack(spacing: 10) {
                    Thumbnail(camera: camera, style: style, open: openPhotos)
                    ModePicker(camera: camera, style: style, tapCurrent: openPanel)
                    flipButton
                }
                .padding(.horizontal, 32)
                .opacity(hidesModes ? 0 : 1)
                .allowsHitTesting(!hidesModes)
            }
        }
    }

    private var shutter: some View { ShutterButton(camera: camera, style: style, didCapture: flashScreen) }

    private var flipButton: some View {
        RoundButton(icon: "arrow.triangle.2.circlepath", label: camera.isFront ? "Switch to back camera" : "Switch to front camera",
                    angle: camera.iconAngle + Double(camera.flipCount) * 180) { camera.flip() }
    }

    private var beautyButton: some View {
        RoundButton(icon: "wand.and.sparkles", label: "Beauty", isOn: camera.preferences.beauty.isEnabled && camera.mode.allowsBeauty,
                    angle: camera.iconAngle) {
            withAnimation(.snappy) {
                if showsPanel, detail == .beauty { closePanel() } else { (detail, showsPanel, isEditing) = (.beauty, true, false) }
            }
        }
        .opacity(camera.mode.allowsBeauty ? 1 : 0)
        .disabled(!camera.mode.allowsBeauty)
    }

    /// While recording, the outer buttons become pause and take a still.
    @ViewBuilder private func leadingButton(@ViewBuilder _ normal: () -> some View) -> some View {
        if let recording = camera.recording, camera.mode != .timeLapse {
            RoundButton(icon: recording.isPaused ? "play.fill" : "pause.fill", label: recording.isPaused ? "Resume" : "Pause",
                        angle: camera.iconAngle) { camera.togglePause() }
        } else {
            normal().opacity(camera.recording == nil ? 1 : 0)
        }
    }

    @ViewBuilder private func trailingButton(@ViewBuilder _ normal: () -> some View) -> some View {
        if camera.recording != nil {
            if camera.mode == .video {
                Button { flashScreen(); camera.capture() } label: {
                    Circle().fill(.white).padding(5).overlay { Circle().stroke(.white, lineWidth: 2) }.frame(width: 46, height: 46)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Take photo")
            } else {
                Color.clear.frame(width: 48, height: 48)
            }
        } else {
            normal()
        }
    }

    /// iOS 18 swaps the modes for a scrolling row of controls.
    @ViewBuilder private var classicControls: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(ControlItem.available(in: camera)) { item in
                    Button { if item.tap(camera) { withAnimation(.snappy) { detail = detail == item ? nil : item } } } label: {
                        ControlGlyph(item: item, camera: camera, size: 18).frame(width: 42, height: 40)
                            .background(.white.opacity(detail == item ? 0.3 : 0.12), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(item.name(camera)))
                    .accessibilityValue(item.accessibilityValue(camera))
                }
            }
            .padding(.horizontal, 16)
        }
        .scrollIndicators(.hidden)
    }

    // MARK: iPad and open iPhone Duo

    private func wideLayout(_ full: CGSize, _ insets: EdgeInsets) -> some View {
        var shape = camera.frameAspect
        if let ratio = camera.cropRatio { shape = shape < 1 ? 1 / ratio : ratio }
        let width = min(full.width, full.height * shape)
        return ZStack {
            Viewfinder(camera: camera, size: CGSize(width: width, height: width / max(shape, 0.3)), blink: $blink, openControls: openPanel)
            statusOverlay
            if showsPanel { closingLayer }
            VStack { linkButton; Spacer() }.padding(.top, max(insets.top, 20) + 50)
            HStack(spacing: 0) {
                LensPicker(camera: camera, isVertical: true).padding(.leading, max(insets.leading, 16))
                Spacer()
                VStack(spacing: 18) {
                    trailingButton { flipButton }
                    RoundButton(icon: "circle.grid.3x3.fill", label: "Camera controls", action: togglePanel)
                        .opacity(camera.recording == nil ? 1 : 0)
                    shutter
                    leadingButton { Thumbnail(camera: camera, style: style, open: openPhotos) }
                    beautyButton.opacity(camera.recording == nil ? 1 : 0)
                    ModeColumn(camera: camera).opacity(camera.recording == nil ? 1 : 0).allowsHitTesting(camera.recording == nil)
                }
                .frame(width: 108)
                .padding(.trailing, max(insets.trailing, 12))
            }
            VStack {
                if let recording = camera.recording { RecordingTime(recording: recording) } else {
                    strip.padding(.horizontal, 12).cameraGlass(in: Capsule(), interactive: false)
                }
                Spacer()
            }
            .padding(.top, max(insets.top, 16))
            if showsPanel {
                panel.padding(.trailing, 132).padding(.bottom, max(insets.bottom, 20))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .frame(width: full.width, height: full.height)
    }

    // MARK: Panel

    /// Tapping outside the menu closes it. This sits under the other controls, so they keep working.
    private var closingLayer: some View {
        Color.clear.contentShape(Rectangle()).onTapGesture(perform: closePanel).accessibilityHidden(true)
    }

    // Options for one control leave the picture visible, so changes can be seen.
    private var panel: some View {
        ControlsPanel(camera: camera, style: style, detail: $detail, isEditing: $isEditing, close: closePanel)
            .onGeometryChange(for: CGFloat.self) { $0.size.height.rounded() } action: { panelHeight = $0 }
    }

    private func togglePanel() { showsPanel ? closePanel() : openPanel() }

    private func openPanel() {
        guard camera.recording == nil else { return }
        withAnimation(.snappy) { (detail, isEditing, showsPanel) = (nil, false, true) }
    }

    private func closePanel() {
        withAnimation(.snappy) { (showsPanel, detail, isEditing) = (false, nil, false) }
    }

    // MARK: Shared

    @ViewBuilder private var linkButton: some View {
        if let link = camera.link, let openLink {
            Button { openLink(link) } label: {
                Label(link.host() ?? String(localized: "Open link"), systemImage: "qrcode.viewfinder").font(.subheadline.weight(.semibold)).lineLimit(1)
                    .foregroundStyle(.black).padding(.horizontal, 14).frame(minHeight: 40).background(.yellow, in: Capsule())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 30)
            .padding(.bottom, 6)
        }
    }

    @ViewBuilder private var statusOverlay: some View {
        switch camera.status {
        case .denied:
            ContentUnavailableView {
                Label("Camera access is off", systemImage: "camera.fill")
            } description: {
                Text("Allow camera access to take photos.")
            } actions: {
                if let openSettings { Button("Open Settings", action: openSettings).buttonStyle(.borderedProminent) }
            }
        case .interrupted:
            ContentUnavailableView("Camera paused", systemImage: "pause.circle", description: Text("Another app or a call is using the camera."))
        case .unavailable:
            ContentUnavailableView {
                Label("Camera unavailable", systemImage: "camera.fill")
            } actions: {
                Button("Try Again") { camera.start() }.buttonStyle(.borderedProminent)
            }
        case .starting, .running:
            EmptyView()
        }
    }

    private func capture() {
        if camera.mode.isStill, camera.recording == nil, camera.timerSeconds == 0 { flashScreen() }
        camera.shutterPressed()
    }

    private func flashScreen() {
        blink = true
        withAnimation(.easeOut(duration: 0.18)) { blink = false }
    }

    private func openForScreenshot() {
        #if targetEnvironment(simulator)
        guard let name = ProcessInfo.processInfo.environment["BEAUTYCAM_PANEL"] else { return }
        (showsPanel, detail) = (true, ControlItem(rawValue: name))
        camera.isComparing = ProcessInfo.processInfo.environment["BEAUTYCAM_COMPARE"] != nil
        #endif
    }
}
