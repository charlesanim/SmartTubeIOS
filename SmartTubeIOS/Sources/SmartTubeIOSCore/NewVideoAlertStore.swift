import Foundation

// MARK: - NewVideoAlertStore
//
// Remembers which subscription videos the user already knows about, so a background check
// only alerts for videos that appeared since the last one.

public actor NewVideoAlertStore: UserDefaultsBackedStore {

    public static let shared = NewVideoAlertStore()

    struct State: Codable, Sendable {
        /// The account (or local follows) that `seenIDs` belongs to. nil before the first check.
        var source: String?
        var lastCheck: Date?
        /// Newest first.
        var seenIDs: [String] = []
        /// Local follows only: when each channel's own feed last loaded.
        var channelChecks: [String: Date]?
    }

    static let defaultsKey = "st_new_video_alerts"

    /// IDs kept besides those in the latest feed, for videos that drop out and come back.
    static let retainedOldIDs = 2_000

    /// YouTube gives most dates as "1 day ago", so a video can look up to a day older than it is.
    static let dateTolerance: TimeInterval = 24 * 60 * 60

    let defaults: UserDefaults
    private var state = State()

    private init() {
        defaults = .standard
        if let loaded = Self.loadFrom(.standard) { state = loaded }
    }

    /// Isolated store for unit tests.
    init(suiteName: String) {
        let suite = UserDefaults(suiteName: suiteName) ?? .standard
        defaults = suite
        if let loaded = Self.loadFrom(suite) { state = loaded }
    }

    func encodedValue() -> State { state }
    func decodeValue(_ decoded: State) { state = decoded }

    /// Records `feed` as seen and returns its videos that are new since the last check.
    ///
    /// The first check for a `source` only sets the baseline and returns nothing. Scheduled videos
    /// stay unrecorded, so they alert once they can be watched.
    ///
    /// Pass `followedChannels` when every channel's feed loads separately. A channel that failed to
    /// load then keeps the date of its own last check, and its videos aren't too old when it recovers.
    public func recordCheck(
        feed: [Video], source: String, followedChannels: Set<String>? = nil, now: Date = Date()
    ) -> [Video] {
        let feed = feed.filter { !$0.isUpcoming }
        guard !feed.isEmpty else { return [] }

        let isBaseline = state.source != source
        if isBaseline { state = State(source: source) }
        let known = Set(state.seenIDs)
        // Following a channel brings its older videos into the feed. They aren't news.
        let lastCheck = state.lastCheck ?? now
        let channelChecks = state.channelChecks ?? [:]

        remember(feed.map(\.id))
        state.lastCheck = now
        if let followedChannels {
            let loaded = Set(feed.compactMap(\.channelId)).map { ($0, now) }
            state.channelChecks = channelChecks.merging(loaded) { _, new in new }
                .filter { followedChannels.contains($0.key) }
        }
        persist()

        guard !isBaseline else { return [] }
        var returned = Set<String>()
        return feed.filter { video in
            !known.contains(video.id)
                && Self.isRecent(video, since: video.channelId.flatMap { channelChecks[$0] } ?? lastCheck)
                && returned.insert(video.id).inserted
        }
    }

    /// Whether the page after `page` can hold videos that are new since the last check.
    func mayHaveMore(after page: [Video], source: String) -> Bool {
        guard state.source == source, let lastCheck = state.lastCheck,
            let oldest = page.last(where: { !$0.isUpcoming })
        else { return false }
        return !state.seenIDs.contains(oldest.id) && Self.isRecent(oldest, since: lastCheck)
    }

    private static func isRecent(_ video: Video, since lastCheck: Date) -> Bool {
        guard let publishedAt = video.publishedAt else { return true }
        return publishedAt >= lastCheck.addingTimeInterval(-dateTolerance)
    }

    /// Records videos the user saw in the app, so they don't alert later.
    public func markSeen(_ ids: [String]) {
        guard state.source != nil, !Set(ids).isSubset(of: state.seenIDs) else { return }
        remember(ids)
        persist()
    }

    /// Forgets everything. The next check sets a new baseline.
    public func reset() {
        state = State()
        persist()
    }

    private func remember(_ ids: [String]) {
        var kept = Set<String>()
        let latest = ids.filter { kept.insert($0).inserted }
        let older = state.seenIDs.filter { !kept.contains($0) }
        state.seenIDs = latest + older.prefix(Self.retainedOldIDs)
    }
}
