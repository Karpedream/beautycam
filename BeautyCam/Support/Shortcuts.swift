import AppIntents
import UniformTypeIdentifiers

enum CameraChoice: String, AppEnum {
    case photo, selfie, video, portrait
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Camera Mode"
    static let caseDisplayRepresentations: [CameraChoice: DisplayRepresentation] = [
        .photo: "Photo", .selfie: "Selfie", .video: "Video", .portrait: "Portrait"
    ]
}

struct OpenModeIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Beauty Camera Mode"
    static let description = IntentDescription("Opens the camera ready for a photo, selfie, video or portrait.")
    @available(iOS 26, *) static var supportedModes: IntentModes { .foreground }
    /// The same, for iOS 18.
    static let openAppWhenRun = true

    @Parameter(title: "Mode", default: .photo) var mode: CameraChoice

    @MainActor func perform() async throws -> some IntentResult {
        let wanted: CameraMode = mode == .video ? .video : mode == .portrait ? .portrait : .photo
        BeautyCamApp.camera.open(wanted, front: mode == .selfie)
        return .result()
    }
}

struct BeautifyPhotoIntent: AppIntent {
    static let title: LocalizedStringResource = "Beautify Photo"
    static let description = IntentDescription("Applies your beauty settings to a picture and returns the result.")

    @Parameter(title: "Photo", supportedContentTypes: [.image]) var photo: IntentFile

    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        var settings = BeautySettings.load()
        settings.isEnabled = true
        let input = photo.data
        let output = try await Task.detached { try PhotoProcessor().process(input, settings: settings) }.value
        let name = URL(filePath: photo.filename).deletingPathExtension().lastPathComponent
        // Nothing to apply returns the original file.
        return .result(value: output == input ? photo : IntentFile(data: output, filename: name + ".heic", type: .heic))
    }
}

struct CameraShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: OpenModeIntent(), phrases: ["Open \(.applicationName) in \(\.$mode)", "Take a \(\.$mode) with \(.applicationName)"],
                    shortTitle: "Open Camera", systemImageName: "camera")
        AppShortcut(intent: BeautifyPhotoIntent(), phrases: ["Beautify a photo with \(.applicationName)"],
                    shortTitle: "Beautify Photo", systemImageName: "wand.and.sparkles")
    }
}
