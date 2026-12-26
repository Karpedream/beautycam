import Foundation

/// Asks iOS for time to finish saving if the user leaves. Works in the app and in extensions.
final class BackgroundWork: Sendable {
    private let finished = DispatchSemaphore(value: 0)

    init(_ reason: String) {
        let finished = finished
        ProcessInfo.processInfo.performExpiringActivity(withReason: reason) { expired in
            if !expired { finished.wait() }
        }
    }

    func end() { finished.signal() }
    deinit { finished.signal() }
}
