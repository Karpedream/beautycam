import AVKit
import Observation
import Photos
import SwiftUI

/// The newest photos and videos in the library.
enum Shots {
    /// Enough to look back over a day; Photos has the rest.
    private static let limit = 200

    static func requestAccess() async -> Bool {
        let access = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        return access == .authorized || access == .limited
    }

    static var hasAny: Bool { fetch(limit: 1).count > 0 }

    /// Newest first.
    static func fetch(limit: Int = limit) -> PHFetchResult<PHAsset> {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.predicate = NSPredicate(format: "mediaType IN %@", [PHAssetMediaType.image.rawValue, PHAssetMediaType.video.rawValue])
        options.fetchLimit = limit
        return PHAsset.fetchAssets(with: options)
    }

    /// Only if access was already given, so opening the camera never asks.
    static func newestThumbnail() async -> UIImage? {
        let access = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard access == .authorized || access == .limited, let asset = fetch(limit: 1).firstObject else { return nil }
        let options = PHImageRequestOptions()
        options.deliveryMode = .fastFormat
        return await withCheckedContinuation { continuation in
            PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 240, height: 240), contentMode: .aspectFill,
                                                  options: options) { image, _ in continuation.resume(returning: image) }
        }
    }
}

/// Opens on the last photo or video. Swipe for earlier ones.
struct LastShotViewer: View {
    let openPhotos: () -> Void
    @State private var library = LibraryWatcher()
    @State private var selected: String?
    @Environment(\.dismiss) private var dismiss

    private var asset: PHAsset? { library.assets.first { $0.localIdentifier == selected } ?? library.assets.last }

    var body: some View {
        NavigationStack {
            ZStack {
                // Made once the photos are known, so it opens on the newest.
                if !library.assets.isEmpty { pages }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.black)
            .ignoresSafeArea()
            .navigationTitle(asset?.creationDate?.formatted(date: .abbreviated, time: .shortened) ?? "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Back to camera", systemImage: "chevron.left") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) { Button("All Photos", action: openPhotos) }
                ToolbarItemGroup(placement: .bottomBar) {
                    if let asset {
                        ShareLink(item: SharedShot(asset: asset), preview: SharePreview(asset.mediaType == .video ? "Video" : "Photo"))
                        Spacer()
                        Button("Delete", systemImage: "trash") { delete(asset) }
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            library.start()
            selected = library.assets.last?.localIdentifier
        }
        .onChange(of: library.assets) { old, new in
            // After deleting, stay near the same place.
            guard !new.contains(where: { $0.localIdentifier == selected }) else { return }
            let index = old.firstIndex { $0.localIdentifier == selected } ?? new.count
            selected = new.isEmpty ? nil : new[min(index, new.count - 1)].localIdentifier
            if new.isEmpty { dismiss() }
        }
    }

    private var pages: some View {
        TabView(selection: $selected) {
            ForEach(library.assets, id: \.localIdentifier) { asset in
                ShotPage(asset: asset, isCurrent: asset.localIdentifier == self.asset?.localIdentifier)
                    .tag(Optional(asset.localIdentifier))
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
    }

    /// iOS asks for confirmation itself.
    private func delete(_ asset: PHAsset) {
        PHPhotoLibrary.shared().performChanges { PHAssetChangeRequest.deleteAssets([asset] as NSArray) }
    }
}

/// Keeps the list current while photos are still being saved. Oldest first, so the newest is at the right.
@MainActor
@Observable
private final class LibraryWatcher: NSObject, PHPhotoLibraryChangeObserver {
    private(set) var assets: [PHAsset] = []
    @ObservationIgnored private var result: PHFetchResult<PHAsset>?

    func start() {
        guard result == nil else { return }
        load()
        PHPhotoLibrary.shared().register(self)
    }

    deinit { PHPhotoLibrary.shared().unregisterChangeObserver(self) }

    nonisolated func photoLibraryDidChange(_ change: PHChange) {
        Task { @MainActor in
            guard let result, change.changeDetails(for: result) != nil else { return }
            load()
        }
    }

    private func load() {
        let latest = Shots.fetch()
        result = latest
        assets = latest.objects(at: IndexSet(integersIn: 0..<latest.count)).reversed()
    }
}

private struct ShotPage: View {
    let asset: PHAsset
    let isCurrent: Bool
    @State private var image: UIImage?
    @State private var player: AVPlayer?
    @State private var request: PHImageRequestID?
    /// The longer side of the page, in points.
    @State private var side: CGFloat = 0
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        ZStack {
            if let player {
                VideoPlayer(player: player).padding(.vertical, 100)
            } else if let image {
                ZoomableImage(image: image)
                if asset.mediaType == .video {
                    Button(action: play) {
                        Image(systemName: "play.fill").font(.system(size: 30)).foregroundStyle(.white)
                            .frame(width: 76, height: 76).background(.black.opacity(0.5), in: Circle())
                    }
                    .accessibilityLabel("Play")
                }
            } else {
                ProgressView().tint(.white)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: CGFloat.self) { max($0.size.width, $0.size.height) } action: {
            side = $0
            load()
        }
        .onAppear { if request == nil { load() } }
        .onDisappear {
            cancel()
            image = nil
            stop()
        }
        .onChange(of: isCurrent) { _, isCurrent in if !isCurrent { stop() } }
        .onChange(of: asset) { load() }
    }

    private func cancel() {
        request.map(PHImageManager.default().cancelImageRequest)
        request = nil
    }

    private func load() {
        guard side > 0 else { return }
        cancel()
        let options = PHImageRequestOptions()
        options.isNetworkAccessAllowed = true
        // A small version arrives first, then a sharp one with room to zoom in.
        options.deliveryMode = .opportunistic
        let long = side * displayScale * 1.5
        request = PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: long, height: long), contentMode: .aspectFit,
                                                        options: options) { result, _ in if let result { image = result } }
    }

    private func play() {
        let options = PHVideoRequestOptions()
        options.isNetworkAccessAllowed = true
        PHImageManager.default().requestPlayerItem(forVideo: asset, options: options) { item, _ in
            Task { @MainActor in
                guard let item, isCurrent else { return }
                player = AVPlayer(playerItem: item)
                player?.play()
            }
        }
    }

    private func stop() {
        player?.pause()
        player = nil
    }
}

/// Pinch or double-tap to zoom, as in Photos.
private struct ZoomableImage: UIViewRepresentable {
    let image: UIImage

