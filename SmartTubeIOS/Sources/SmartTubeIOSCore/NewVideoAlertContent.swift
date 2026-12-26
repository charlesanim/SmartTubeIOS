import Foundation

// MARK: - NewVideoAlertContent
//
// What one notification says and opens. Free of UserNotifications so it can be tested.

public struct NewVideoAlertContent: Equatable, Sendable {
    public let id: String
    public let title: String
    public let body: String
    /// Notifications of one channel are stacked together.
    public let threadID: String
    public let route: SmartTubeRoute
    public let thumbnailURL: URL?
    /// The new videos it tells about.
    public let videoIDs: [String]

    /// More new videos than this share one last alert.
    static let maxPerCheck = 5

    public static func alerts(for videos: [Video]) -> [NewVideoAlertContent] {
        var alerts = videos.prefix(maxPerCheck).map(alert(for:))
        let rest = videos.count - alerts.count
        if rest > 0 {
            alerts.append(
                NewVideoAlertContent(
                    id: "new-video-summary",
                    title: "New videos",
                    body: rest == 1 ? "1 more new video" : "\(rest) more new videos",
                    threadID: "new-video-summary",
                    route: .section(.subscriptions),
                    thumbnailURL: nil,
                    videoIDs: videos.dropFirst(maxPerCheck).map(\.id)
                ))
        }
        return alerts
    }

    private static func alert(for video: Video) -> NewVideoAlertContent {
        NewVideoAlertContent(
            id: "new-video-\(video.id)",
            title: video.channelTitle.isEmpty ? "New video" : video.channelTitle,
            body: video.isLive ? "Live now: \(video.title)" : video.title,
            threadID: video.channelId ?? video.channelTitle,
            route: .video(id: video.id),
            // Always a JPEG, which notifications can show. The feed's own URL can be WebP.
            thumbnailURL: video.mqThumbnailURL,
            videoIDs: [video.id]
        )
    }
}
