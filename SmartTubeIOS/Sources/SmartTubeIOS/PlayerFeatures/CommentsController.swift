import Foundation
import SmartTubeIOSCore

// MARK: - Comments
//
// Shared between PlaybackViewModel (standard player) and TOSPlayerViewModel
// (TOS player) — both fetched top-level comments via InnerTubeAPI with an
// identical "skip if already loaded or in flight" guard. `videoId` is
// supplied per call so each adapter can keep its own video-id resolution
// (`(vm.playerInfo?.video ?? video).id` vs. `self.videoId`).

/// Fetches and caches top-level comments for a video.
@MainActor
@Observable
final class CommentsController {

    private(set) var comments: [Comment] = []
    private(set) var isLoading = false

    /// The video `comments` belongs to. The standard player keeps one controller across videos.
    private var loadedVideoId: String?
    @ObservationIgnored private(set) var loadTask: Task<Void, Never>?

    private let api: InnerTubeAPI
    private let logError: (String) -> Void

    init(api: InnerTubeAPI, logError: @escaping (String) -> Void = { _ in }) {
        self.api = api
        self.logError = logError
    }

    /// Fetches top-level comments for `videoId`. No-op if already loaded or in flight.
    func load(videoId: String) {
        if loadedVideoId != videoId {
            loadTask?.cancel()
            comments = []
            isLoading = false
            loadedVideoId = videoId
        }
        guard comments.isEmpty, !isLoading else { return }
        isLoading = true
        loadTask = Task {
            do {
                let fetched = try await api.fetchComments(videoId: videoId)
                guard loadedVideoId == videoId else { return }
                comments = fetched
            } catch {
                guard loadedVideoId == videoId else { return }
                logError("fetchComments failed: \(String(describing: error))")
            }
            isLoading = false
        }
    }
}
