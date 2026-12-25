import Foundation
import SmartTubeIOSCore

// MARK: - CastWatchRecorder

/// Keeps the watch history and resume positions of videos cast through this phone, like the
/// players on the phone do for theirs.
@MainActor
final class CastWatchRecorder: RemoteWatchRecorder {

    /// One showing of a video.
    private struct Recording {
        let load: Int
        let tracker: WatchtimeTracker
        /// The account that the tracking addresses belong to. Ready once they are.
        let account: Task<Int, Never>
    }

    private let api: InnerTubeAPI
    private let isEnabled: @MainActor () -> Bool
    private var recording: Recording?

    init(api: InnerTubeAPI, isEnabled: @escaping @MainActor () -> Bool) {
        self.api = api
        self.isEnabled = isEnabled
    }

    func savedPosition(of videoId: String) async -> TimeInterval {
        await VideoStateStore.shared.state(for: videoId)?.position ?? 0
    }

    func record(_ video: Video, load: Int, position: TimeInterval, duration: TimeInterval?) {
        if recording?.load != load { recording = isEnabled() ? start(video, load: load) : nil }
        guard let duration else { return }
        track { await $0.checkpointIfDue(position: position, duration: duration) }
    }

    func recordSeek(to target: TimeInterval, from position: TimeInterval, duration: TimeInterval?) {
        guard let duration else { return }
        track { await $0.recordSeek(to: target, from: position, duration: duration) }
    }

    func finish(position: TimeInterval, duration: TimeInterval?) {
        // A device that is done with a video may report the beginning as its position.
        if let duration, position > 0 { track { await $0.checkpoint(position: position, duration: duration) } }
        recording = nil
    }

    private func start(_ video: Video, load: Int) -> Recording {
        LocalWatchHistoryStore.shared.record(video)
        let tracker = WatchtimeTracker(api: api)
        // There is no previous video to save.
        _ = tracker.transition(to: video.id, cpn: InnerTubeAPI.generateCPN(), flushPosition: 0, flushDuration: 0)
        let account = Task { [api] in
            let account = await VideoPreloadCache.shared.accountSession
            tracker.setTrackingURLs(await api.fetchHistoryTrackingURLs(videoId: video.id))
            return account
        }
        return Recording(load: load, tracker: tracker, account: account)
    }

    private func track(_ update: @escaping @MainActor (WatchtimeTracker) async -> Void) {
        guard let recording, isEnabled() else { return }
        Task {
            let account = await recording.account.value
            // After switching accounts, the rest only counts on this phone.
            if await VideoPreloadCache.shared.accountSession != account { recording.tracker.setTrackingURLs(nil) }
            await update(recording.tracker)
        }
    }
}
