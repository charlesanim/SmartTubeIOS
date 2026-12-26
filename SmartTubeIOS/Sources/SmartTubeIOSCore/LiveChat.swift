import Foundation

// MARK: - Live chat models

/// One text message in a live stream's chat.
public struct LiveChatMessage: Sendable, Identifiable, Equatable {
    public let id: String
    public let author: String
    public let authorChannelId: String?
    public let authorAvatarURL: URL?
    public let text: String

    public init(id: String, author: String, authorChannelId: String? = nil, authorAvatarURL: URL?, text: String) {
        self.id = id
        self.author = author
        self.authorChannelId = authorChannelId
        self.authorAvatarURL = authorAvatarURL
        self.text = text
    }
}

/// One change to the chat. Order matters: a moderator can remove a message sent just before.
public enum LiveChatEvent: Sendable, Equatable {
    case message(LiveChatMessage)
    case removeMessage(id: String)
    /// A banned or timed-out viewer loses all their messages.
    case removeMessages(authorChannelId: String)
    /// Replaces the pinned message.
    case pin(LiveChatMessage, bannerId: String?)
    case unpin(bannerId: String?)
}

/// The result of one live-chat poll.
public struct LiveChatPage: Sendable, Equatable {
    public let events: [LiveChatEvent]
    /// Token for the next poll; nil when the chat session is over.
    public let continuation: String?
    /// How long YouTube asks clients to wait before the next poll.
    public let pollDelay: Duration?

    public init(events: [LiveChatEvent], continuation: String?, pollDelay: Duration?) {
        self.events = events
        self.continuation = continuation
        self.pollDelay = pollDelay
    }
}

/// What it takes to follow a video's live chat and to write in it.
public struct LiveChatSession: Sendable, Equatable {
    /// Token for the first poll.
    public let token: String
    /// The channel that streams the video; sending needs it.
    public let channelId: String?

    public init(token: String, channelId: String?) {
        self.token = token
        self.channelId = channelId
    }
}

/// Seam for the live-chat panel, so tests can supply a fake.
public protocol LiveChatService: Sendable {
    /// Nil if the video has no live chat now.
    func fetchLiveChatSession(videoId: String) async throws -> LiveChatSession?
    func fetchLiveChat(continuation: String) async throws -> LiveChatPage
    /// Publishes a message under the signed-in account and returns what it changed in the chat.
    /// Throws `PublicPostError`.
    func sendLiveChatMessage(_ text: String, videoId: String, channelId: String) async throws -> [LiveChatEvent]
}

// MARK: - InnerTubeAPI

extension InnerTubeAPI: LiveChatService {

    public func fetchLiveChatSession(videoId: String) async throws -> LiveChatSession? {
        var body = makeBody(client: webClientContext)
        body["videoId"] = videoId
        let next = try await post(endpoint: "next", body: body)
        return LiveChatParser.token(from: next).map {
            LiveChatSession(token: $0, channelId: parseWatchPageInfo(from: next).channelId)
        }
    }

    public func fetchLiveChat(continuation: String) async throws -> LiveChatPage {
        let body = makeBody(client: webClientContext, continuationToken: continuation)
        return LiveChatParser.page(from: try await post(endpoint: "live_chat/get_live_chat", body: body))
    }

    public func sendLiveChatMessage(
        _ text: String, videoId: String, channelId: String
    ) async throws -> [LiveChatEvent] {
        let response = try await publish(
            endpoint: "live_chat/send_message",
            fields: [
                "params": PublicPostParams.liveChat(videoId: videoId, channelId: channelId),
                "clientMessageId": UUID().uuidString,
                "richMessage": ["textSegments": [["text": text]]],
            ])
        return try LiveChatParser.sent(from: response)
    }
}
