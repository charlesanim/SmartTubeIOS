import Foundation
import SmartTubeIOSCore

// MARK: - Live chat
//
// Shared between PlaybackViewModel (standard player) and TOSPlayerViewModel (TOS
// player). The panel drives it with `.task`, so closing the panel or leaving the
// player cancels the polling.

/// Follows a live stream's chat while its panel is open.
@MainActor
@Observable
final class LiveChatController {

    enum State: Equatable {
        case connecting
        case live
        /// The video has no live chat, or the stream is over.
        case unavailable
    }

    static let maxMessages = 200
    /// Pause before reopening a chat session that ended normally.
    static let reconnectDelay = Duration.seconds(5)
    /// Floor for the server's poll delay, so a missing or zero value can't cause a busy loop.
    static let minPollDelay = Duration.seconds(1)

    private(set) var state: State = .connecting
    private(set) var messages: [LiveChatMessage] = []

    private var videoId: String?
    private var seenIds: Set<String> = []

    private let api: any LiveChatFetching
    private let sleep: @Sendable (Duration) async throws -> Void
    private let logError: (String) -> Void

    init(
        api: any LiveChatFetching,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        logError: @escaping (String) -> Void = { _ in }
    ) {
        self.api = api
        self.sleep = sleep
        self.logError = logError
    }

    /// Polls the chat of `videoId` until the calling task is cancelled or the video has no live chat.
    func run(videoId: String) async {
        if self.videoId != videoId {
            self.videoId = videoId
            messages = []
            seenIds = []
        }
        state = .connecting

        var backoff = LiveChatBackoff()
        while !Task.isCancelled {
            let delay: Duration
            do {
                guard let token = try await api.fetchLiveChatToken(videoId: videoId) else {
                    if !Task.isCancelled { state = .unavailable }
                    return
                }
                let connected = try await follow(token: token, backoff: &backoff)
                delay = connected ? Self.reconnectDelay : max(Self.reconnectDelay, backoff.nextDelay())
            } catch {
                guard !Task.isCancelled else { return }
                logError("live chat failed: \(String(describing: error))")
                state = .connecting
                delay = backoff.nextDelay()
            }
            do { try await sleep(delay) } catch { return }
        }
    }

    /// Runs one chat session. Returns whether any poll succeeded before it ended.
    private func follow(token: String, backoff: inout LiveChatBackoff) async throws -> Bool {
        var next: String? = token
        var connected = false
        while let current = next {
            let page = try await api.fetchLiveChat(continuation: current)
            try Task.checkCancellation()
            append(page.messages)
            next = page.continuation
            guard next != nil else { break }
            connected = true
            state = .live
            backoff.reset()
            try await sleep(max(page.pollDelay ?? Self.reconnectDelay, Self.minPollDelay))
        }
        return connected
    }

    /// Reconnecting replays recent messages, so ones already shown are skipped.
    private func append(_ new: [LiveChatMessage]) {
        messages += new.filter { seenIds.insert($0.id).inserted }
        if messages.count > Self.maxMessages {
            messages.removeFirst(messages.count - Self.maxMessages)
        }
    }
}

// MARK: - Reconnect delay

/// Exponential delay between failed chat connections: 1 s doubling to 30 s.
struct LiveChatBackoff {
    private static let initial = Duration.seconds(1)
    private static let maximum = Duration.seconds(30)
    private var next = initial

    mutating func nextDelay() -> Duration {
        defer { next = min(next * 2, Self.maximum) }
        return next
    }

    mutating func reset() { next = Self.initial }
}
