import Foundation
import Testing

@testable import SmartTubeIOSCore

// MARK: - Response builders
//
// Shapes taken from real youtubei/v1/browse answers to the WEB client (December 2026), cut down to
// the fields that are read.

private func continuation(_ token: String) -> [String: Any] {
    ["continuationItemRenderer": ["continuationEndpoint": ["continuationCommand": ["token": token]]]]
}

private func tab(
    _ params: String, selected: Bool = false, content: [String: Any]? = nil, expandable: Bool = false
) -> [String: Any] {
    var renderer: [String: Any] = ["endpoint": ["browseEndpoint": ["params": params]], "selected": selected]
    renderer["content"] = content
    return [expandable ? "expandableTabRenderer" : "tabRenderer": renderer]
}

private func channelResponse(_ tabs: [[String: Any]]) -> [String: Any] {
    [
        "contents": ["twoColumnBrowseResultsRenderer": ["tabs": tabs]],
        // The "about" panel's token, which is not the tab's next page.
        "header": ["pageHeaderRenderer": ["content": [continuation("about_panel_token")]]],
    ]
}

private let homeParams = "EghmZWF0dXJlZPIGBAoCMgA%3D"
private let liveParams = "EgdzdHJlYW1z8gYECgJ6AA%3D%3D"
private let playlistsParams = "EglwbGF5bGlzdHPyBgoKCEIGCgIQaCIA"
private let postsParams = "EgVwb3N0c_IGBAoCSgA%3D"
private let searchParams = "EgZzZWFyY2jyBgQKAloA"

private func videoLockup(
    id: String, title: String, badge: String, style: String = "DEFAULT", rows: [[String]]
) -> [String: Any] {
    [
        "lockupViewModel": [
            "contentId": id,
            "contentImage": [
                "thumbnailViewModel": [
                    "image": ["sources": [["url": "https://i.ytimg.com/vi/\(id)/hq720.jpg", "width": 720]]],
                    "overlays": [
                        [
                            "thumbnailBottomOverlayViewModel": [
                                "badges": [
                                    [
                                        "thumbnailBadgeViewModel": [
                                            "text": badge, "badgeStyle": "THUMBNAIL_OVERLAY_BADGE_STYLE_\(style)",
                                        ]
                                    ]
                                ]
                            ]
                        ]
                    ],
                ]
            ],
            "metadata": [
                "lockupMetadataViewModel": [
                    "title": ["content": title],
                    "metadata": [
                        "contentMetadataViewModel": [
                            "metadataRows": rows.map { row in
                                ["metadataParts": row.map { ["text": ["content": $0]] }]
                            }
                        ]
                    ],
                ]
            ],
            "rendererContext": [
                "commandContext": ["onTap": ["innertubeCommand": ["watchEndpoint": ["videoId": id]]]]
            ],
        ]
    ]
}

private func post(
    id: String, runs: [[String: Any]] = [["text": "Hello"]], attachment: [String: Any]? = nil
) -> [String: Any] {
    var renderer: [String: Any] = [
        "postId": id,
        "authorText": ["runs": [["text": "Lofi Girl"]]],
        "authorThumbnail": ["thumbnails": [["url": "//yt3.googleusercontent.com/a=s76", "width": 76, "height": 76]]],
        "contentText": ["runs": runs],
        "publishedTimeText": ["runs": [["text": "2 days ago"]]],
        "voteCount": ["simpleText": "12K"],
        "actionButtons": [
            "commentActionButtonsRenderer": ["replyButton": ["buttonRenderer": ["text": ["simpleText": "1K"]]]]
        ],
    ]
    renderer["backstageAttachment"] = attachment
    return ["backstagePostThreadRenderer": ["post": ["backstagePostRenderer": renderer]]]
}

private func image(_ name: String, width: Int = 640, height: Int = 320) -> [String: Any] {
    [
        "backstageImageRenderer": [
            "image": [
                "thumbnails": [
                    ["url": "https://yt3.ggpht.com/\(name)=s288", "width": 288, "height": 144],
                    ["url": "https://yt3.ggpht.com/\(name)=s640", "width": width, "height": height],
                ]
            ]
        ]
    ]
}

// MARK: - Tab selection

@Suite("Channel tab responses")
struct ChannelTabResponseTests {

    @Test("Only the open tab's content is used, not the header's continuation tokens")
    func contentIsScopedToSelectedTab() throws {
        let json = channelResponse([
            tab(homeParams),
            tab(liveParams, selected: true, content: ["richGridRenderer": ["contents": [continuation("live_p2")]]]),
        ])
        let content = try #require(InnerTubeAPI.channelTabContent(in: json, expecting: .live))
        #expect(InnerTubeAPI.findContinuationToken(in: content) == "live_p2")
    }

