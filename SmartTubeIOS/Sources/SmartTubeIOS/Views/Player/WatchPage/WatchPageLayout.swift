import CoreGraphics

// MARK: - WatchPageLayout

enum WatchPageLayout {
    private static let wideAspect: CGFloat = 16 / 9
    /// The most a square or vertical video may take, so the page below stays in reach.
    private static let maxVideoShare: CGFloat = 0.6

    static let sideMargin: CGFloat = 12

    /// The height of the video area. `videoAspect` is width / height, nil while unknown.
    static func videoHeight(pageSize: CGSize, videoAspect: CGFloat?) -> CGFloat {
        let wide = pageSize.width / wideAspect
        guard let videoAspect, videoAspect > 0 else { return wide }
        let tallest = max(wide, pageSize.height * maxVideoShare)
        return min(max(pageSize.width / videoAspect, wide), tallest)
    }
}
