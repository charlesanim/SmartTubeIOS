import Foundation
import SmartTubeIOSCore

// MARK: - CastWatchRecorder

/// Keeps the watch history and resume positions of videos cast through this phone, like the
/// players on the phone do for theirs.
@MainActor
final class CastWatchRecorder: RemoteWatchRecorder {

    /// One showing of a video.
    private struct Recording {
        let videoId: String
        let load: Int
        let tracker: WatchtimeTracker
        /// The account that the tracking addresses belong to. Ready once they are.
        let account: Task<Int, Never>
        var savedAt = Date.distantPast
        /// The last report to YouTube. The next one waits for it.
        var report: Task<Void, Never>?
    }

    private let api: InnerTubeAPI
    private let positions: VideoStateStore
    private let findTrackingURLs: @Sendable (String) async -> PlaybackTrackingURLs?
    private let isEnabled: @MainActor () -> Bool
    private var recording: Recording?
    /// The load that was playing while the history was off.
    private var unrecordedLoad: Int?
    /// The last write to `positions`. They run in order, and don't wait for YouTube.
    private var save: Task<Void, Never>?

    convenience init(api: InnerTubeAPI, isEnabled: @escaping @MainActor () -> Bool) {
        self.init(
            api: api, positions: .shared, findTrackingURLs: { await api.fetchHistoryTrackingURLs(videoId: $0) },
            isEnabled: isEnabled)
    }

    init(
        api: InnerTubeAPI, positions: VideoStateStore,
        findTrackingURLs: @escaping @Sendable (String) async -> PlaybackTrackingURLs?,
        isEnabled: @escaping @MainActor () -> Bool
    ) {
        self.api = api
        self.positions = positions
        self.findTrackingURLs = findTrackingURLs
        self.isEnabled = isEnabled
    }

    func savedPosition(of videoId: String) async -> TimeInterval {
        await save?.value
        return await positions.state(for: videoId)?.position ?? 0
    }

    func record(_ video: Video, load: Int, position: TimeInterval, duration: TimeInterval?) {
        guard isEnabled() else {
            recording = nil
            unrecordedLoad = load
            return
        }
        if recording?.load != load { recording = start(video, load: load) }
        // The screen reports zero when it doesn't know.
        guard let duration, position > 0 else { return }
        if unrecordedLoad == load {
            // What played while the history was off stays out of it.
            unrecordedLoad = nil
            report { await $0.recordSeek(to: position, from: 0, duration: duration) }
        }
        let isDue = Date().timeIntervalSince(recording?.savedAt ?? .distantPast) >= WatchtimeTracker.checkpointInterval
        guard isDue || WatchtimeTracker.isNearEnd(position: position, duration: duration) else { return }
        savePosition(position, duration: duration)
        report { await $0.checkpoint(position: position, duration: duration) }
    }

    func recordSeek(to target: TimeInterval, from position: TimeInterval, duration: TimeInterval?) {
        guard let duration else { return }
        savePosition(target, duration: duration)
        report { await $0.recordSeek(to: target, from: position, duration: duration) }
    }

    func finish(position: TimeInterval, duration: TimeInterval?) {
        // Without a position, the last saved one is better.
        if let duration, position > 0 {
            savePosition(position, duration: duration)
            report { await $0.checkpoint(position: position, duration: duration) }
        }
        recording = nil
    }

    private func start(_ video: Video, load: Int) -> Recording {
        LocalWatchHistoryStore.shared.record(video)
        let tracker = WatchtimeTracker(api: api, savesPositions: false)
        // There is no previous video to save.
        _ = tracker.transition(to: video.id, cpn: InnerTubeAPI.generateCPN(), flushPosition: 0, flushDuration: 0)
        let account = Task { [findTrackingURLs] in
            let account = await VideoPreloadCache.shared.accountSession
            tracker.setTrackingURLs(await findTrackingURLs(video.id))
            return account
        }
        return Recording(videoId: video.id, load: load, tracker: tracker, account: account)
    }

    private func savePosition(_ position: TimeInterval, duration: TimeInterval) {
        guard let videoId = recording?.videoId, isEnabled() else { return }
        recording?.savedAt = Date()
        let previous = save
        save = Task { [positions] in
            await previous?.value
            await positions.save(videoId: videoId, position: position, duration: duration)
        }
    }

    private func report(_ update: @escaping @MainActor (WatchtimeTracker) async -> Void) {
        guard let recording, isEnabled() else { return }
        self.recording?.report = Task { [isEnabled] in
            await recording.report?.value
            let account = await recording.account.value
            // After switching accounts, the rest only counts on this phone.
            if await VideoPreloadCache.shared.accountSession != account { recording.tracker.setTrackingURLs(nil) }
            // The user may have turned the history off in the meantime.
            guard isEnabled() else { return }
            await update(recording.tracker)
        }
    }
}
