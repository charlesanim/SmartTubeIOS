#if os(iOS)
import Foundation
import Observation
import SmartTubeIOSCore

private let downloadLog = CrashlyticsLogger(category: "Download")

// MARK: - VideoDownloadService

/// Downloads videos into the app. `DownloadStore` has the finished ones.
///
/// iOS does the downloading, through `DownloadSession`, so it goes on while the phone is locked or
/// another app is used. All pieces are handed over at once: iOS delays those that are added while the
/// app is in the background. When they have arrived, iOS wakes the app to put them together.
@MainActor
@Observable
public final class VideoDownloadService {

    public enum Phase: Equatable, Sendable {
        case preparing
        /// From 0 to 1.
        case downloading(Double)
        case saving
        case failed(String)
    }

    public struct Item: Identifiable {
        public let video: Video
        public fileprivate(set) var phase: Phase
        fileprivate let job: UUID
        public var id: String { video.id }
    }

    /// For `backgroundTask(.urlSession(…))`, whose action must call `finishInBackground()`.
    public nonisolated static let sessionIdentifier = DownloadSession.identifier

    private static let maximumTries = 6
    private static let maximumRenewals = 4

    /// Those that aren't finished, in the order they were asked for.
    public private(set) var items: [Item] = []
    /// A short message for the person, to show once.
    public var notice: String?
    /// Asks the app to show the downloads in the library, which sets it back.
    public var isShowingList = false
    /// Goes up when the list should be shown. The library resets `isShowingList`, perhaps before others see it.
    private(set) var listRequests = 0
    /// Closes the full-screen player, which would cover the list.
    @ObservationIgnored var leavePlayer: () -> Void = {}

    private let api: InnerTubeAPI
    private let store: DownloadStore
    private let jobStore = DownloadJobStore()
    private let session: DownloadSession
    private let urlSession: URLSession
    private let backgroundTime = BackgroundTime("Download")
    /// The highest quality to download, in lines. H.264 streams end at 1080.
    private let maximumHeight: @MainActor () -> Int

    private var jobs: [UUID: DownloadJob] = [:]
    /// The app's own work on a job, before and after iOS downloads the pieces.
    private var work: [UUID: Task<Void, Never>] = [:]
    /// The pieces that iOS has been asked for, with the bytes that have arrived.
    private var requested: [DownloadPieceID: (task: Int, received: Int64)] = [:]
    private var tries: [DownloadPieceID: Int] = [:]
    /// The bytes in complete pieces.
    private var received: [UUID: Int64] = [:]
    /// The sizes of the parts before their addresses were renewed.
    private var renewedSizes: [UUID: [Int64?]] = [:]
    /// What last went wrong with a request, for the message if the download fails in the end.
    private var troubles: [UUID: String] = [:]
    private let caughtUp: AsyncStream<Void>
    private let caughtUpContinuation: AsyncStream<Void>.Continuation

