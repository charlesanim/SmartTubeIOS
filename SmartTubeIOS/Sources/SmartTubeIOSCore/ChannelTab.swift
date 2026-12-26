import Foundation

// MARK: - ChannelTab

/// A tab of a channel page that YouTube serves through `/browse` with its own `params`.
public enum ChannelTab: String, CaseIterable, Codable, Sendable {
    case live
    case playlists
    case posts
    case search

    /// The `params` value that asks `/browse` for this tab.
    var params: String {
        switch self {
        case .live: return "EgdzdHJlYW1z8gYECgJ6AA=="
        case .playlists: return "EglwbGF5bGlzdHPyBgQKAkIA"
        case .posts: return "EgVwb3N0c_IGBAoCSgA="
        case .search: return "EgZzZWFyY2jyBgQKAloA"
        }
    }

    /// The part of `params` that names the tab. The rest carries sort options, which vary. Unlike
    /// the tab's title, it does not depend on the language of the response.
    private var paramsPrefix: String {
        switch self {
        case .live: return "EgdzdHJlYW1z"
        case .playlists: return "EglwbGF5bGlzdH"
        case .posts: return "EgVwb3N0c"
        case .search: return "EgZzZWFyY2"
        }
    }

    init?(params: String) {
        guard let tab = Self.allCases.first(where: { params.hasPrefix($0.paramsPrefix) }) else { return nil }
        self = tab
    }
}

// MARK: - ChannelPage

/// One page of a channel tab.
public struct ChannelPage<Item: Sendable>: Sendable {
    public var items: [Item]
    public var nextPageToken: String?

    public init(items: [Item] = [], nextPageToken: String? = nil) {
        self.items = items
        self.nextPageToken = nextPageToken
    }
}

// MARK: - ChannelPost

/// A post from a channel's Posts tab.
public struct ChannelPost: Identifiable, Sendable {
    /// A stretch of the post's text, with the address it links to, if any.
    public struct TextRun: Hashable, Sendable {
        public let text: String
        public let url: URL?

        public init(text: String, url: URL? = nil) {
            self.text = text
            self.url = url
        }
    }

    public struct Image: Hashable, Sendable {
        public let url: URL
        /// Width divided by height.
        public let aspectRatio: Double

        public init(url: URL, aspectRatio: Double) {
            self.url = url
            self.aspectRatio = aspectRatio
        }
    }

    public struct Poll: Hashable, Sendable {
        public let choices: [String]
        public let totalVotes: String?

        public init(choices: [String], totalVotes: String?) {
            self.choices = choices
            self.totalVotes = totalVotes
        }
    }

    public let id: String
    public var authorName: String
    public var authorAvatarURL: URL?
    public var text: [TextRun]
    public var publishedText: String?
    public var likeCount: String?
    public var commentCount: String?
    public var images: [Image]
    public var video: Video?
    public var playlist: PlaylistInfo?
    public var poll: Poll?

    public init(
        id: String, authorName: String, authorAvatarURL: URL? = nil, text: [TextRun] = [],
        publishedText: String? = nil, likeCount: String? = nil, commentCount: String? = nil,
        images: [Image] = [], video: Video? = nil, playlist: PlaylistInfo? = nil, poll: Poll? = nil
    ) {
        self.id = id
        self.authorName = authorName
        self.authorAvatarURL = authorAvatarURL
        self.text = text
        self.publishedText = publishedText
        self.likeCount = likeCount
        self.commentCount = commentCount
        self.images = images
        self.video = video
        self.playlist = playlist
        self.poll = poll
    }

    /// The post's own page, where its comments are.
    public var url: URL? { URL(string: "https://www.youtube.com/post/\(id)") }
}

// MARK: - ChannelTabsFetching

/// The channel-page requests beyond the video list that `InnerTubeAPIProtocol` covers.
public protocol ChannelTabsFetching: Sendable {
    func fetchChannelLive(channelId: String, continuationToken: String?) async throws -> ChannelPage<Video>
    func fetchChannelPlaylists(channelId: String, continuationToken: String?) async throws -> ChannelPage<PlaylistInfo>
    func fetchChannelPosts(channelId: String, continuationToken: String?) async throws -> ChannelPage<ChannelPost>
    func searchChannel(channelId: String, query: String, continuationToken: String?) async throws -> ChannelPage<Video>
}
