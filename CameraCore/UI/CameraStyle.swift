import SwiftUI

/// Follows the look of the iPhone's own Camera on each version of iOS.
enum CameraStyle: String {
    /// iOS 18: solid buttons, modes above the shutter, settings behind an arrow.
    case classic
    /// iOS 26: Liquid Glass, modes beneath the shutter, settings button at the top right.
    case glass
    /// iOS 27: settings button beside the shutter and a strip of chosen controls at the top.
    case strip

    static let current: CameraStyle = {
        #if DEBUG || targetEnvironment(simulator)
        if let name = ProcessInfo.processInfo.environment["BEAUTYCAM_STYLE"], let style = CameraStyle(rawValue: name) { return style }
        #endif
        if #available(iOS 27, *) { return .strip }
        if #available(iOS 26, *) { return .glass }
        return .classic
    }()
}

extension View {
    /// Liquid Glass where the system has it, a dark tint elsewhere.
    @ViewBuilder func cameraGlass(in shape: some Shape, interactive: Bool = true) -> some View {
        if #available(iOS 26, *) {
            glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
        } else {
            background(.black.opacity(0.45), in: shape).background(.ultraThinMaterial, in: shape)
        }
    }

    func turned(_ angle: Double) -> some View {
        rotationEffect(.degrees(angle)).animation(.easeInOut(duration: 0.25), value: angle)
    }
}

/// A round button like those around the shutter.
struct RoundButton: View {
    let icon: String
    let label: LocalizedStringKey
    var isOn = false
    var angle = 0.0
    var size: CGFloat = 48
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: size * 0.42, weight: .medium))
                .foregroundStyle(isOn ? .yellow : .white)
                .turned(angle)
                .frame(width: size, height: size)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .cameraGlass(in: Circle())
        .accessibilityLabel(label)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
