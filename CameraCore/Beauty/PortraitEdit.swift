import Foundation

/// A Portrait photo's blur, saved as an edit over the sharp photo. Photos shows the blurred picture, and Revert brings back the sharp one,
/// whose blur can still be changed. iOS keeps the edit that turns on Portrait in Photos' own editor for Apple's apps.
struct PortraitEdit {
    static let format = "com.generickle.beautycam.portrait", version = "1"

    /// The blurred picture.
    let picture: Data
    let isJPEG: Bool
    let aperture: Double

    /// Describes the edit, as Photos requires.
    var settings: Data { Data(#"{"aperture":\#(String(format: "%.2f", aperture))}"#.utf8) }
}
