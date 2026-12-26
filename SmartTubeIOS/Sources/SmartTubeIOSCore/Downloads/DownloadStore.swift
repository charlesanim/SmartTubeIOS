import Foundation
import Observation

// MARK: - DownloadedVideo

/// A record representing a video that has been downloaded to the device's local storage.
/// Persisted in `Documents/SmartTubeDownloads/manifest.json`.
public struct DownloadedVideo: Codable, Sendable, Identifiable {
    public var id: String { videoId }
    public let videoId: String
    public let title: String
    public let channelTitle: String
    public let thumbnailURL: URL?
    public let duration: Double
    public let fileURL: URL
    public let downloadedAt: Date

    public init(
        videoId: String,
        title: String,
        channelTitle: String,
        thumbnailURL: URL?,
        duration: Double,
        fileURL: URL,
        downloadedAt: Date
    ) {
        self.videoId = videoId
        self.title = title
        self.channelTitle = channelTitle
        self.thumbnailURL = thumbnailURL
        self.duration = duration
        self.fileURL = fileURL
        self.downloadedAt = downloadedAt
    }

    /// Synthesises a `Video` value with `localFileURL` set to `fileURL`,
    /// suitable for handing to `PlaybackViewModel.load(video:)`.
    public var video: Video {
        var v = Video(
            id: videoId,
            title: title,
            channelTitle: channelTitle,
            thumbnailURL: thumbnailURL,
            duration: duration
        )
        v.localFileURL = fileURL
        return v
    }
}

// MARK: - DownloadStore

/// Persistent in-app registry of downloaded videos.
///
/// Downloaded MP4s are stored under `Documents/SmartTubeDownloads/<videoId>.mp4`.
/// A JSON manifest (`manifest.json` in the same directory) records metadata for
/// each download so the `DownloadsView` can display title, thumbnail, and duration
/// without opening each MP4.
///
/// `VideoDownloadService` calls `add(_:)` after a successful save.
/// `DownloadsView` calls `remove(videoId:)` when the user swipes to delete.
/// `PlaybackViewModel+Downloads` reads `Video.localFileURL` (populated by
/// `DownloadedVideo.video`) to skip the network fetch entirely.
@Observable
@MainActor
public final class DownloadStore {
    public static let shared = DownloadStore()

    public private(set) var entries: [DownloadedVideo] = []

    private let downloadsDirectory: URL

    private var manifestURL: URL {
        downloadsDirectory.appendingPathComponent("manifest.json")
    }

    private convenience init() {
        self.init(
            directory: FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("SmartTubeDownloads"))
    }

    init(directory: URL) {
        downloadsDirectory = directory
        loadManifest()
    }

    // MARK: - Public API

    /// The on-disk destination for a downloaded video.
    /// Percent-encodes the `videoId` to guarantee a 1-to-1 mapping between any
    /// video ID and its filename — avoids the theoretical collision that could
    /// occur when two IDs differ only in special characters stripped by a
    /// character-filter approach. For standard YouTube 11-char IDs
    /// (`[A-Za-z0-9_-]`) the result is identical to the raw ID.
    public func destinationURL(for videoId: String) -> URL {
        let encoded = videoId.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? videoId
        return downloadsDirectory.appendingPathComponent("\(encoded).mp4")
    }

    public func contains(_ videoId: String) -> Bool { entries.contains { $0.videoId == videoId } }

    /// Creates the folder for the files. They can be large and downloaded again, so backups skip them.
    public func prepareDirectory() throws {
        try FileManager.default.createDirectory(at: downloadsDirectory, withIntermediateDirectories: true)
        var directory = downloadsDirectory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
    }

    /// Where the picture for a download is kept, so that it shows without a connection.
    public func thumbnailFileURL(for videoId: String) -> URL {
        destinationURL(for: videoId).deletingPathExtension().appendingPathExtension("jpg")
    }

    /// Adds or replaces a download record and persists the manifest.
    public func add(_ entry: DownloadedVideo) throws {
        let updated = entries.filter { $0.videoId != entry.videoId } + [entry]
        try save(updated)
        entries = updated
    }

    /// Deletes the MP4 file and removes the record from the manifest.
    public func remove(videoId: String) {
        if let entry = entries.first(where: { $0.videoId == videoId }) {
            try? FileManager.default.removeItem(at: entry.fileURL)
            try? FileManager.default.removeItem(at: thumbnailFileURL(for: videoId))
        }
        entries.removeAll { $0.videoId == videoId }
        // If it fails, the next start leaves out the entry, since its file is gone.
        try? save(entries)
    }

    // MARK: - Persistence

    private func loadManifest() {
        guard let data = try? Data(contentsOf: manifestURL),
            let decoded = try? JSONDecoder().decode([DownloadedVideo].self, from: data)
        else {
            return
        }
        // iOS moves the app's folder when the app is updated or installed again, so the stored paths go stale.
        entries = decoded.compactMap { entry in
            let fileURL = destinationURL(for: entry.videoId)
            guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
            return DownloadedVideo(
                videoId: entry.videoId, title: entry.title, channelTitle: entry.channelTitle,
                thumbnailURL: entry.thumbnailURL, duration: entry.duration, fileURL: fileURL,
                downloadedAt: entry.downloadedAt)
        }
    }

    private func save(_ entries: [DownloadedVideo]) throws {
        try FileManager.default.createDirectory(at: downloadsDirectory, withIntermediateDirectories: true)
        try JSONEncoder().encode(entries).write(to: manifestURL, options: .atomic)
    }
}
