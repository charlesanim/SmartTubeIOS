import Foundation
import Observation

// MARK: - PagedList

/// A list that loads page by page. Items that a later page repeats are dropped.
@MainActor
@Observable
public final class PagedList<Item: Identifiable & Sendable> where Item.ID: Sendable {
    public typealias Fetch = @Sendable (_ continuationToken: String?) async throws -> ChannelPage<Item>

    public private(set) var items: [Item] = []
    public private(set) var isLoading = false
    /// True once a first page has arrived, even an empty one.
    public private(set) var hasLoaded = false
    public private(set) var error: Error?

    private var nextPageToken: String?
    /// Tells a page that arrives after `reset()` that it belongs to the old list.
    private var generation = 0

    public init() {}

    public func reset() {
        generation += 1
        items = []
        isLoading = false
        hasLoaded = false
        error = nil
        nextPageToken = nil
    }

    public func loadFirstPage(_ fetch: Fetch) async {
        guard !hasLoaded else { return }
        await load(token: nil, fetch)
    }

    public func loadMore(_ fetch: Fetch) async {
        guard let nextPageToken else { return }
        await load(token: nextPageToken, fetch)
    }

    func removeAll(where shouldRemove: (Item) -> Bool) {
        items.removeAll(where: shouldRemove)
    }

    private func load(token: String?, _ fetch: Fetch) async {
        guard !isLoading else { return }
        isLoading = true
        error = nil
        let started = generation
        do {
            let page = try await fetch(token)
            guard started == generation else { return }
            var seen = Set(items.map(\.id))
            items += page.items.filter { seen.insert($0.id).inserted }
            nextPageToken = page.nextPageToken
            hasLoaded = true
        } catch {
            guard started == generation else { return }
            // Leaving the screen cancels the request, which is not a failure to report.
            if !(error is CancellationError), (error as? URLError)?.code != .cancelled { self.error = error }
        }
        isLoading = false
    }
}

// MARK: - ChannelTabsViewModel

/// The Live, Playlists and Posts tabs of a channel page, and search within the channel. Each list
/// loads when it is first shown.
@MainActor
@Observable
public final class ChannelTabsViewModel {
    public let live = PagedList<Video>()
    public let playlists = PagedList<PlaylistInfo>()
    public let posts = PagedList<ChannelPost>()
    public let searchResults = PagedList<Video>()
    /// The search that `searchResults` belongs to. Empty when no search is showing.
    public private(set) var searchQuery = ""

    /// Leaves Shorts out of the search results.
    public private(set) var hidesShorts = false

    private let api: any ChannelTabsFetching
    private var channel: Channel?
    private var hideObserverTasks: [Task<Void, Never>] = []

    public init(api: any ChannelTabsFetching = InnerTubeAPI()) {
        self.api = api
        observeFeedHideNotifications()
    }

    /// Sets the channel. Lists that are already loaded stay when it is the same one, for example on
    /// coming back from the player.
    public func show(_ channel: Channel) {
        let isSame = self.channel?.id == channel.id
        self.channel = channel
        if !isSame { reset() }
    }

    /// Drops everything, so that each list loads again when it is next shown.
    public func reset() {
        live.reset()
        playlists.reset()
        posts.reset()
        clearSearch()
    }

    /// Loads the first page of a tab, unless it is already there. Search has its own `search(_:)`.
    public func load(_ tab: ChannelTab) async {
        guard let channel else { return }
        let api = api
        switch tab {
        case .live: await live.loadFirstPage(Self.livePages(api, channel))
        case .playlists:
            await playlists.loadFirstPage {
                try await api.fetchChannelPlaylists(channelId: channel.id, continuationToken: $0)
            }
        case .posts:
            await posts.loadFirstPage { try await api.fetchChannelPosts(channelId: channel.id, continuationToken: $0) }
        case .search:
            guard !searchQuery.isEmpty else { return }
            await searchResults.loadFirstPage(Self.searchPages(api, channel, searchQuery, hidesShorts: hidesShorts))
        }
    }

    public func loadMore(_ tab: ChannelTab) async {
        guard let channel else { return }
        let api = api
        switch tab {
        case .live: await live.loadMore(Self.livePages(api, channel))
        case .playlists:
            await playlists.loadMore {
                try await api.fetchChannelPlaylists(channelId: channel.id, continuationToken: $0)
            }
        case .posts:
            await posts.loadMore { try await api.fetchChannelPosts(channelId: channel.id, continuationToken: $0) }
        case .search:
            await searchResults.loadMore(Self.searchPages(api, channel, searchQuery, hidesShorts: hidesShorts))
        }
    }

    public func search(_ text: String) async {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        clearSearch()
        guard !query.isEmpty else { return }
        searchQuery = query
        await load(.search)
    }

    /// Call when the setting changes. Repeats an open search, whose results depend on it.
    public func setHidesShorts(_ value: Bool) async {
        guard value != hidesShorts else { return }
        hidesShorts = value
        if !searchQuery.isEmpty { await search(searchQuery) }
    }

    public func clearSearch() {
        searchQuery = ""
        searchResults.reset()
    }

    private static func livePages(_ api: any ChannelTabsFetching, _ channel: Channel) -> PagedList<Video>.Fetch {
        { token in
            var page = try await api.fetchChannelLive(channelId: channel.id, continuationToken: token)
            page.items = page.items.map { $0.attributed(to: channel) }
            return page
        }
    }

    private static func searchPages(
        _ api: any ChannelTabsFetching, _ channel: Channel, _ query: String, hidesShorts: Bool
    ) -> PagedList<Video>.Fetch {
        { token in
            var page = try await api.searchChannel(channelId: channel.id, query: query, continuationToken: token)
            if hidesShorts {
                page.items.removeAll(where: \.isShort)
                // The list asks for more when its last video appears, so a page needs at least one.
                while page.items.isEmpty, let next = page.nextPageToken {
                    page = try await api.searchChannel(channelId: channel.id, query: query, continuationToken: next)
                    page.items.removeAll(where: \.isShort)
                }
            }
            page.items = page.items.map { $0.attributed(to: channel) }
            return page
        }
    }

    private func observeFeedHideNotifications() {
        hideObserverTasks.append(
            Task { [weak self] in
                for await note in NotificationCenter.default.notifications(named: .hideVideoFromFeed) {
                    guard let self, let videoId = note.userInfo?["videoId"] as? String else { continue }
                    self.live.removeAll { $0.id == videoId }
                    self.searchResults.removeAll { $0.id == videoId }
                }
            })
        hideObserverTasks.append(
            Task { [weak self] in
                for await note in NotificationCenter.default.notifications(named: .hideChannelFromFeed) {
                    guard let self, let channelId = note.userInfo?["channelId"] as? String else { continue }
                    self.live.removeAll { $0.channelId == channelId }
                    self.searchResults.removeAll { $0.channelId == channelId }
                }
            })
    }
}

// MARK: - Channel attribution

extension Video {
    /// Fills in the channel, which YouTube leaves out of the videos on the channel's own page.
    func attributed(to channel: Channel) -> Video {
        var copy = self
        if copy.channelTitle.isEmpty { copy.channelTitle = channel.title }
        if copy.channelId == nil { copy.channelId = channel.id }
        return copy
    }
}
