import CoreLocation
import Photos

enum CameraError: LocalizedError {
    case notReady, noData, photosDenied, recordingFailed

    var errorDescription: String? {
        switch self {
        case .notReady: String(localized: "The camera wasn't ready. Try again.")
        case .noData: String(localized: "The photo couldn't be captured. Try again.")
        case .photosDenied: String(localized: "Not saved. Allow adding photos in Settings > Apps > \(AppInfo.name) > Photos.")
        case .recordingFailed: String(localized: "The video couldn't be recorded. Try again.")
        }
    }
}

struct CapturedPhoto {
    var data: Data?
    var raw: Data?
    var liveMovie: URL?
    /// A quick version that Photos finishes later. iOS makes 24 MP photos only this way.
    var isProxy = false
    /// Its blur, which Photos can remove.
    var portrait: PortraitEdit?
}

enum MediaSaver {
    static func save(_ photo: CapturedPhoto, location: CLLocation?) async throws {
        do {
            try await write { fill($0, with: photo, location: location) }
        } catch {
            // Photos may refuse the edit. The photo matters more, and its blur can still be turned on there.
            guard photo.portrait != nil else { throw error }
            var plain = photo
            plain.portrait = nil
            try await write { [plain] in fill($0, with: plain, location: location) }
        }
        photo.liveMovie.map { try? FileManager.default.removeItem(at: $0) }
    }

    private static func fill(_ request: PHAssetCreationRequest, with photo: CapturedPhoto, location: CLLocation?) {
        request.location = location
        if let data = photo.data { request.addResource(with: photo.isProxy ? .photoProxy : .photo, data: data, options: nil) }
        if let raw = photo.raw { request.addResource(with: photo.data == nil ? .photo : .alternatePhoto, data: raw, options: nil) }
        if photo.data != nil, let movie = photo.liveMovie {
            request.addResource(with: .pairedVideo, fileURL: movie, options: nil)
        }
        if let portrait = photo.portrait, let asset = request.placeholderForCreatedAsset {
            let edit = PHContentEditingOutput(placeholderForCreatedAsset: asset)
            edit.adjustmentData = PHAdjustmentData(formatIdentifier: PortraitEdit.format, formatVersion: PortraitEdit.version, data: portrait.settings)
            if let url = try? edit.renderedContentURL(for: portrait.isJPEG ? .jpeg : .heic), (try? portrait.picture.write(to: url)) != nil { request.contentEditingOutput = edit }
        }
    }

    /// The file is kept if saving fails, so it can be tried again.
    static func save(videoAt url: URL, location: CLLocation?) async throws {
        try await write { request in
            request.location = location
            let options = PHAssetResourceCreationOptions()
            options.shouldMoveFile = true
            request.addResource(with: .video, fileURL: url, options: options)
        }
    }

    private static func write(_ fill: @escaping (PHAssetCreationRequest) -> Void) async throws {
        let access = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard access == .authorized || access == .limited else { throw CameraError.photosDenied }
        try await PHPhotoLibrary.shared().performChanges { fill(PHAssetCreationRequest.forAsset()) }
    }
}
