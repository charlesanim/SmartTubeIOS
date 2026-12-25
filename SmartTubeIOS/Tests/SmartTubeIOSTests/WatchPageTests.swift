import CoreGraphics
import Foundation
import Testing

@testable import SmartTubeIOS
@testable import SmartTubeIOSCore

// MARK: - Parsing

@Suite("Watch page parsing")
struct WatchPageParsingTests {
    private let api = InnerTubeAPI()

    private func json(_ text: String) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    /// Cut down from a WEB `/next` response of December 2026.
    private func lockup(type: String = "LOCKUP_CONTENT_TYPE_VIDEO", badge: String) throws -> [String: Any] {
        try json(
            """
            {"contentId": "abc", "contentType": "\(type)",
             "contentImage": {"thumbnailViewModel": {"image": {"sources": []}, "overlays": [
               {"thumbnailBottomOverlayViewModel": {"badges": [{"thumbnailBadgeViewModel": \(badge)}]}}]}},
             "metadata": {"lockupMetadataViewModel": {
               "title": {"content": "A title"},
               "image": {"decoratedAvatarViewModel": {
                 "avatar": {"avatarViewModel": {"image": {"sources": [{"url": "https://example.com/a.jpg"}]}}},
                 "rendererContext": {"commandContext": {"onTap": {"innertubeCommand": {
                   "browseEndpoint": {"browseId": "UC1", "canonicalBaseUrl": "/@one"}}}}}}},
               "metadata": {"contentMetadataViewModel": {"metadataRows": [
                 {"metadataParts": [{"text": {"content": "Channel"}}]},
                 {"metadataParts": [
                   {"text": {"content": "5.3M"}, "accessibilityLabel": "5.3 million views"},
                   {"text": {"content": "1y ago"}, "accessibilityLabel": "1 year ago"}]}]}}}},
             "rendererContext": {"commandContext": {"onTap": {"innertubeCommand": {
               "watchEndpoint": {"videoId": "abc"}}}}}}
            """)
    }

