import Foundation

enum AppInfo {
    /// The name shown on the Home Screen and in the Settings app.
    static let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "BeautyCam"
}
