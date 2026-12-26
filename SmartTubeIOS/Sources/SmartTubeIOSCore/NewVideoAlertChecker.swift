import Foundation

// MARK: - NewVideoAlertChecker
//
// Fetches the subscriptions feed and picks the videos worth an alert.

public struct NewVideoAlertChecker: Sendable {

    /// Whose subscriptions to check.
    public enum Source: Sendable, Equatable {
        /// The signed-in account. `id` tells accounts and their channels apart.
        case account(id: String)
        /// Channels followed on this device without an account.
        case local

        var key: String {
            switch self {
            case .account(let id): "account:\(id)"
            case .local: "local"
            }
        }
    }

    let store: NewVideoAlertStore
    let localStore: LocalSubscriptionStore
    let localFeed: LocalSubscriptionFeedService

    public init() {
        self.init(store: .shared, localStore: .shared, localFeed: .shared)
    }

    init(store: NewVideoAlertStore, localStore: LocalSubscriptionStore, localFeed: LocalSubscriptionFeedService) {
        self.store = store
        self.localStore = localStore
        self.localFeed = localFeed
    }

    /// Returns the videos to alert for. A video that the settings leave out counts as seen, so
    /// changing a setting later doesn't bring up old videos.
    public func check(
        source: Source, api: any InnerTubeAPIProtocol, settings: AppSettings, now: Date = Date()
    ) async throws -> [Video] {
        let feed: [Video]
        switch source {
        case .account:
            feed = try await api.fetchSubscriptions().videos
        case .local:
            // A new cache, because the shared one can hide videos from the last 15 minutes.
            feed = await localFeed.fetchFeed(store: localStore, cache: LocalSubscriptionFeedCache(), api: api)
        }
        // Out of background time: the feed may be incomplete, so leave the videos for the next check.
        try Task.checkCancellation()
        return await store.recordCheck(feed: feed, source: source.key, now: now)
            .filter { settings.wantsNewVideoAlert(for: $0) }
    }
}

extension AppSettings {
    func wantsNewVideoAlert(for video: Video) -> Bool {
        if video.isShort, hideShorts || !newVideoAlertsIncludeShorts { return false }
        // Started on another device.
        if let progress = video.watchProgress, progress > 0 { return false }
        if let id = video.channelId {
            return newVideoAlertsMutedChannels[id] == nil && blockedChannels[id] == nil
        }
        // Some feed tiles carry only the channel's name.
        return !newVideoAlertsMutedChannels.values.contains(video.channelTitle)
            && !blockedChannels.values.contains(video.channelTitle)
    }
}
