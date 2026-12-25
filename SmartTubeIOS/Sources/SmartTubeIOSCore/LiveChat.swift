import Foundation

// MARK: - Live chat models

/// One text message in a live stream's chat.
public struct LiveChatMessage: Sendable, Identifiable, Equatable {
    public let id: String
    public let author: String
    public let authorAvatarURL: URL?
    public let text: String

    public init(id: String, author: String, authorAvatarURL: URL?, text: String) {
        self.id = id
        self.author = author
        self.authorAvatarURL = authorAvatarURL
        self.text = text
    }
}

/// The result of one live-chat poll.
public struct LiveChatPage: Sendable, Equatable {
    public let messages: [LiveChatMessage]
    /// Token for the next poll; nil when the chat session is over.
    public let continuation: String?
    /// How long YouTube asks clients to wait before the next poll.
    public let pollDelay: Duration?

    public init(messages: [LiveChatMessage], continuation: String?, pollDelay: Duration?) {
        self.messages = messages
        self.continuation = continuation
        self.pollDelay = pollDelay
    }
}

/// Seam for the live-chat panel, so tests can supply a fake.
public protocol LiveChatFetching: Sendable {
    /// The token that opens the chat of `videoId`, or nil if the video has no live chat now.
    func fetchLiveChatToken(videoId: String) async throws -> String?
    func fetchLiveChat(continuation: String) async throws -> LiveChatPage
}

// MARK: - InnerTubeAPI

extension InnerTubeAPI: LiveChatFetching {

    public func fetchLiveChatToken(videoId: String) async throws -> String? {
        var body = makeBody(client: webClientContext)
        body["videoId"] = videoId
        return LiveChatParser.token(from: try await post(endpoint: "next", body: body))
    }

    public func fetchLiveChat(continuation: String) async throws -> LiveChatPage {
        let body = makeBody(client: webClientContext, continuationToken: continuation)
        return LiveChatParser.page(from: try await post(endpoint: "live_chat/get_live_chat", body: body))
    }
}
