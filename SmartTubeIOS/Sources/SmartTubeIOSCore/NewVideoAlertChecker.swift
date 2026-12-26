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

    /// Enough for days without a check, within the 30 seconds of a background refresh.
    static let maxPages = 5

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

    /// Returns the videos to alert for. A video that `filter` leaves out counts as seen, so
    /// changing a setting later doesn't bring up old videos.
    public func check(
        source: Source, api: any InnerTubeAPIProtocol, filter: NewVideoAlertFilter, now: Date = Date()
    ) async throws -> [Video] {
        let feed: [Video]
        var followedChannels: Set<String>?
        switch source {
        case .account:
            feed = try await accountFeed(source: source, api: api, now: now)
        case .local:
            // A new cache, because the shared one can hide videos from the last 15 minutes.
            followedChannels = Set(await localStore.allChannels().map(\.id))
            feed = await localFeed.fetchFeed(store: localStore, cache: LocalSubscriptionFeedCache(), api: api)
        }
        // Out of background time: the feed may be incomplete, so leave the videos for the next check.
        try Task.checkCancellation()
        return await store.recordCheck(
            feed: feed, source: source.key, followedChannels: followedChannels, now: now
        )
        .filter(filter.allows)
    }

    /// Follows the feed until a page has no news. A page that fails to load fails the
    /// check, so nothing is recorded and the next one starts over.
    private func accountFeed(source: Source, api: any InnerTubeAPIProtocol, now: Date) async throws -> [Video] {
        var page = try await api.fetchSubscriptions()
        var videos = page.videos
        var pageCount = 1
        while pageCount < Self.maxPages, let token = page.nextPageToken,
            await store.hasNews(in: page.videos, source: source.key, now: now)
        {
            page = try await api.fetchSubscriptions(continuationToken: token)
            videos += page.videos
            pageCount += 1
        }
        return videos
    }
}

// MARK: - NewVideoAlertFilter

/// Decides which new videos alert, from the settings and what was watched already.
public struct NewVideoAlertFilter: Sendable {
    let includeShorts: Bool
    /// Muted and blocked channels: channelId to title.
    let silentChannels: [String: String]
    let watchedIDs: Set<String>

    /// `watchedIDs` are the videos in the watch history of this device.
    public init(_ settings: AppSettings, watchedIDs: Set<String> = []) {
        self.watchedIDs = watchedIDs
        includeShorts = settings.newVideoAlertsIncludeShorts && !settings.hideShorts
        silentChannels = settings.newVideoAlertsMutedChannels
            .merging(settings.blockedChannels) { muted, _ in muted }
    }

    func allows(_ video: Video) -> Bool {
        if video.isShort, !includeShorts { return false }
        if watchedIDs.contains(video.id) { return false }
        // Started on another device.
        if let progress = video.watchProgress, progress > 0 { return false }
        if let id = video.channelId { return silentChannels[id] == nil }
        // Some feed tiles carry only the channel's name.
        return !silentChannels.values.contains(video.channelTitle)
    }
}
