import Foundation

// MARK: - Comment

/// A YouTube comment, or a reply to one.
public struct Comment: Sendable, Identifiable, Equatable {
    public let id: String
    public let author: String
    public let authorAvatarURL: URL?
    public let text: String
    /// Counts as YouTube writes them, for example "2K"; empty for none.
    public let likeCount: String
    public let publishedTime: String
    public let replyCount: String
    /// Opens the replies; nil when there are none, and on replies.
    public let repliesToken: String?
    public let isPinned: Bool
    /// Written by the channel that published the video.
    public let isCreator: Bool

    public init(
        id: String, author: String, authorAvatarURL: URL? = nil, text: String, likeCount: String = "",
        publishedTime: String = "", replyCount: String = "", repliesToken: String? = nil, isPinned: Bool = false,
        isCreator: Bool = false
    ) {
        self.id = id
        self.author = author
        self.authorAvatarURL = authorAvatarURL
        self.text = text
        self.likeCount = likeCount
        self.publishedTime = publishedTime
        self.replyCount = replyCount
        self.repliesToken = repliesToken
        self.isPinned = isPinned
        self.isCreator = isCreator
    }

    /// The comment that starts the thread. YouTube writes a reply's ID as "thread.reply".
    public var threadId: String { String(id.prefix { $0 != "." }) }
}

// MARK: - CommentSort

public enum CommentSort: Sendable, CaseIterable {
    case top, newest
}

// MARK: - CommentPage

/// One batch of comments or replies.
public struct CommentPage: Sendable, Equatable {
    public let comments: [Comment]
    /// Fetches the next batch; nil after the last one.
    public let nextToken: String?

    public init(comments: [Comment], nextToken: String?) {
        self.comments = comments
        self.nextToken = nextToken
    }
}

// MARK: - CommentsService

/// Seam for the comments panel, so tests can supply a fake.
public protocol CommentsService: Sendable {
    /// The tokens that open a video's comments, one for each order. Empty when comments are turned off.
    func fetchCommentTokens(videoId: String) async throws -> [CommentSort: String]
    /// A batch of comments or replies.
    func fetchComments(token: String) async throws -> CommentPage
    /// Publishes a comment under the signed-in account. Throws `PublicPostError`.
    /// Returns it when YouTube's answer contains it.
    func postComment(_ text: String, videoId: String) async throws -> Comment?
    /// Publishes a reply in the thread that `threadId` starts. Throws `PublicPostError`.
    func postReply(_ text: String, videoId: String, threadId: String) async throws -> Comment?
}

// MARK: - InnerTubeAPI

extension InnerTubeAPI: CommentsService {

    public func fetchCommentTokens(videoId: String) async throws -> [CommentSort: String] {
        var body = makeBody(client: webClientContext)
        body["videoId"] = videoId
        return CommentsParser.tokens(from: try await post(endpoint: "next", body: body))
    }

    public func fetchComments(token: String) async throws -> CommentPage {
        let body = makeBody(client: webClientContext, continuationToken: token)
        return CommentsParser.page(from: try await post(endpoint: "next", body: body))
    }

    public func postComment(_ text: String, videoId: String) async throws -> Comment? {
        let response = try await publish(
            endpoint: "comment/create_comment",
            fields: ["createCommentParams": PublicPostParams.comment(videoId: videoId), "commentText": text])
        return try CommentsParser.posted(from: response)
    }

    public func postReply(_ text: String, videoId: String, threadId: String) async throws -> Comment? {
        let response = try await publish(
            endpoint: "comment/create_comment_reply",
            fields: [
                "createReplyParams": PublicPostParams.reply(videoId: videoId, threadId: threadId),
                "commentText": text,
            ])
        return try CommentsParser.posted(from: response)
    }
}
