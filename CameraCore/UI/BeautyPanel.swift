import SwiftUI

/// One slider at a time, so the preview stays visible while adjusting.
struct BeautyPanel: View {
    @Binding var settings: BeautySettings
    @Binding var isComparing: Bool
    /// Portrait blurs even with beauty off, and by default.
    var isPortrait = false
    @State private var effect = Effect.smooth

    enum Effect: CaseIterable, Identifiable {
        case smooth, light, slim, eyes, blur
        var id: Self { self }

        var title: LocalizedStringResource {
            switch self {
            case .smooth: "Smooth"
            case .light: "Lighten"
            case .slim: "Slim"
            case .eyes: "Eyes"
            case .blur: "Blur"
            }
        }

        var icon: String {
            switch self {
            case .smooth: "drop"
            case .light: "sun.max"
            case .slim: "face.smiling"
            case .eyes: "eye"
            case .blur: "person.and.background.dotted"
            }
        }

        var keyPath: WritableKeyPath<BeautySettings, Double> {
            switch self {
            case .smooth: \.smooth
            case .light: \.light
            case .slim: \.slim
            case .eyes: \.eyes
            case .blur: \.blur
            }
        }
    }

    private var canCompare: Bool { settings.hasEffect || (isPortrait && settings.blur > 0) }

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 12) {
                Toggle("Beauty", isOn: $settings.isEnabled).labelsHidden().tint(.yellow)
                Slider(value: $settings[dynamicMember: effect.keyPath], in: 0...1)
                    .tint(.yellow)
                    .disabled(!settings.isEnabled && !(isPortrait && effect == .blur))
                    .accessibilityLabel(Text(effect.title))
                Text((settings[keyPath: effect.keyPath] * 100).rounded(), format: .number)
                    .font(.footnote.monospacedDigit())
                    .frame(width: 36, alignment: .trailing)
                    .accessibilityHidden(true)
            }
            if effect == .light {
                HStack {
                    Text("Natural skin")
                    Spacer()
                    Text("Lighter")
                }
                .font(.caption2).foregroundStyle(.white.opacity(0.7)).padding(.leading, 63).padding(.trailing, 48)
                .accessibilityHidden(true)
            }
            HStack(spacing: 0) {
                ForEach(Effect.allCases) { item in
                    Button { effect = item } label: {
                        label(item.title, item.icon, selected: item == effect)
                    }
                    .accessibilityAddTraits(item == effect ? .isSelected : [])
                }
                Button { isComparing.toggle() } label: {
                    label("Compare", "square.split.2x1", selected: isComparing)
                }
                .disabled(!canCompare)
                .opacity(canCompare ? 1 : 0.35)
                .accessibilityHint("Shows the original beside the effects")
                .accessibilityAddTraits(isComparing ? .isSelected : [])
                Button {
                    let isEnabled = settings.isEnabled
                    var fresh = BeautySettings.default
                    fresh.isEnabled = isEnabled
                    if isPortrait { fresh.blur = BeautySettings.portraitBlur }
                    settings = fresh
                } label: {
                    label("Reset", "arrow.counterclockwise", selected: false)
                }
            }
        }
        .onChange(of: canCompare) { _, can in if !can { isComparing = false } }
        .onDisappear { isComparing = false }
    }

    private func label(_ title: LocalizedStringResource, _ icon: String, selected: Bool) -> some View {
        VStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 17)).frame(height: 20)
            Text(title).font(.system(size: 11, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
        }
        .foregroundStyle(selected ? .yellow : .white)
        .frame(maxWidth: .infinity, minHeight: 46)
    }
}
