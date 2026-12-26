import Foundation
import Testing

@testable import SmartTubeIOSCore

@Suite("New Video Alerts")
@MainActor
struct NewVideoAlertTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let account = NewVideoAlertChecker.Source.account(id: "a")

    private func makeStore(_ suite: String = "test-alerts-\(UUID().uuidString)") -> NewVideoAlertStore {
        NewVideoAlertStore(suiteName: suite)
    }

    private func makeVideo(
        _ id: String, hoursAgo: Double? = 1, upcoming: Bool = false, short: Bool = false, channel: String? = "UC1",
        progress: Double? = nil
    ) -> Video {
        Video(
            id: id, title: "Title \(id)", channelTitle: "Channel", channelId: channel,
            publishedAt: hoursAgo.map { now.addingTimeInterval(-$0 * 3_600) },
            isUpcoming: upcoming, isShort: short, watchProgress: progress)
    }

    private func check(
        _ store: NewVideoAlertStore, _ feed: [Video], source: String = "a", after: Double = 0
    ) async
        -> [String]
    {
        await store.recordCheck(feed: feed, source: source, now: now.addingTimeInterval(after)).map(\.id)
    }

    // MARK: Store

    @Test("A video whose alert failed is new again")
    func failedAlert() async {
        let store = makeStore()
        _ = await check(store, [makeVideo("old")])
        let days: Double = 24 * 3_600
        let feed = [makeVideo("new", hoursAgo: -24), makeVideo("old")]
        #expect(await check(store, feed, after: 4 * days) == ["new"])
        await store.retry(["new"])
        // Too old for an ordinary video by now.
        #expect(await check(store, feed, after: 4 * days + 60) == ["new"])
        #expect(await check(store, feed, after: 4 * days + 120).isEmpty)
    }

    @Test("The first check only sets the baseline")
    func baseline() async {
        let store = makeStore()
        #expect(await check(store, [makeVideo("a")]).isEmpty)
        #expect(await check(store, [makeVideo("b"), makeVideo("a")], after: 60) == ["b"])
        #expect(await check(store, [makeVideo("b"), makeVideo("a")], after: 120).isEmpty)
    }

    @Test("Seen videos survive a relaunch")
    func persistence() async {
        let suite = "test-alerts-\(UUID().uuidString)"
        _ = await check(makeStore(suite), [makeVideo("a")])
        #expect(await check(makeStore(suite), [makeVideo("b"), makeVideo("a")], after: 60) == ["b"])
    }

    @Test("Switching accounts sets a new baseline")
    func accountSwitch() async {
        let store = makeStore()
        _ = await check(store, [makeVideo("a")])
        #expect(await check(store, [makeVideo("b")], source: "other").isEmpty)
        #expect(await check(store, [makeVideo("c"), makeVideo("b")], source: "other") == ["c"])
    }

    @Test("An empty feed doesn't become the baseline")
    func emptyFeed() async {
        let store = makeStore()
        #expect(await check(store, []).isEmpty)
        #expect(await check(store, [makeVideo("a")]).isEmpty)
    }

    @Test("Older videos of a newly followed channel don't alert")
    func oldVideos() async {
        let store = makeStore()
        _ = await check(store, [makeVideo("a")])
        let feed = [makeVideo("old", hoursAgo: 72), makeVideo("live", hoursAgo: nil), makeVideo("new", hoursAgo: 2)]
        #expect(await check(store, feed) == ["live", "new"])
    }

    @Test("After a long gap, everything since the last check alerts")
    func longGap() async {
        let store = makeStore()
        _ = await check(store, [makeVideo("a")])
        let threeDays: Double = 72 * 3_600
        #expect(await check(store, [makeVideo("b", hoursAgo: -10)], after: threeDays) == ["b"])
    }

    @Test("A scheduled video alerts once it is out")
    func upcoming() async {
        let store = makeStore()
        _ = await check(store, [makeVideo("a"), makeVideo("p", upcoming: true)])
        #expect(await check(store, [makeVideo("p", upcoming: true), makeVideo("a")]).isEmpty)
        #expect(await check(store, [makeVideo("p", hoursAgo: nil), makeVideo("a")]) == ["p"])
    }

    @Test("Videos seen in the app don't alert")
    func markSeen() async {
        let store = makeStore()
        await store.markSeen(["x"])  // ignored: no baseline yet
        _ = await check(store, [makeVideo("a")])
        await store.markSeen(["b"])
        #expect(await check(store, [makeVideo("c"), makeVideo("b"), makeVideo("x")]) == ["c", "x"])
    }

    @Test("The list of seen videos stays bounded")
    func boundedHistory() async {
        let store = makeStore()
        _ = await check(store, (0..<2_500).map { makeVideo("v\($0)") })
        _ = await check(store, [makeVideo("new")])
        #expect(await store.encodedValue().seenIDs.count == NewVideoAlertStore.retainedOldIDs + 1)
    }

    @Test("A followed channel that failed to load for days still alerts for what it missed")
    func failedChannel() async {
        let store = makeStore()
        let both: Set = ["UC1", "UC2"]
        let day: Double = 24 * 3_600
        func check(_ feed: [Video], day number: Double) async -> [String] {
            await store.recordCheck(
                feed: feed, source: "local", followedChannels: both, now: now.addingTimeInterval(number * day)
            ).map(\.id)
        }
        _ = await check([makeVideo("a"), makeVideo("b", channel: "UC2")], day: 0)
        #expect(await check([makeVideo("a")], day: 3).isEmpty)
        let missed = makeVideo("missed", hoursAgo: -12, channel: "UC2")
        let old = makeVideo("old", hoursAgo: 72, channel: "UC2")
        #expect(await check([makeVideo("a"), missed, old], day: 4) == ["missed"])
    }

    @Test("A channel that fails its first check still alerts for what it missed")
    func failedFirstCheck() async {
        let store = makeStore()
        let day: Double = 24 * 3_600
        for number in [0, 3] {
            _ = await store.recordCheck(
                feed: [makeVideo("a")], source: "local", followedChannels: ["UC1", "UC2"],
                now: now.addingTimeInterval(Double(number) * day))
        }
        let videos = await store.recordCheck(
            feed: [makeVideo("missed", hoursAgo: -12, channel: "UC2")], source: "local",
            followedChannels: ["UC1", "UC2"], now: now.addingTimeInterval(4 * day))
        #expect(videos.map(\.id) == ["missed"])
    }

    @Test("A feed with only scheduled videos is a baseline too")
    func scheduledOnlyBaseline() async {
        let store = makeStore()
        #expect(await check(store, [makeVideo("p", upcoming: true)]).isEmpty)
        #expect(await check(store, [makeVideo("p", hoursAgo: nil)]) == ["p"])
    }

    // MARK: Checker

    @Test("A check follows the feed until a page has no news")
    func pagination() async throws {
        let api = MockInnerTubeAPI()
        let checker = makeChecker()
        let filter = NewVideoAlertFilter(AppSettings())
        api.subscriptionsResult = VideoGroup(title: "Subs", videos: [makeVideo("base")], nextPageToken: "p2")
        // The baseline covers the later pages too.
        api.subscriptionsMoreHandler = { token in
            token == "p2"
                ? VideoGroup(title: "Subs", videos: [self.makeVideo("base2")], nextPageToken: "p3")
                : VideoGroup(title: "Subs", videos: [self.makeVideo("old", hoursAgo: 72)], nextPageToken: "p4")
        }
        #expect(try await checker.check(source: account, api: api, filter: filter, now: now).isEmpty)

        // A later page that fails to load leaves everything for the next check.
        // The known video at the end doesn't stop it, because the feed isn't in date order.
        let first = [makeVideo("n1"), makeVideo("base")]
        api.subscriptionsResult = VideoGroup(title: "Subs", videos: first, nextPageToken: "p2")
        api.subscriptionsMoreHandler = { _ in throw URLError(.timedOut) }
        await #expect(throws: URLError.self) {
            try await checker.check(source: account, api: api, filter: filter, now: now)
        }

        var tokens: [String] = []
        api.subscriptionsMoreHandler = { token in
            tokens.append(token)
            let videos = token == "p2" ? ["n2", "base2"] : ["base2"]
            return VideoGroup(
                title: "Subs", videos: videos.map { self.makeVideo($0) }, nextPageToken: "p\(tokens.count + 2)")
        }
        let videos = try await checker.check(source: account, api: api, filter: filter, now: now)
        #expect(videos.map(\.id) == ["n1", "n2"])
        #expect(tokens == ["p2", "p3"])
    }

    @Test("Videos in this device's watch history don't alert")
    func watchedHere() {
        let filter = NewVideoAlertFilter(AppSettings(), watchedIDs: ["seen"])
        #expect(!filter.allows(makeVideo("seen")))
        #expect(filter.allows(makeVideo("other")))
    }

    private func makeChecker() -> NewVideoAlertChecker {
        NewVideoAlertChecker(
            store: makeStore(), localStore: LocalSubscriptionStore(suiteName: "test-alerts-\(UUID().uuidString)"),
            localFeed: LocalSubscriptionFeedService())
    }

    private func newVideos(_ videos: [Video], settings: AppSettings) async throws -> [String] {
        let api = MockInnerTubeAPI()
        let checker = makeChecker()
        api.subscriptionsResult = VideoGroup(title: "Subs", videos: [makeVideo("base")])
        _ = try await checker.check(source: account, api: api, filter: NewVideoAlertFilter(settings), now: now)
        api.subscriptionsResult = VideoGroup(title: "Subs", videos: videos)
        return try await checker.check(source: account, api: api, filter: NewVideoAlertFilter(settings), now: now).map(
            \.id)
    }

    @Test("Muted and blocked channels, Shorts and started videos are left out")
    func filters() async throws {
        var settings = AppSettings()
        settings.newVideoAlertsMutedChannels = ["UCmuted": "Muted"]
        settings.blockedChannels = ["UCblocked": "Blocked"]
        let videos = [
            makeVideo("ok"), makeVideo("muted", channel: "UCmuted"), makeVideo("blocked", channel: "UCblocked"),
            makeVideo("short", short: true), makeVideo("started", progress: 0.4),
        ]
        #expect(try await newVideos(videos, settings: settings) == ["ok"])
    }

    @Test("A muted channel is recognised by name when the feed has no channel ID")
    func mutedByName() async throws {
        var settings = AppSettings()
        settings.newVideoAlertsMutedChannels = ["UC1": "Channel"]
        #expect(try await newVideos([makeVideo("v", channel: nil)], settings: settings).isEmpty)
    }

    @Test("Shorts alert only when included and not hidden")
    func shorts() async throws {
        var settings = AppSettings()
        settings.newVideoAlertsIncludeShorts = true
        #expect(try await newVideos([makeVideo("s", short: true)], settings: settings) == ["s"])
        settings.hideShorts = true
        #expect(try await newVideos([makeVideo("s", short: true)], settings: settings).isEmpty)
    }

    @Test("A failed fetch throws and keeps the baseline")
    func failedFetch() async throws {
        let api = MockInnerTubeAPI()
        let checker = makeChecker()
        api.subscriptionsResult = VideoGroup(title: "Subs", videos: [makeVideo("a")])
        _ = try await checker.check(source: account, api: api, filter: NewVideoAlertFilter(AppSettings()), now: now)
        api.errorToThrow = URLError(.notConnectedToInternet)
        await #expect(throws: URLError.self) {
            try await checker.check(source: account, api: api, filter: NewVideoAlertFilter(AppSettings()), now: now)
        }
        api.errorToThrow = nil
        api.subscriptionsResult = VideoGroup(title: "Subs", videos: [makeVideo("b"), makeVideo("a")])
        let videos = try await checker.check(
            source: account, api: api, filter: NewVideoAlertFilter(AppSettings()), now: now)
        #expect(videos.map(\.id) == ["b"])
    }

    // MARK: Content

    @Test("Each alert names the channel and opens its video")
    func content() throws {
        var video = makeVideo("abc")
        let alert = try #require(NewVideoAlertContent.alerts(for: [video]).first)
        #expect(alert.title == "Channel")
        #expect(alert.body == "Title abc")
        #expect(alert.route == .video(id: "abc"))
        #expect(alert.threadID == "UC1")
        video.isLive = true
        #expect(NewVideoAlertContent.alerts(for: [video]).first?.body == "Live now: Title abc")
    }

    @Test("Many new videos share one summary alert")
    func summary() {
        let five = (0..<5).map { makeVideo("v\($0)") }
        #expect(NewVideoAlertContent.alerts(for: five).count == 5)
        let alerts = NewVideoAlertContent.alerts(for: five + [makeVideo("v5"), makeVideo("v6")])
        #expect(alerts.count == 6)
        #expect(alerts.last?.body == "2 more new videos")
        #expect(alerts.last?.route == .section(.subscriptions))
    }

    // MARK: Settings

    @Test("Settings round-trip, and older settings leave alerts off")
    func settings() throws {
        var settings = AppSettings()
        settings.newVideoAlertsEnabled = true
        settings.newVideoAlertsIncludeShorts = true
        settings.newVideoAlertsMutedChannels = ["UC1": "Channel"]
        let decoded = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings))
        #expect(decoded.newVideoAlertsEnabled)
        #expect(decoded.newVideoAlertsIncludeShorts)
        #expect(decoded.newVideoAlertsMutedChannels == ["UC1": "Channel"])
        #expect(try !JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8)).newVideoAlertsEnabled)
    }
}