    @Test("A related lockup becomes a complete video")
    func relatedLockup() async throws {
        let item = try lockup(badge: #"{"text": "10:21", "badgeStyle": "THUMBNAIL_OVERLAY_BADGE_STYLE_DEFAULT"}"#)
        let video = try #require(await api.parseRelatedLockup(item))
        #expect(video.id == "abc")
        #expect(video.title == "A title")
        #expect(video.channelTitle == "Channel")
        #expect(video.channelId == "UC1")
        #expect(video.channelAvatarURL == URL(string: "https://example.com/a.jpg"))
        #expect(video.duration == 621)
        #expect(video.viewCount == 5_300_000)
        #expect(video.publishedTimeText == "1 year ago")
        #expect(!video.isLive)
    }

    @Test("A live lockup is marked live")
    func liveLockup() async throws {
        let item = try lockup(badge: #"{"text": "LIVE", "badgeStyle": "THUMBNAIL_OVERLAY_BADGE_STYLE_LIVE"}"#)
        let video = try #require(await api.parseRelatedLockup(item))
        #expect(video.isLive)
        #expect(video.duration == nil)
    }

    @Test("Mixes are left out")
    func mixIsSkipped() async throws {
        let item = try lockup(type: "LOCKUP_CONTENT_TYPE_PLAYLIST", badge: "{}")
        #expect(await api.parseRelatedLockup(item) == nil)
    }

    @Test("Channel and counts are read from the response")
    func pageInfo() async throws {
        let response = try json(
            """
            {"contents": [
               {"videoPrimaryInfoRenderer": {
                 "viewCount": {"videoViewCountRenderer": {
                   "viewCount": {"simpleText": "23,721,817 views"}, "shortViewCount": {"simpleText": "23M views"}}},
                 "relativeDateText": {"simpleText": "12 years ago"}}},
               {"videoSecondaryInfoRenderer": {"owner": {"videoOwnerRenderer": {
                 "thumbnail": {"thumbnails": [{"url": "https://example.com/s"}, {"url": "https://example.com/l"}]},
                 "title": {"runs": [{"text": "Blender", "navigationEndpoint": {"browseEndpoint": {
                   "browseId": "UC2", "canonicalBaseUrl": "/@BlenderOfficial"}}}]}}}}}],
             "engagementPanels": [{"engagementPanelSectionListRenderer": {
               "panelIdentifier": "engagement-panel-comments-section",
               "header": {"engagementPanelTitleHeaderRenderer": {"contextualInfo": {"runs": [{"text": "5.2K"}]}}}}}]}
            """)
        let page = await api.parseWatchPageInfo(from: response)
        #expect(
            page
                == WatchPageInfo(
                    channelId: "UC2", channelHandle: "@BlenderOfficial",
                    channelAvatarURL: URL(string: "https://example.com/l"), viewsText: "23M views",
                    ageText: "12 years ago", commentCountText: "5.2K"))
    }

    @Test("Only the button of the video's own channel counts")
    func subscribed() async throws {
        // Only read, one call after the other.
        nonisolated(unsafe) let response = try json(
            """
            {"items": [{"subscribeButtonRenderer": {"channelId": "other", "subscribed": false}},
                       {"subscribeButtonRenderer": {"channelId": "UC2", "subscribed": true}}]}
            """)
        #expect(await api.parseIsSubscribed(from: response, channelId: "UC2") == true)
        #expect(await api.parseIsSubscribed(from: response, channelId: "UC3") == nil)
        #expect(await api.parseIsSubscribed(from: [:], channelId: "UC2") == nil)
    }

    @Test("Entries cached before the watch page existed still load")
    func oldCacheEntry() throws {
        let old = Data(#"{"relatedVideos": [], "likeStatus": {"none": {}}, "chapters": []}"#.utf8)
        #expect(try JSONDecoder().decode(NextInfo.self, from: old).watchPage == nil)
    }
}

// MARK: - Subscribing

private actor FakeSubscriptions: ChannelSubscribing {
    private(set) var requests: [Bool] = []
    private let fails: Bool

    init(fails: Bool = false) { self.fails = fails }

    func setSubscribed(_ subscribed: Bool, channelId: String) throws {
        requests.append(subscribed)
        if fails { throw URLError(.timedOut) }
    }
}

@MainActor
@Suite("SubscriptionController")
struct SubscriptionControllerTests {
    private let channel = LocalChannel(id: "UC1", title: "One")

    private func makeController(_ service: FakeSubscriptions) -> SubscriptionController {
        SubscriptionController(service: service, localStore: LocalSubscriptionStore(suiteName: UUID().uuidString))
    }

    @Test("Signed in, a tap changes the account and outlives a stale answer")
    func subscribesOnYouTube() async {
        let service = FakeSubscriptions()
        let controller = makeController(service)
        await controller.show(channelId: "UC1", reported: false, isSignedIn: true)
        controller.toggle(channel, isSignedIn: true)
        #expect(controller.isSubscribed == true)
        await controller.changeTask?.value
        #expect(await service.requests == [true])

        await controller.show(channelId: "UC1", reported: false, isSignedIn: true)
        #expect(controller.isSubscribed == true)
        controller.accountChanged()
        await controller.show(channelId: "UC1", reported: false, isSignedIn: true)
        #expect(controller.isSubscribed == false)
    }

    @Test("A refused change is taken back")
    func rollsBack() async {
        let controller = makeController(FakeSubscriptions(fails: true))
        await controller.show(channelId: "UC1", reported: true, isSignedIn: true)
        controller.toggle(channel, isSignedIn: true)
        #expect(controller.isSubscribed == false)
        await controller.changeTask?.value
        #expect(controller.isSubscribed == true)
    }

    @Test("Signed out, the channel is followed on this device only")
    func followsLocally() async {
        let service = FakeSubscriptions()
        let controller = makeController(service)
        await controller.show(channelId: "UC1", reported: nil, isSignedIn: false)
        #expect(controller.isSubscribed == false)
        controller.toggle(channel, isSignedIn: false)
        await controller.changeTask?.value
        await controller.show(channelId: "UC1", reported: nil, isSignedIn: false)
        #expect(controller.isSubscribed == true)
        #expect(await service.requests.isEmpty)
    }

    @Test("Without an answer from YouTube there is nothing to tap")
    func unknownState() async {
        let service = FakeSubscriptions()
        let controller = makeController(service)
        await controller.show(channelId: "UC1", reported: nil, isSignedIn: true)
        #expect(controller.isSubscribed == nil)
        controller.toggle(channel, isSignedIn: true)
        #expect(controller.changeTask == nil)
    }
}

// MARK: - Layout

@Suite("WatchPageLayout")
struct WatchPageLayoutTests {
    private let page = CGSize(width: 400, height: 800)

    @Test("Wide videos get 16:9, taller ones more, up to a limit")
    func videoHeight() {
        #expect(WatchPageLayout.videoHeight(pageSize: page, videoAspect: nil) == 225)
        #expect(WatchPageLayout.videoHeight(pageSize: page, videoAspect: 21.0 / 9) == 225)
        #expect(WatchPageLayout.videoHeight(pageSize: page, videoAspect: 1) == 400)
        #expect(WatchPageLayout.videoHeight(pageSize: page, videoAspect: 9.0 / 16) == 480)
    }
}
