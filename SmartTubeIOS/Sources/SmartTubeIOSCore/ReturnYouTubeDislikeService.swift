import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - VoteCounts

/// Like and dislike totals for a video. YouTube hides dislikes, so the dislike
/// figure is Return YouTube Dislike's estimate, not an official count.
public struct VoteCounts: Sendable, Equatable {
    public let likes: Int
    public let dislikes: Int

    public init(likes: Int, dislikes: Int) {
        self.likes = likes
        self.dislikes = dislikes
    }
}

/// Seam for the player's vote counts, so tests can supply a fake.
public protocol VoteCountsFetching: Sendable {
    /// Returns nil when the service has no figures for the video.
    func fetchVotes(videoId: String) async throws -> VoteCounts?
}

// MARK: - ReturnYouTubeDislikeService
//
// Queries https://returnyoutubedislikeapi.com, the same source the Android app
// uses. Only the video ID is sent: no account, cookie or user identifier.

public actor ReturnYouTubeDislikeService: VoteCountsFetching {

    private static let votesURL = "https://returnyoutubedislikeapi.com/votes"

    private struct Response: Decodable {
        let likes: Int?
        let dislikes: Int?
    }

    private let session: URLSession

    public init() {
        self.session = URLSession(configuration: .ephemeral)
    }

    /// Test-only hook for injecting a stubbed `URLSession`.
    init(session: URLSession) {
        self.session = session
    }

    public func fetchVotes(videoId: String) async throws -> VoteCounts? {
        var components = URLComponents(string: Self.votesURL)
        components?.queryItems = [URLQueryItem(name: "videoId", value: videoId)]
        guard let url = components?.url else { throw URLError(.badURL) }

        let (data, response) = try await session.data(from: url)
        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        // 404: the service doesn't know this video.
        if statusCode == 404 { return nil }
        guard (200..<300).contains(statusCode) else { throw URLError(.badServerResponse) }

        let decoded = try JSONDecoder().decode(Response.self, from: data)
        guard let likes = decoded.likes, let dislikes = decoded.dislikes else { return nil }
        return VoteCounts(likes: likes, dislikes: dislikes)
    }
}