    func makeUIView(context: Context) -> ZoomView { ZoomView() }
    func updateUIView(_ view: ZoomView, context: Context) { view.picture.image = image }

    final class ZoomView: UIScrollView, UIScrollViewDelegate {
        let picture = UIImageView()

        init() {
            super.init(frame: .zero)
            delegate = self
            maximumZoomScale = 5
            showsVerticalScrollIndicator = false
            showsHorizontalScrollIndicator = false
            contentInsetAdjustmentBehavior = .never
            picture.contentMode = .scaleAspectFit
            addSubview(picture)
            let tap = UITapGestureRecognizer(target: self, action: #selector(toggleZoom))
            tap.numberOfTapsRequired = 2
            addGestureRecognizer(tap)
        }

        required init?(coder: NSCoder) { nil }

        override func layoutSubviews() {
            super.layoutSubviews()
            guard zoomScale == 1, picture.frame.size != bounds.size else { return }
            picture.frame = CGRect(origin: .zero, size: bounds.size)
            contentSize = bounds.size
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { picture }

        @objc private func toggleZoom(_ tap: UITapGestureRecognizer) {
            if zoomScale > 1 { setZoomScale(1, animated: true); return }
            let point = tap.location(in: picture), size = CGSize(width: bounds.width / 2.5, height: bounds.height / 2.5)
            zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height), animated: true)
        }
    }
}

/// The file as it looks in Photos, read only when something is shared.
private struct SharedShot: Transferable {
    let asset: PHAsset

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .image) { try await $0.file() }.exportingCondition { $0.asset.mediaType == .image }
        FileRepresentation(exportedContentType: .movie) { try await $0.file() }.exportingCondition { $0.asset.mediaType == .video }
    }

    private func file() async throws -> SentTransferredFile {
        let resources = PHAssetResource.assetResources(for: asset)
        let wanted: [PHAssetResourceType] = asset.mediaType == .video ? [.fullSizeVideo, .video] : [.fullSizePhoto, .photo]
        guard let resource = wanted.lazy.compactMap({ type in resources.first { $0.type == type } }).first else { throw CameraError.noData }
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appending(path: resource.originalFilename)
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true
        try await PHAssetResourceManager.default().writeData(for: resource, toFile: url, options: options)
        return SentTransferredFile(url)
    }
}
