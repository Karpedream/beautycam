import AppIntents

/// Opens the camera from the Lock Screen, Control Center, Action button and Camera Control.
/// iOS needs this same intent in the app and in both extensions.
struct OpenCameraIntent: CameraCaptureIntent {
    /// The camera's preferences, encoded, because the Lock Screen camera can't read the app's own.
    struct AppContext: Codable, Sendable {
        var preferences: Data
    }

    static let title: LocalizedStringResource = "Open Beauty Camera"
    static let description = IntentDescription("Opens the camera with beauty mode.")

    @MainActor func perform() async throws -> some IntentResult { .result() }
}