    init(api: InnerTubeAPI, store: DownloadStore = .shared, maximumHeight: @escaping @MainActor () -> Int) {
        self.api = api
        self.store = store
        self.maximumHeight = maximumHeight
        session = DownloadSession(store: jobStore)
        urlSession = session.makeURLSession()
        (caughtUp, caughtUpContinuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
        for job in jobStore.load() {
            jobs[job.id] = job
            items.append(Item(video: job.video, phase: .preparing, job: job.id))
        }
        Task { [weak self, session] in
            await self?.resume()
            for await event in session.events { self?.handle(event) }
        }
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
        let job = DownloadJob(video: video)
        jobs[job.id] = job
        items.append(Item(video: video, phase: .preparing, job: job.id))
        do {
            // Before the first step, so that the download survives if iOS closes the app.
            try jobStore.save(job)
        } catch {
            return fail(job.id, error)
        }
        notice = String(localized: "Downloading…", bundle: .module)
        advance(job.id)
    }

    public func cancel(_ videoId: String) {
        guard let item = items.first(where: { $0.id == videoId }) else { return }
        items.removeAll { $0.id == videoId }
        discard(item.job)
    }

    /// Shows the downloads in the library, also from the full-screen player.
    func showList() {
        isShowingList = true
        listRequests += 1
        // Not left to the tab view: it doesn't update while the player covers it.
        leavePlayer()
    }

    /// Returns when the downloads that iOS woke the app for are saved.
    public func finishInBackground() async {
        for await _ in caughtUp { break }
        while let task = work.values.first { await task.value }
    }

    // MARK: - Steps

    /// Picks up the downloads from the last time the app ran.
    private func resume() async {
        for task in await urlSession.allTasks {
            guard let piece = task.piece, jobs[piece.job] != nil else {
                task.cancel()
                continue
            }
            requested[piece] = (task.taskIdentifier, task.countOfBytesReceived)
        }
        for id in jobs.keys { advance(id) }
    }

    /// Does what comes next for a job.
    private func advance(_ id: UUID, after delay: TimeInterval = 0) {
        guard let job = jobs[id], work[id] == nil else { return }
        guard !job.parts.isEmpty else {
            setPhase(.preparing, of: id)
            return start(id) { try await $0.prepare(id) }
        }
        let missing = jobStore.missingPieces(of: job)
        guard !missing.isEmpty else {
            setPhase(.saving, of: id)
            return start(id) { try await $0.finish(id) }
        }
        let missingSize = missing.reduce(0) { $0 + Int64($1.range?.count ?? 0) }
        received[id] = job.totalSize.map { $0 - missingSize } ?? 0
        for piece in missing { request(piece, of: job, after: delay) }
        updateProgress(of: job)
    }

    private func start(_ id: UUID, _ step: @escaping @MainActor (VideoDownloadService) async throws -> Void) {
        backgroundTime.begin()
        work[id] = Task {
            do {
                try await step(self)
                work[id] = nil
                advance(id)
            } catch {
                work[id] = nil
                if !Task.isCancelled { fail(id, error) }
            }
            if work.isEmpty { backgroundTime.end() }
        }
    }

    private func request(_ piece: DownloadJob.Piece, of job: DownloadJob, after delay: TimeInterval) {
        let id = DownloadPieceID(piece, of: job)
        guard requested[id] == nil else { return }
        var request = URLRequest(url: job.parts[piece.part].url)
        // YouTube ties a stream to the client that asked for it.
        request.setValue(clients[job.client].userAgent, forHTTPHeaderField: "User-Agent")
        if let range = piece.range {
            request.setValue("bytes=\(range.lowerBound)-\(range.upperBound - 1)", forHTTPHeaderField: "Range")
        }
        let task = urlSession.downloadTask(with: request)
        requested[id] = (task.taskIdentifier, 0)
        task.taskDescription = id.description
        if delay > 0 { task.earliestBeginDate = Date(timeIntervalSinceNow: delay) }
        task.resume()
    }

    private func handle(_ event: DownloadSession.Event) {
        switch event {
        case .progress(let piece, let bytes, let expected):
            guard requested[piece] != nil, let job = jobs[piece.job] else { return }
            requested[piece]?.received = bytes
            updateProgress(of: job, expected: expected)
        case .arrived(let piece, let file):
            // Also welcome from a request that was already given up for lost.
            guard isCurrent(piece), work[piece.job] == nil else {
                try? FileManager.default.removeItem(at: file)
                return
            }
            accept(file, as: piece)
        case .notStored(let piece, let error):
            // Most likely the phone is full. Trying again would only download it for nothing.
            if isCurrent(piece) { fail(piece.job, error) }
        case .refused(let piece, let task, let status):
            guard let job = job(waitingFor: piece, from: task) else { return }
            downloadLog.notice("[download] status \(status) for \(job.video.id)")
            troubles[job.id] = "HTTP \(status)"
            if status == 429 || status >= 500 { retry(piece, after: 5) } else { renew(job) }
        case .failed(let piece, let task, let error):
            guard job(waitingFor: piece, from: task) != nil else { return }
            downloadLog.notice("[download] piece failed: \(error.localizedDescription)")
            troubles[piece.job] = error.localizedDescription
            retry(piece, after: 2)
        case .caughtUp:
            caughtUpContinuation.yield()
        }
    }

    private func isCurrent(_ piece: DownloadPieceID) -> Bool {
        jobs[piece.job].map { $0.client == piece.client && $0.attempt == piece.attempt } ?? false
    }

    /// Nil for a late answer to a request that no longer matters.
    private func job(waitingFor piece: DownloadPieceID, from task: Int) -> DownloadJob? {
        guard isCurrent(piece), requested[piece]?.task == task else { return nil }
        requested[piece] = nil
        return jobs[piece.job]
    }

    private func accept(_ file: URL, as piece: DownloadPieceID) {
        guard let job = jobs[piece.job] else { return }
        do {
            try jobStore.accept(file, as: piece)
        } catch {
            return fail(job.id, error)
        }
        requested[piece] = nil
        // Cut short, if it is still missing.
        let isMissing = jobStore.missingPieces(of: job).contains { DownloadPieceID($0, of: job) == piece }
        if isMissing { retry(piece, after: 2) } else { advance(job.id) }
    }

    /// Goes on with the job, which requests `piece` again.
    private func retry(_ piece: DownloadPieceID, after delay: TimeInterval) {
        let count = tries[piece, default: 0] + 1
        guard count < Self.maximumTries else { return fail(piece.job, DownloadError.interrupted) }
        tries[piece] = count
        advance(piece.job, after: delay * Double(count))
    }

    /// Gets new addresses, because YouTube refuses the current ones. They expire after some hours.
    private func renew(_ job: DownloadJob) {
        var job = job
        stopRequests(of: job.id)
        let hasPieces = jobStore.missingPieces(of: job).count < job.pieces.count
        if !hasPieces || job.attempt >= Self.maximumRenewals {
            // This client's streams don't work at all.
            jobStore.removePieces(of: job)
            job.client += 1
        }
        job.attempt += 1
        renewedSizes[job.id] = job.parts.map(\.size)
        job.parts = []
        jobs[job.id] = job
        advance(job.id)
    }

    private func prepare(_ id: UUID) async throws {
        guard var job = jobs[id] else { return }
        var firstError: (any Error)?
        while job.client < clients.count {
            do {
                let info = try await clients[job.client].info(job.video.id)
                try Task.checkCancellation()
                guard !info.isLiveNow else { throw DownloadError.live }
                guard let source = info.downloadSource(maxHeight: maximumHeight()) else {
                    throw DownloadError.noStream
                }
                job.parts = source.parts
                job.details = info.video
                // Pieces of another version of the video don't fit.
                if let sizes = renewedSizes.removeValue(forKey: id), sizes != job.parts.map(\.size) {
                    jobStore.removePieces(of: job)
                }
                try jobStore.save(job)
                jobs[id] = job
                return
            } catch {
                try Task.checkCancellation()
                // Another client can't help with these, and the next one has lower quality.
                if error is URLError { throw error }
                if case DownloadError.live = error { throw error }
                downloadLog.notice("[download] a client failed for \(job.video.id): \(String(describing: error))")
                firstError = firstError ?? error
                job.client += 1
            }
        }
        throw firstError ?? DownloadError.refused
    }

    private func finish(_ id: UUID) async throws {
        guard let job = jobs[id] else { return }
        let file = try await Self.assemble(job, in: jobStore)
        try Task.checkCancellation()
        try keep(file, of: job.video, details: job.details ?? job.video)
        items.removeAll { $0.job == id }
        discard(id)
        notice = String(localized: "Downloaded. Find it in Library → Downloads.", bundle: .module)
        downloadLog.notice("[download] finished \(job.video.id)")
    }

    private nonisolated static func assemble(_ job: DownloadJob, in store: DownloadJobStore) async throws -> URL {
        let files = try store.joinPieces(of: job)
        let result = store.folder(of: job.id).appendingPathComponent("result.mp4")
        try await MP4Muxer.mux(video: files[0], audio: files[files.count - 1], to: result)
        return result
    }

    private func keep(_ file: URL, of video: Video, details: Video) throws {
        let thumbnailURL = details.thumbnailURL ?? video.thumbnailURL
        try store.prepareDirectory()
        let destination = store.destinationURL(for: video.id)
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: file, to: destination)
        do {
            try store.add(
                DownloadedVideo(
                    videoId: video.id, title: details.title.isEmpty ? video.title : details.title,
                    channelTitle: details.channelTitle.isEmpty ? video.channelTitle : details.channelTitle,
                    thumbnailURL: thumbnailURL, duration: details.duration ?? video.duration ?? 0,
                    fileURL: destination, downloadedAt: Date()))
        } catch {
            // Nothing would list the file, or ever delete it.
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
        // Afterwards, because the video is worth keeping without it.
        if let thumbnailURL { Task { await saveThumbnail(thumbnailURL, of: video.id) } }
    }

    private func saveThumbnail(_ url: URL, of videoId: String) async {
        let request = URLRequest(url: url, timeoutInterval: 15)
        guard let data = try? await URLSession.shared.data(for: request).0, store.contains(videoId) else { return }
        try? data.write(to: store.thumbnailFileURL(for: videoId))
    }

    // MARK: - State

    private func updateProgress(of job: DownloadJob, expected: Int64 = 0) {
        let arriving = requested.reduce(0) { $0 + ($1.key.job == job.id ? $1.value.received : 0) }
        // `expected` is the size of one file, so it says nothing about a job with two.
        let total = job.totalSize ?? (job.parts.count == 1 ? expected : 0)
        guard total > 0 else { return setPhase(.downloading(0), of: job.id) }
        let done = Double((received[job.id] ?? 0) + arriving) / Double(total)
        // In whole percents, so that views don't update for every packet.
        setPhase(.downloading(min((done * 100).rounded(.down) / 100, 1)), of: job.id)
    }

    private func setPhase(_ phase: Phase, of id: UUID) {
        guard let index = items.firstIndex(where: { $0.job == id }), items[index].phase != phase else { return }
        items[index].phase = phase
    }

    private func fail(_ id: UUID, _ error: any Error) {
        downloadLog.error("[download] failed \(jobs[id]?.video.id ?? ""): \(String(describing: error))")
        var message = Self.message(for: error)
        if error is DownloadError, let trouble = troubles[id] { message += " (\(trouble))" }
        discard(id)
        setPhase(.failed(message), of: id)
        notice = String(localized: "Download Failed", bundle: .module)
    }

    /// Ends a job and deletes its files.
    private func discard(_ id: UUID) {
        jobs[id] = nil
        received[id] = nil
        renewedSizes[id] = nil
        troubles[id] = nil
        tries = tries.filter { $0.key.job != id }
        work[id]?.cancel()
        stopRequests(of: id)
        jobStore.remove(id)
    }

    private func stopRequests(of id: UUID) {
        requested = requested.filter { $0.key.job != id }
        let attempt = jobs[id]?.attempt ?? .max
        Task { [urlSession] in
            // Not those of a later attempt, which may have started by now.
            for task in await urlSession.allTasks {
                if let piece = task.piece, piece.job == id, piece.attempt <= attempt { task.cancel() }
            }
        }
    }

    // MARK: - Clients

    /// Clients whose streams can be downloaded without a token. visionOS has every quality; Android only
    /// one file, with picture and sound in 360p.
    private var clients: [(userAgent: String, info: (String) async throws -> PlayerInfo)] {
        [
            (InnerTubeClients.VisionOS.userAgent, { [api] in try await api.fetchPlayerInfoVisionOS(videoId: $0) }),
            (InnerTubeClients.Android.userAgent, { [api] in try await api.fetchPlayerInfoAndroid(videoId: $0) }),
        ]
    }

    // MARK: - Errors

    private enum DownloadError: Error { case live, noStream, refused, interrupted }

    private static func message(for error: any Error) -> String {
        switch error {
        case DownloadError.live:
            String(localized: "Live videos can't be downloaded.", bundle: .module)
        case DownloadError.noStream, DownloadError.refused:
            String(localized: "YouTube doesn't offer this video for download.", bundle: .module)
        case DownloadError.interrupted:
            String(localized: "The download kept failing. Try again later.", bundle: .module)
        case is MP4Muxer.Failure:
            String(localized: "The downloaded files couldn't be put together.", bundle: .module)
        default:
            error.localizedDescription
        }
    }
}
#endif
