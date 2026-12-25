import Foundation
import SmartTubeIOSCore

// MARK: - Like / dislike counts
//
// Shared between PlaybackViewModel (standard player) and TOSPlayerViewModel (TOS
// player). `videoId` is supplied per call so each adapter keeps its own video-id
// resolution, as with CommentsController.

/// Fetches the like and dislike totals of the video on screen.
@MainActor
@Observable
final class VoteCountsController {

    private var counts: VoteCounts?
    private var loadedVideoId: String?

    /// The fetch in flight or last finished; tests await it.
    @ObservationIgnored private(set) var loadTask: Task<Void, Never>?

    private let service: any VoteCountsFetching
    private let logError: (String) -> Void

    init(
        service: any VoteCountsFetching = ReturnYouTubeDislikeService(),
        logError: @escaping (String) -> Void = { _ in }
    ) {
        self.service = service
        self.logError = logError
    }

    /// The totals for `videoId`, or nil while loading, unknown, or if another video was loaded since.
    func counts(for videoId: String) -> VoteCounts? {
        loadedVideoId == videoId ? counts : nil
    }

    /// Fetches the totals for `videoId`. No-op if they are already loaded or in flight;
    /// a failed fetch is retried on the next call.
    func load(videoId: String) {
        guard loadedVideoId != videoId else { return }
        loadTask?.cancel()
        counts = nil
        loadedVideoId = videoId
        loadTask = Task { [weak self, service] in
            do {
                let result = try await service.fetchVotes(videoId: videoId)
                guard let self, self.loadedVideoId == videoId else { return }
                self.counts = result
            } catch {
                guard let self, self.loadedVideoId == videoId else { return }
                self.loadedVideoId = nil
                self.logError("fetchVotes failed: \(String(describing: error))")
            }
        }
    }
}

extension VoteCounts {
    var likesText: String { likes.formatted(.number.notation(.compactName)) }
    var dislikesText: String { dislikes.formatted(.number.notation(.compactName)) }
    /// Both totals on one line, for viewers who can't vote because they are signed out.
    var summary: String { "\(likesText) likes · \(dislikesText) dislikes" }
}
