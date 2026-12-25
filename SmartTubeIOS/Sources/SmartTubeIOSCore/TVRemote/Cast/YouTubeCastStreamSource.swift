import Foundation

/// Finds HLS streams, which also cover live videos. Both clients return them without a token.
public struct YouTubeCastStreamSource: CastStreamSource {
    private let api: InnerTubeAPI

    public init(api: InnerTubeAPI) {
        self.api = api
    }

    public func stream(for videoId: String) async throws -> CastStream {
        if let info = try? await api.fetchPlayerInfoVisionOS(videoId: videoId),
            let stream = Self.stream(from: info, userAgent: InnerTubeClients.VisionOS.userAgent)
        {
            return stream
        }
        let info = try await api.fetchPlayerInfoWebSafari(videoId: videoId)
        guard let stream = Self.stream(from: info, userAgent: InnerTubeClients.WebSafari.userAgent) else {
            throw CastError.noPlayableStream
        }
        return stream
    }

    private static func stream(from info: PlayerInfo, userAgent: String) -> CastStream? {
        info.hlsURL.map {
            CastStream(
                title: info.video.title, artworkURL: info.video.thumbnailURL, isLive: info.video.isLive,
                playlistURL: $0, userAgent: userAgent)
        }
    }
}
