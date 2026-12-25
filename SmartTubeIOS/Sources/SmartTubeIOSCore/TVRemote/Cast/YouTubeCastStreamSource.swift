import Foundation

/// Finds HLS streams, which also cover live videos. Both clients return them without a token.
public struct YouTubeCastStreamSource: CastStreamSource {
    private let api: InnerTubeAPI

    public init(api: InnerTubeAPI) {
        self.api = api
    }

    public func streams(for videoId: String) -> [@Sendable () async throws -> CastStream] {
        [
            { [api] in
                let info = try await api.fetchPlayerInfoVisionOS(videoId: videoId)
                return try Self.stream(from: info, userAgent: InnerTubeClients.VisionOS.userAgent)
            },
            { [api] in
                let info = try await api.fetchPlayerInfoWebSafari(videoId: videoId)
                return try Self.stream(from: info, userAgent: InnerTubeClients.WebSafari.userAgent)
            },
        ]
    }

    private static func stream(from info: PlayerInfo, userAgent: String) throws -> CastStream {
        guard let url = info.hlsURL else { throw CastError.noPlayableStream }
        return CastStream(
            title: info.video.title, artworkURL: info.video.thumbnailURL, isLive: info.isLiveNow,
            playlistURL: url, userAgent: userAgent)
    }
}
