import LockedCameraCapture
import Photos
import SwiftUI

@main
struct BeautyCamApp: App {
    /// Shared with the Shortcuts actions.
    @MainActor static let camera = CameraModel()
    @Environment(\.scenePhase) private var scenePhase
    @State private var showsLastShot = false

    var body: some Scene {
        WindowGroup {
            CameraScreen(camera: Self.camera, openPhotos: openLastShot, openLink: { UIApplication.shared.open($0) },
                         openSettings: { open(UIApplication.openSettingsURLString) }, takesButtons: !showsLastShot)
                .fullScreenCover(isPresented: $showsLastShot) { LastShotViewer(openPhotos: openPhotos) }
                .preferredColorScheme(.dark)
                .onContinueUserActivity(NSUserActivityTypeLockedCameraCapture) { activity in
                    switch activity.userInfo?["destination"] as? String {
                    case "photos": openLastShot()
                    case "settings": open(UIApplication.openSettingsURLString)
                    default: break
                    }
                }
                .modifier(LockScreenSharing(camera: Self.camera))
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            switch phase {
            case .active:
                Self.camera.start()
                Task { if let image = await Shots.newestThumbnail() { Self.camera.showLibraryPhoto(image) } }
                updateExpiry()
            case .background: Self.camera.stop()
            default: break
            }
        }
    }

    /// Like Apple's Camera, shows the last photo or video. Without access to the library, opens Photos instead.
    private func openLastShot() {
        Task { if await Shots.requestAccess(), Shots.hasAny { showsLastShot = true } else { openPhotos() } }
    }

    private func openPhotos() { open("photos-redirect://") }

    private func open(_ address: String) {
        URL(string: address).map { UIApplication.shared.open($0) }
    }

    /// Shows the expiry date in the Settings app and keeps the reminder in step with its switch.
    private func updateExpiry() {
        let defaults = UserDefaults.standard
        defaults.set(AppExpiry.date?.formatted(date: .abbreviated, time: .shortened) ?? String(localized: "No expiry date"), forKey: "expiryText")
        if defaults.bool(forKey: "expiryReminder") {
            Task { await AppExpiry.scheduleReminder() }
        } else {
            AppExpiry.cancelReminder()
        }
    }
}

/// Gives the Lock Screen camera the current choices once they settle. A modifier of its own, so that
/// moving a slider doesn't update the whole app.
private struct LockScreenSharing: ViewModifier {
    let camera: CameraModel

    func body(content: Content) -> some View {
        content.task(id: camera.preferences) {
            guard (try? await Task.sleep(for: .seconds(0.5))) != nil,
                  let data = try? JSONEncoder().encode(camera.preferences) else { return }
            try? await OpenCameraIntent.updateAppContext(.init(preferences: data))
        }
    }
}
