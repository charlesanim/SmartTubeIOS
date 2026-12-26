import Foundation
import SmartTubeIOSCore

// MARK: - TranscriptController

/// Loads the transcript of the open video.
@MainActor
@Observable
final class TranscriptController {

    enum State: Equatable {
        case idle
        case loading
        case loaded(Transcript)
        case failed
    }

    private(set) var state = State.idle
    /// The track that `state` is about.
    private(set) var track: CaptionTrack?
    @ObservationIgnored private(set) var loadTask: Task<Void, Never>?

    private let fetch: @Sendable (CaptionTrack) async throws -> Transcript
    private let logError: (String) -> Void

    init(
        fetch: @escaping @Sendable (CaptionTrack) async throws -> Transcript = { try await $0.fetchTranscript() },
        logError: @escaping (String) -> Void = { _ in }
    ) {
        self.fetch = fetch
        self.logError = logError
    }

    /// Does nothing if `track` is loaded or on its way. After a failure it tries again.
    func load(_ track: CaptionTrack) {
        // The address of a track changes when another client takes over the video.
        if self.track?.id == track.id, state != .failed { return }
        loadTask?.cancel()
        self.track = track
        state = .loading
        loadTask = Task { [weak self, fetch] in
            do {
                let transcript = try await fetch(track)
                guard !Task.isCancelled else { return }
                self?.state = .loaded(transcript)
            } catch {
                guard !Task.isCancelled else { return }
                self?.logError("transcript \(track.id) failed: \(String(describing: error))")
                self?.state = .failed
            }
        }
    }

    func reset() {
        loadTask?.cancel()
        loadTask = nil
        track = nil
        state = .idle
    }
}
