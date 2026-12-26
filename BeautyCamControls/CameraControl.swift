import AppIntents
import SwiftUI
import WidgetKit

@main
struct BeautyCamControls: WidgetBundle {
    var body: some Widget { CameraControl() }
}

struct CameraControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "BeautyCamera") {
            ControlWidgetButton(action: OpenCameraIntent()) {
                Label("Beauty Camera", systemImage: "wand.and.sparkles")
            }
        }
        .displayName("Beauty Camera")
        .description("Opens the camera with beauty mode.")
    }
}
