import Foundation
import SmartTubeIOSCore

// MARK: - Live chat
//
// Shared between PlaybackViewModel (standard player) and TOSPlayerViewModel (TOS
// player). The panel drives it with `.task`, so closing the panel or leaving the
// player cancels the polling.

/// Follows a live stream's chat while its panel is open, and writes in it.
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
    /// YouTube's limit for one chat message.
    static let maxMessageLength = 200
    /// How many message IDs to remember for skipping repeats. A reconnect replays far fewer.
    static let maxSeenIds = 1000
    /// How often to look for a live chat while the requests fail, about four minutes in all.
    static let maxAvailabilityChecks = 10
    /// Pause before reopening a chat session that ended normally.
    static let reconnectDelay = Duration.seconds(5)
    /// Floor for the server's poll delay, so a missing or zero value can't cause a busy loop.
    static let minPollDelay = Duration.seconds(1)

    private(set) var state: State = .connecting
    private(set) var messages: [LiveChatMessage] = []
    /// The message a host pinned, which stays while `messages` moves on.
    private(set) var pinned: LiveChatMessage?

    private var pinnedBannerId: String?
    private var seenIds: Set<String> = []
    /// `seenIds` from oldest to newest.
    private var seenOrder: [String] = []
    /// The last video that `checkAvailability` found a live chat for.
    private var availableVideoId: String?

    /// The chat that `run` follows, once YouTube has said which channel it belongs to.
    private var target: (videoId: String, channelId: String)?

    private let api: any LiveChatService
    private let sleep: @Sendable (Duration) async throws -> Void
    private let logError: (String) -> Void

    init(
        api: any LiveChatService,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        logError: @escaping (String) -> Void = { _ in }
    ) {
        self.api = api
        self.sleep = sleep
        self.logError = logError
    }

    func isAvailable(for videoId: String) -> Bool { availableVideoId == videoId }

    /// Finds out whether `videoId` has a live chat, for players that don't know if it's live.
    func checkAvailability(videoId: String) async {
        guard !isAvailable(for: videoId) else { return }
        var backoff = LiveChatBackoff()
        for _ in 0..<Self.maxAvailabilityChecks {
            do {
                let session = try await api.fetchLiveChatSession(videoId: videoId)
                if session != nil, !Task.isCancelled { availableVideoId = videoId }
                return
            } catch {
                guard !Task.isCancelled else { return }
                logError("live chat check failed: \(String(describing: error))")
            }
            do { try await sleep(backoff.nextDelay()) } catch { return }
        }
    }

    /// Polls the chat of `videoId` until the calling task is cancelled or the video has no live chat.
    func run(videoId: String) async {
        // Also for the same video: messages may have been removed while nobody was listening.
        messages = []
        pinned = nil
        seenIds = []
        seenOrder = []
        state = .connecting
        target = nil

        var backoff = LiveChatBackoff()
        while !Task.isCancelled {
            let delay: Duration
            do {
                guard let session = try await api.fetchLiveChatSession(videoId: videoId) else {
                    if !Task.isCancelled { state = .unavailable }
                    return
                }
                try Task.checkCancellation()
                target = session.channelId.map { (videoId, $0) }
                let connected = try await follow(token: session.token, backoff: &backoff)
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

    var canSend: Bool { state == .live && target != nil }

    /// Publishes `text` in the chat of `videoId`, if `run` still follows it. Throws `PublicPostError`.
    func send(_ text: String, videoId: String) async throws {
        guard let target, target.videoId == videoId else { throw PublicPostError.offline }
        let events = try await api.sendLiveChatMessage(
            text, videoId: videoId, channelId: target.channelId)
        // Polling delivers the message again, and skips it then.
        if self.target?.videoId == videoId { events.forEach(apply) }
    }

    /// Runs one chat session. Returns whether it delivered anything before it ended.
    private func follow(token: String, backoff: inout LiveChatBackoff) async throws -> Bool {
        var next: String? = token
        var connected = false
        var isFirstPage = true
        while let current = next {
            let page = try await api.fetchLiveChat(continuation: current)
            try Task.checkCancellation()
            // A new session starts with the current pin, if there still is one.
            if isFirstPage { pinned = nil }
            isFirstPage = false
            page.events.forEach(apply)
            next = page.continuation
            // An empty last page isn't a sign that the chat works, so the delay keeps growing.
            if next != nil || !page.events.isEmpty {
                connected = true
                state = .live
                backoff.reset()
            }
            guard next != nil else { break }
            try await sleep(max(page.pollDelay ?? Self.reconnectDelay, Self.minPollDelay))
        }
        return connected
    }

    private func apply(_ event: LiveChatEvent) {
        switch event {
        case .message(let message): append(message)
        case .removeMessage(let id):
            messages.removeAll { $0.id == id }
            if pinned?.id == id { pinned = nil }
        case .removeMessages(let author):
            messages.removeAll { $0.authorChannelId == author }
            if pinned?.authorChannelId == author { pinned = nil }
        case .pin(let message, let bannerId):
            pinned = message
            pinnedBannerId = bannerId
        case .unpin(let bannerId):
            if bannerId == nil || bannerId == pinnedBannerId { pinned = nil }
        }
    }

    /// Reconnecting replays recent messages, so ones already shown are skipped.
    private func append(_ message: LiveChatMessage) {
        guard !messages.contains(where: { $0.id == message.id }), seenIds.insert(message.id).inserted else { return }
        seenOrder.append(message.id)
        if seenOrder.count > Self.maxSeenIds { seenIds.remove(seenOrder.removeFirst()) }
        messages.append(message)
        if messages.count > Self.maxMessages { messages.removeFirst() }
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
