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
    public func recordCheck(feed: [Video], source: String, now: Date = Date()) -> [Video] {
        let feed = feed.filter { !$0.isUpcoming }
        guard !feed.isEmpty else { return [] }

        let isBaseline = state.source != source
        if isBaseline { state = State(source: source) }
        let known = Set(state.seenIDs)
        // Following a channel brings its older videos into the feed. They aren't news.
        let cutoff = (state.lastCheck ?? now).addingTimeInterval(-Self.dateTolerance)

        remember(feed.map(\.id))
        state.lastCheck = now
        persist()

        guard !isBaseline else { return [] }
        var returned = Set<String>()
        return feed.filter { video in
            !known.contains(video.id)
                && (video.publishedAt.map { $0 >= cutoff } ?? true)
                && returned.insert(video.id).inserted
        }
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