    @Test("A tab without more pages has no continuation, although the header has one")
    func lastPageHasNoContinuation() throws {
        let json = channelResponse([
            tab(liveParams, selected: true, content: ["richGridRenderer": ["contents": [[String: Any]]()]])
        ])
        let content = try #require(InnerTubeAPI.channelTabContent(in: json))
        #expect(InnerTubeAPI.findContinuationToken(in: content) == nil)
    }

    @Test("Home sent in place of a missing tab is not mistaken for that tab")
    func missingTabIsNil() {
        let json = channelResponse([tab(homeParams, selected: true, content: ["sectionListRenderer": [String: Any]()])])
        #expect(InnerTubeAPI.channelTabContent(in: json, expecting: .live) == nil)
        #expect(InnerTubeAPI.channelTabContent(in: json) != nil)
    }

    @Test("A later page is read from the received actions")
    func continuationPage() throws {
        let json: [String: Any] = [
            "onResponseReceivedEndpoints": [
                ["appendContinuationItemsAction": ["continuationItems": [post(id: "p1"), continuation("posts_p3")]]]
            ]
        ]
        let content = try #require(InnerTubeAPI.channelTabContent(in: json, expecting: .posts))
        #expect(InnerTubeAPI.findContinuationToken(in: content) == "posts_p3")
    }

    @Test("The channel's tabs are recognised by their params")
    func availableTabs() {
        let json = channelResponse([
            tab(homeParams, selected: true), tab(playlistsParams), tab(postsParams),
            tab(searchParams, expandable: true),
        ])
        #expect(InnerTubeAPI.availableChannelTabs(in: json) == [.playlists, .posts, .search])
        #expect(InnerTubeAPI.availableChannelTabs(in: [:]) == nil)
    }

    @Test("The params the app sends name the tab they ask for", arguments: ChannelTab.allCases)
    func paramsRoundTrip(tab: ChannelTab) {
        #expect(ChannelTab(params: tab.params) == tab)
    }
}

// MARK: - Parsers

@Suite("Channel tab parsers")
struct ChannelTabParserTests {
    private let api = InnerTubeAPI()

    @Test("A past stream has its duration, views and date, and no channel name")
    func pastStream() async throws {
        let json = videoLockup(
            id: "v1", title: "Past", badge: "41:41", rows: [["948K views", "Streamed 9 years ago"]])
        let videos = try await api.parseVideoGroupForTesting(json, title: nil).videos
        let video = try #require(videos.first)
        #expect(video.duration == 2_501)  // 41:41
        #expect(video.viewCount == 948_000)
        #expect(video.publishedAt != nil)
        #expect(video.channelTitle.isEmpty, "The only row has the views, not the channel")
        #expect(video.thumbnailURL?.lastPathComponent == "hq720.jpg")
        #expect(!video.isLive)
    }

    @Test("A stream that is on now is live")
    func liveStream() async throws {
        let json = videoLockup(id: "v1", title: "Now", badge: "LIVE", style: "LIVE", rows: [["2.5K watching"]])
        let videos = try await api.parseVideoGroupForTesting(json, title: nil).videos
        let video = try #require(videos.first)
        #expect(video.isLive)
        #expect(video.duration == nil)
        #expect(video.viewCount == 2_500)
    }

    @Test("A scheduled stream is upcoming, and those waiting are not views")
    func upcomingStream() async throws {
        let json = videoLockup(
            id: "v1", title: "Soon", badge: "Upcoming",
            rows: [["13 waiting", "Scheduled for 12/28/26, 3:00\u{202F}AM"]])
        let videos = try await api.parseVideoGroupForTesting(json, title: nil).videos
        let video = try #require(videos.first)
        #expect(video.isUpcoming)
        #expect(video.publishedAt != nil)
        #expect(video.viewCount == nil)
    }

    @Test("Elsewhere the first row is still the channel")
    func channelRow() async throws {
        let json = videoLockup(
            id: "v1", title: "Home", badge: "1:00", rows: [["Some Channel"], ["10K views", "2 days ago"]])
        let videos = try await api.parseVideoGroupForTesting(json, title: nil).videos
        let video = try #require(videos.first)
        #expect(video.channelTitle == "Some Channel")
        #expect(video.viewCount == 10_000)
    }

