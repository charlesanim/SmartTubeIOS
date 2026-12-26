#if os(iOS)
import Foundation
import Observation
import SmartTubeIOSCore

private let downloadLog = CrashlyticsLogger(category: "Download")

// MARK: - VideoDownloadService

/// Downloads videos into the app, one after the other. `DownloadStore` has the finished ones.
///
/// iOS suspends the app soon after it leaves the screen, unless a video keeps playing. A download
/// then waits, and goes on where it was when the app comes back.
@MainActor
@Observable
public final class VideoDownloadService {

    public enum Phase: Equatable, Sendable {
        case waiting
        case preparing
        /// From 0 to 1.
        case downloading(Double)
        case saving
        case failed(String)
    }

    public struct Item: Identifiable {
        public let video: Video
        public fileprivate(set) var phase: Phase
        /// Tells this download from an earlier, cancelled one of the same video.
        fileprivate let token = UUID()
        public var id: String { video.id }
    }

    /// Those that aren't finished, in the order they were asked for.
    public private(set) var items: [Item] = []
    /// A short message for the person, to show once.
    public var notice: String?

    private let api: InnerTubeAPI
    private let store: DownloadStore
    private let downloader = RangedDownloader()
    private let backgroundTime = BackgroundTime("Download")
    /// The highest quality to download, in lines. H.264 streams end at 1080.
    private let maximumHeight: @MainActor () -> Int
    private var running: (token: UUID, task: Task<Void, Never>)?

    init(api: InnerTubeAPI, store: DownloadStore = .shared, maximumHeight: @escaping @MainActor () -> Int) {
        self.api = api
        self.store = store
        self.maximumHeight = maximumHeight
    }

    // MARK: - Public

    public func phase(of videoId: String) -> Phase? { items.first { $0.id == videoId }?.phase }

    /// Also tries a failed download again.
    public func download(_ video: Video) {
        if let phase = phase(of: video.id) {
            guard case .failed = phase else { return }
            items.removeAll { $0.id == video.id }
        }
        guard !store.contains(video.id) else { return }
        items.append(Item(video: video, phase: .waiting))
        notice = String(localized: "Downloading…", bundle: .module)
        startNext()
    }

    public func cancel(_ videoId: String) {
        guard let item = items.first(where: { $0.id == videoId }) else { return }
        items.removeAll { $0.id == videoId }
        guard running?.token == item.token else { return }
        running?.task.cancel()
        running = nil
        startNext()
    }

    // MARK: - Queue

    private func startNext() {
        guard running == nil else { return }
        guard let item = items.first(where: { $0.phase == .waiting }) else {
            backgroundTime.end()
            return
        }
        backgroundTime.begin()
        let task = Task { [weak self] in
            guard let self else { return }
            await run(item)
            // A cancelled download has been replaced already.
            guard running?.token == item.token else { return }
            running = nil
            startNext()
        }
        running = (item.token, task)
    }

    private func setPhase(_ phase: Phase, for token: UUID) {
        guard let index = items.firstIndex(where: { $0.token == token }) else { return }
        items[index].phase = phase
    }

    private func run(_ item: Item) async {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Download-\(item.token.uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            setPhase(.preparing, for: item.token)
            let (file, details) = try await fetch(item, into: folder)
            try Task.checkCancellation()
            try await keep(file, of: item.video, details: details)
            items.removeAll { $0.token == item.token }
            notice = String(localized: "Downloaded", bundle: .module)
            downloadLog.notice("[download] finished \(item.id)")
        } catch {
            guard !Task.isCancelled else { return }
            downloadLog.error("[download] failed \(item.id): \(String(describing: error))")
            setPhase(.failed(Self.message(for: error)), for: item.token)
            notice = String(localized: "Download Failed", bundle: .module)
        }
    }

    // MARK: - Steps

    /// Clients whose streams can be downloaded without a token. visionOS has every quality; Android only
    /// one file, with picture and sound in 360p.
    private var clients: [(userAgent: String, info: (String) async throws -> PlayerInfo)] {
        [
            (InnerTubeClients.VisionOS.userAgent, { [api] in try await api.fetchPlayerInfoVisionOS(videoId: $0) }),
            (InnerTubeClients.Android.userAgent, { [api] in try await api.fetchPlayerInfoAndroid(videoId: $0) }),
        ]
    }

    private func fetch(_ item: Item, into folder: URL) async throws -> (file: URL, details: Video) {
        var firstError: (any Error)?
        for client in clients {
            do {
                let info = try await client.info(item.id)
                guard !info.isLiveNow else { throw DownloadError.live }
                guard let source = info.downloadSource(maxHeight: maximumHeight()) else {
                    throw DownloadError.noStream
                }
                return (try await fetch(source, userAgent: client.userAgent, for: item, into: folder), info.video)
            } catch {
                try Task.checkCancellation()
                // Another client can't help with these, and the next one has lower quality.
                if error is URLError { throw error }
                if case DownloadError.live = error { throw error }
                downloadLog.notice("[download] a client failed for \(item.id): \(String(describing: error))")
                firstError = firstError ?? error
            }
        }
        throw firstError ?? DownloadError.noStream
    }

    private func fetch(
        _ source: DownloadSource, userAgent: String, for item: Item, into folder: URL
    ) async throws -> URL {
        let token = item.token
        // The sound is much the smaller part.
        let videoShare = source.audioURL == nil ? 1 : 0.95
        setPhase(.downloading(0), for: token)
        let video = folder.appendingPathComponent("video.mp4")
        try await downloader.download(source.videoURL, userAgent: userAgent, to: video) { [weak self] done in
            await self?.setPhase(.downloading(done * videoShare), for: token)
        }
        var audio = video
        if let audioURL = source.audioURL {
            audio = folder.appendingPathComponent("audio.mp4")
            try await downloader.download(audioURL, userAgent: userAgent, to: audio) { [weak self] done in
                await self?.setPhase(.downloading(videoShare + done * (1 - videoShare)), for: token)
            }
        }
        setPhase(.saving, for: token)
        let result = folder.appendingPathComponent("result.mp4")
        try await MP4Muxer.mux(video: video, audio: audio, to: result)
        return result
    }

    private func keep(_ file: URL, of video: Video, details: Video) async throws {
        let thumbnailURL = details.thumbnailURL ?? video.thumbnailURL
        var thumbnail: Data?
        if let thumbnailURL {
            // Nice to have: the video is worth keeping without it.
            thumbnail = try? await URLSession.shared.data(from: thumbnailURL).0
        }
        try Task.checkCancellation()
        try store.prepareDirectory()
        let destination = store.destinationURL(for: video.id)
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: file, to: destination)
        try? thumbnail?.write(to: store.thumbnailFileURL(for: video.id))
        store.add(
            DownloadedVideo(
                videoId: video.id, title: details.title.isEmpty ? video.title : details.title,
                channelTitle: details.channelTitle.isEmpty ? video.channelTitle : details.channelTitle,
                thumbnailURL: thumbnailURL, duration: details.duration ?? video.duration ?? 0,
                fileURL: destination, downloadedAt: Date()))
    }

    // MARK: - Errors

    private enum DownloadError: Error { case live, noStream }

    private static func message(for error: any Error) -> String {
        switch error {
        case DownloadError.live:
            String(localized: "Live videos can't be downloaded.", bundle: .module)
        case DownloadError.noStream, is RangedDownloader.Failure:
            String(localized: "YouTube doesn't offer this video for download.", bundle: .module)
        default:
            error.localizedDescription
        }
    }
}
#endif
