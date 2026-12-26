import Foundation

/// Strength of each effect, within 0...1.
struct BeautySettings: Codable, Equatable {
    var isEnabled = true
    @Clamped var smooth = 0.5
    /// How much lighter the skin is made. 0 is natural.
    @Clamped var light = 0.0
    /// These two change the shape of the face, so they are off until chosen.
    @Clamped var slim = 0.0
    @Clamped var eyes = 0.0
    @Clamped var blur = 0.0

    static let `default` = BeautySettings()
    static let off: BeautySettings = {
        var settings = BeautySettings()
        settings.isEnabled = false
        (settings.smooth, settings.light, settings.slim, settings.eyes, settings.blur) = (0, 0, 0, 0, 0)
        return settings
    }()

    /// About f/4.5, where Apple's Portrait mode starts.
    static let portraitBlur = 0.52
    /// The lens opening that blurs by this much, from f/16 up to f/1.4.
    static func aperture(blur: Double) -> Double { 16 * pow(1.4 / 16, min(max(blur, 0), 1)) }

    /// Blur needs them too, to focus on the eyes.
    var needsFaces: Bool { hasEffect }
    var needsPersonMask: Bool { isEnabled && (blur > 0 || light > 0) }
    var hasEffect: Bool { isEnabled && (smooth > 0 || light > 0 || slim > 0 || eyes > 0 || blur > 0) }
}

extension BeautySettings {
    private enum CodingKeys: String, CodingKey {
        case isEnabled, smooth, light
        /// Named anew when these were turned off by default, so everyone starts with them off.
        case slim = "slimFace", eyes = "largerEyes", blur = "photoBlur"
    }

    /// Anything missing keeps its default, so settings saved by another version still load.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? isEnabled
        smooth = try container.decodeIfPresent(Double.self, forKey: .smooth) ?? smooth
        light = try container.decodeIfPresent(Double.self, forKey: .light) ?? light
        slim = try container.decodeIfPresent(Double.self, forKey: .slim) ?? slim
        eyes = try container.decodeIfPresent(Double.self, forKey: .eyes) ?? eyes
        blur = try container.decodeIfPresent(Double.self, forKey: .blur) ?? blur
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(isEnabled, forKey: .isEnabled)
        try container.encode(smooth, forKey: .smooth)
        try container.encode(light, forKey: .light)
        try container.encode(slim, forKey: .slim)
        try container.encode(eyes, forKey: .eyes)
        try container.encode(blur, forKey: .blur)
    }
}

@propertyWrapper
struct Clamped: Equatable {
    private var value: Double

    init(wrappedValue: Double) { value = Self.clamp(wrappedValue) }

    var wrappedValue: Double {
        get { value }
        set { value = Self.clamp(newValue) }
    }

    private static func clamp(_ value: Double) -> Double {
        value.isFinite ? min(max(value, 0), 1) : 0
    }
}

extension BeautySettings {
    private static let key = "beautySettings"

    static func load(from defaults: UserDefaults = .standard) -> BeautySettings {
        guard let data = defaults.data(forKey: key),
              let settings = try? JSONDecoder().decode(BeautySettings.self, from: data)
        else { return .default }
        return settings
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(try? JSONEncoder().encode(self), forKey: Self.key)
    }
}