    @Test("Playlists are read from collection lockups, and videos are not playlists")
    func playlists() async throws {
        let playlist: [String: Any] = [
            "lockupViewModel": [
                "contentId": "PLabc",
                "contentImage": [
                    "collectionThumbnailViewModel": [
                        "primaryThumbnail": [
                            "thumbnailViewModel": [
                                "image": ["sources": [["url": "https://i.ytimg.com/vi/x/hqdefault.jpg"]]],
                                "overlays": [
                                    [
                                        "thumbnailOverlayBadgeViewModel": [
                                            "thumbnailBadges": [["thumbnailBadgeViewModel": ["text": "1,198 videos"]]]
                                        ]
                                    ]
                                ],
                            ]
                        ]
                    ]
                ],
                "metadata": ["lockupMetadataViewModel": ["title": ["content": "lofi rain"]]],
            ]
        ]
        let video = videoLockup(id: "v1", title: "Not a playlist", badge: "1:00", rows: [["1 view"]])
        let parsed = try await api.parsePlaylistsForTesting(["items": [playlist, video]])
        #expect(parsed.map(\.id) == ["PLabc"])
        #expect(parsed.first?.title == "lofi rain")
        #expect(parsed.first?.videoCount == 1_198)
        #expect(parsed.first?.thumbnailURL != nil)
    }

    @Test("A post has its author, text, date and counts")
    func postBasics() async throws {
        let posts = await api.parseChannelPosts(from: ["contents": [post(id: "Ugk1")]])
        let post = try #require(posts.first)
        #expect(post.id == "Ugk1")
        #expect(post.authorName == "Lofi Girl")
        #expect(post.authorAvatarURL?.scheme == "https")
        #expect(post.text.map(\.text) == ["Hello"])
        #expect(post.publishedText == "2 days ago")
        #expect(post.likeCount == "12K")
        #expect(post.commentCount == "1K")
        #expect(post.url?.absoluteString == "https://www.youtube.com/post/Ugk1")
    }

    @Test("Links lead to the real address, and only web addresses are followed")
    func postLinks() async throws {
        func link(_ url: String) -> [String: Any] {
            ["text": "link", "navigationEndpoint": ["urlEndpoint": ["url": url]]]
        }
        let runs: [[String: Any]] = [
            link("https://www.youtube.com/redirect?event=backstage_event&q=https%3A%2F%2Fvote.example.com%2Fa%3Fb%3D1"),
            link("https://example.com"),
            link("javascript:alert(1)"),
            ["text": "video", "navigationEndpoint": ["watchEndpoint": ["videoId": "abc"]]],
        ]
        let posts = await api.parseChannelPosts(from: ["contents": [post(id: "p", runs: runs)]])
        let post = try #require(posts.first)
        #expect(
            post.text.map { $0.url?.absoluteString } == [
                "https://vote.example.com/a?b=1", "https://example.com", nil, "https://www.youtube.com/watch?v=abc",
            ])
    }

    @Test("Images, polls and shared posts are read")
    func postAttachments() async throws {
        let gallery: [String: Any] = ["postMultiImageRenderer": ["images": [image("a"), image("b", width: 320)]]]
        let poll: [String: Any] = [
            "pollRenderer": [
                "choices": [["text": ["runs": [["text": "24th"]]]], ["text": ["runs": [["text": "25th"]]]]],
                "totalVotes": ["simpleText": "18K votes"],
            ]
        ]
        let original = (post(id: "original", attachment: image("c"))["backstagePostThreadRenderer"] as? [String: Any])?[
            "post"]
        let shared: [String: Any] = [
            "sharedPostRenderer": [
                "postId": "shared", "displayName": ["runs": [["text": "Sharer"]]],
                "content": ["runs": [["text": "Look"]]], "originalPost": original as Any,
            ]
        ]
        let posts = await api.parseChannelPosts(from: [
            "contents": [
                post(id: "one", attachment: image("a")), post(id: "many", attachment: gallery),
                post(id: "poll", attachment: poll), shared,
            ]
        ])
        #expect(posts.map(\.id) == ["one", "many", "poll", "shared"])
        #expect(posts[0].images.map(\.aspectRatio) == [2])
        #expect(posts[1].images.count == 2)
        #expect(posts[2].poll?.choices == ["24th", "25th"])
        #expect(posts[2].poll?.totalVotes == "18K votes")
        #expect(posts[3].authorName == "Sharer")
        #expect(posts[3].text.map(\.text).joined() == "Look\n\nLofi Girl: Hello")
        #expect(posts[3].images.count == 1)
    }
}

// MARK: - ChannelTabsViewModel

