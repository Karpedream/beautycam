import ExtensionKit
import LockedCameraCapture
import SwiftUI

@main
struct CaptureExtension: LockedCameraCaptureExtension {
    var body: some LockedCameraCaptureExtensionScene {
        LockedCameraCaptureUIScene { session in LockedCamera(session: session) }
    }
}

/// The same camera while the phone is locked. Anything outside the camera asks to unlock first.
private struct LockedCamera: View {
    let session: LockedCameraCaptureSession
    @State private var camera: CameraModel?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let camera {
                CameraScreen(camera: camera, openPhotos: { openApp("photos") }, openSettings: { openApp("settings") })
                    .onAppear { camera.start() }
                    .onDisappear { camera.stop() }
            }
        }
        .preferredColorScheme(.dark)
        .task {
            guard camera == nil else { return }
            let saved = try? await OpenCameraIntent.appContext
            let preferences = saved.flatMap { try? JSONDecoder().decode(Preferences.self, from: $0.preferences) }
            camera = CameraModel(preferences: preferences ?? Preferences(), savesPreferences: false)
        }
    }

    private func openApp(_ destination: String) {
        let activity = NSUserActivity(activityType: NSUserActivityTypeLockedCameraCapture)
        activity.userInfo = ["destination": destination]
        Task { try? await session.openApplication(for: activity) }
    }
}