private actor FakeChannelTabs: ChannelTabsFetching {
    struct Failure: Error {}

    private(set) var calls: [String] = []
    private var livePages: [String?: ChannelPage<Video>] = [:]
    private var failing = false

    func setLive(_ page: ChannelPage<Video>, for token: String?) { livePages[token] = page }
    func setFailing(_ value: Bool) { failing = value }

    func fetchChannelLive(channelId: String, continuationToken: String?) throws -> ChannelPage<Video> {
        calls.append("live \(channelId) \(continuationToken ?? "first")")
        if failing { throw Failure() }
        return livePages[continuationToken] ?? ChannelPage()
    }

    func fetchChannelPlaylists(channelId: String, continuationToken: String?) throws -> ChannelPage<PlaylistInfo> {
        calls.append("playlists \(channelId)")
        return ChannelPage(items: [PlaylistInfo(id: "PL1", title: "One")])
    }

    func fetchChannelPosts(channelId: String, continuationToken: String?) throws -> ChannelPage<ChannelPost> {
        calls.append("posts \(channelId)")
        return ChannelPage()
    }

    func searchChannel(
        channelId: String, query: String, continuationToken: String?
    ) throws -> ChannelPage<Video> {
        calls.append("search \(channelId) \(query)")
        if query == "shorts" {
            let id = continuationToken ?? "short"
            return ChannelPage(
                items: [Video(id: id, title: id, channelTitle: "", isShort: continuationToken == nil)],
                nextPageToken: continuationToken == nil ? "long" : nil)
        }
        return ChannelPage(items: [Video(id: "hit-\(query)", title: query, channelTitle: "")])
    }
}

@Suite("ChannelTabsViewModel")
@MainActor
struct ChannelTabsViewModelTests {
    private let api = FakeChannelTabs()
    private let channel = Channel(id: "UC1", title: "One")

    private func video(_ id: String) -> Video { Video(id: id, title: id, channelTitle: "") }

    @Test("Live pages until YouTube has no more, without repeating a video")
    func livePaging() async {
        await api.setLive(ChannelPage(items: [video("a"), video("b")], nextPageToken: "p2"), for: nil)
        await api.setLive(ChannelPage(items: [video("b"), video("c")]), for: "p2")
        let vm = ChannelTabsViewModel(api: api)
        vm.show(channel)

        await vm.load(.live)
        await vm.loadMore(.live)
        await vm.loadMore(.live)

        #expect(vm.live.items.map(\.id) == ["a", "b", "c"])
        #expect(vm.live.items.allSatisfy { $0.channelTitle == "One" && $0.channelId == "UC1" })
        #expect(await api.calls == ["live UC1 first", "live UC1 p2"])
    }

    @Test("A loaded tab stays for the same channel and goes for another one")
    func keepsListsForSameChannel() async {
        let vm = ChannelTabsViewModel(api: api)
        vm.show(channel)
        await vm.load(.playlists)
        vm.show(channel)
        await vm.load(.playlists)
        #expect(await api.calls == ["playlists UC1"])

        vm.show(Channel(id: "UC2", title: "Two"))
        #expect(vm.playlists.items.isEmpty)
        await vm.load(.playlists)
        #expect(await api.calls == ["playlists UC1", "playlists UC2"])
    }

    @Test("A failure is reported, and loading again recovers")
    func failureAndRetry() async {
        await api.setFailing(true)
        let vm = ChannelTabsViewModel(api: api)
        vm.show(channel)
        await vm.load(.live)
        #expect(vm.live.error != nil)
        #expect(!vm.live.hasLoaded)

        await api.setFailing(false)
        await api.setLive(ChannelPage(items: [video("a")]), for: nil)
        await vm.load(.live)
        #expect(vm.live.error == nil)
        #expect(vm.live.items.map(\.id) == ["a"])
    }

    @Test("A page with only hidden Shorts is skipped")
    func searchWithoutShorts() async {
        let vm = ChannelTabsViewModel(api: api)
        vm.show(channel)
        await vm.search("shorts")
        #expect(vm.searchResults.items.map(\.id) == ["short"])
        vm.hidesShorts = true
        await vm.search("shorts")
        #expect(vm.searchResults.items.map(\.id) == ["long"])
    }

    @Test("A new search replaces the last one, and an empty one ends it")
    func search() async {
        let vm = ChannelTabsViewModel(api: api)
        vm.show(channel)
        await vm.search("  cats ")
        #expect(vm.searchQuery == "cats")
        #expect(vm.searchResults.items.map(\.id) == ["hit-cats"])

        await vm.search("dogs")
        #expect(vm.searchResults.items.map(\.id) == ["hit-dogs"])

        await vm.search("   ")
        #expect(vm.searchQuery.isEmpty)
        #expect(vm.searchResults.items.isEmpty)
        #expect(await api.calls == ["search UC1 cats", "search UC1 dogs"])
    }
}
