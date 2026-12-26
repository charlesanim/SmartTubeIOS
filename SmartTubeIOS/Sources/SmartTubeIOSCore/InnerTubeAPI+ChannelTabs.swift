import Foundation
import os

private let tubeLog = Logger(subsystem: appSubsystem, category: "InnerTube")

// MARK: - Channel tab endpoints (Live, Playlists, Posts, search within a channel)

extension InnerTubeAPI: ChannelTabsFetching {

    public func fetchChannelLive(
        channelId: String, continuationToken: String? = nil
    ) async throws -> ChannelPage<Video> {
        let content = try await fetchTab(.live, channelId: channelId, continuationToken: continuationToken)
        return try parseChannelVideoPage(content)
    }

    public func fetchChannelPlaylists(
        channelId: String, continuationToken: String? = nil
    ) async throws -> ChannelPage<PlaylistInfo> {
        guard
            let content = try await fetchTab(.playlists, channelId: channelId, continuationToken: continuationToken)
        else { return ChannelPage() }
        return ChannelPage(
            items: try parsePlaylists(from: content), nextPageToken: Self.findContinuationToken(in: content))
    }

    public func fetchChannelPosts(
        channelId: String, continuationToken: String? = nil
    ) async throws -> ChannelPage<ChannelPost> {
        guard let content = try await fetchTab(.posts, channelId: channelId, continuationToken: continuationToken)
        else { return ChannelPage() }
        return ChannelPage(
            items: parseChannelPosts(from: content), nextPageToken: Self.findContinuationToken(in: content))
    }

    public func searchChannel(
        channelId: String, query: String, continuationToken: String? = nil
    ) async throws -> ChannelPage<Video> {
        let content = try await fetchTab(
            .search, channelId: channelId, query: query, continuationToken: continuationToken)
        return try parseChannelVideoPage(content)
    }

    // MARK: - Request

    /// Returns the tab's own content, or nil when the channel does not have the tab.
    private func fetchTab(
        _ tab: ChannelTab, channelId: String, query: String? = nil, continuationToken: String?
    ) async throws -> [String: Any]? {
        var body = makeBody(client: webClientContext, continuationToken: continuationToken)
        if continuationToken == nil {
            body["browseId"] = channelId
            body["params"] = tab.params
            if let query { body["query"] = query }
        }
        let data = try await post(endpoint: "browse", body: body)
        let content = Self.channelTabContent(in: data, expecting: tab)
        tubeLog.notice(
            "fetchTab \(tab.rawValue, privacy: .public) browseId=\(channelId, privacy: .public) hasContinuation=\(continuationToken != nil, privacy: .public) found=\(content != nil, privacy: .public)"
        )
        return content
    }

    private func parseChannelVideoPage(_ content: [String: Any]?) throws -> ChannelPage<Video> {
        guard let content else { return ChannelPage() }
        let group = try parseVideoGroup(from: content, title: nil)
        return ChannelPage(items: group.videos, nextPageToken: group.nextPageToken)
    }

    // MARK: - Tab content

    /// The part of a channel response that belongs to the open tab.
    ///
    /// The rest of the response has continuation tokens too: the header's "about" and links panels
    /// carry one each. Taken for the tab's next page, they return no videos.
    ///
    /// For a tab that the channel does not have, YouTube answers with the Home tab. Pass the tab as
    /// `expecting` to get nil then, rather than Home's content.
    static func channelTabContent(in json: [String: Any], expecting expected: ChannelTab? = nil) -> [String: Any]? {
        guard json["contents"] != nil else {
            // A later page has only the new items.
            for key in ["onResponseReceivedActions", "onResponseReceivedEndpoints", "continuationContents"] {
                if let items = json[key] { return [key: items] }
            }
            return nil
        }
        guard let selected = channelTabRenderers(in: json).first(where: { $0["selected"] as? Bool == true }),
            let content = selected["content"] as? [String: Any]
        else { return nil }
        if let expected, channelTab(of: selected) != expected { return nil }
        return content
    }

    /// The tabs that the channel has, or nil when the response does not list any.
    static func availableChannelTabs(in json: [String: Any]) -> Set<ChannelTab>? {
        let renderers = channelTabRenderers(in: json)
        return renderers.isEmpty ? nil : Set(renderers.compactMap(channelTab(of:)))
    }

    private static func channelTabRenderers(in json: [String: Any]) -> [[String: Any]] {
        let contents = json["contents"] as? [String: Any]
        let results =
            contents?["twoColumnBrowseResultsRenderer"] as? [String: Any]
            ?? contents?["singleColumnBrowseResultsRenderer"] as? [String: Any]
        return (results?["tabs"] as? [[String: Any]] ?? []).compactMap {
            $0["tabRenderer"] as? [String: Any] ?? $0["expandableTabRenderer"] as? [String: Any]
        }
    }

    private static func channelTab(of renderer: [String: Any]) -> ChannelTab? {
        let endpoint = (renderer["endpoint"] as? [String: Any])?["browseEndpoint"] as? [String: Any]
        return (endpoint?["params"] as? String).flatMap(ChannelTab.init(params:))
    }

    static func findContinuationToken(in value: Any, depth: Int = 0) -> String? {
        guard depth < 50 else { return nil }
        if let dict = value as? [String: Any] {
            if let item = dict["continuationItemRenderer"] as? [String: Any],
                let endpoint = item["continuationEndpoint"] as? [String: Any],
                let command = endpoint["continuationCommand"] as? [String: Any],
                let token = command["token"] as? String
            {
                return token
            }
            return dict.values.lazy.compactMap { findContinuationToken(in: $0, depth: depth + 1) }.first
        }
        // The page's own continuation follows its items.
        return (value as? [Any])?.reversed().lazy.compactMap { findContinuationToken(in: $0, depth: depth + 1) }.first
    }

    // MARK: - Posts parser

    func parseChannelPosts(from json: [String: Any]) -> [ChannelPost] {
        var posts: [ChannelPost] = []

        func walk(_ value: Any, depth: Int = 0) {
            guard depth < 50 else { return }
            if let dict = value as? [String: Any] {
                if let renderer = dict["backstagePostRenderer"] as? [String: Any] {
                    if let post = parsePost(renderer) { posts.append(post) }
                } else if let renderer = dict["sharedPostRenderer"] as? [String: Any] {
                    if let post = parseSharedPost(renderer) { posts.append(post) }
                } else {
                    for child in dict.values { walk(child, depth: depth + 1) }
                }
            } else if let array = value as? [Any] {
                for child in array { walk(child, depth: depth + 1) }
            }
        }

        walk(json)
        tubeLog.notice("parseChannelPosts → \(posts.count, privacy: .public) posts")
        return posts
    }

    private func parsePost(_ renderer: [String: Any]) -> ChannelPost? {
        guard let id = renderer["postId"] as? String else { return nil }
        let replyButton =
            (((renderer["actionButtons"] as? [String: Any])?["commentActionButtonsRenderer"] as? [String: Any])?[
                "replyButton"] as? [String: Any])?["buttonRenderer"] as? [String: Any]
        var post = ChannelPost(
            id: id,
            authorName: (renderer["authorText"] as? [String: Any]).flatMap { extractText($0) } ?? "",
            authorAvatarURL: Self.largestImage(in: renderer["authorThumbnail"])?.url,
            text: Self.textRuns(renderer["contentText"]),
            publishedText: (renderer["publishedTimeText"] as? [String: Any]).flatMap { extractText($0) },
            likeCount: (renderer["voteCount"] as? [String: Any]).flatMap { extractText($0) },
            commentCount: (replyButton?["text"] as? [String: Any]).flatMap { extractText($0) }
        )
        if let attachment = renderer["backstageAttachment"] as? [String: Any] {
            addAttachment(attachment, to: &post)
        }
        return post
    }

    /// A post that shares another one: the sharer's words, then the original with its attachment.
    private func parseSharedPost(_ renderer: [String: Any]) -> ChannelPost? {
        guard let id = renderer["postId"] as? String else { return nil }
        let original = ((renderer["originalPost"] as? [String: Any])?["backstagePostRenderer"] as? [String: Any])
            .flatMap(parsePost)
        var text = Self.textRuns(renderer["content"])
        if let original, !original.text.isEmpty {
            let separator = text.isEmpty ? "" : "\n\n"
            text += [ChannelPost.TextRun(text: "\(separator)\(original.authorName): ")] + original.text
        }
        return ChannelPost(
            id: id,
            authorName: (renderer["displayName"] as? [String: Any]).flatMap { extractText($0) } ?? "",
            authorAvatarURL: Self.largestImage(in: renderer["thumbnail"])?.url,
            text: text,
            publishedText: (renderer["publishedTimeText"] as? [String: Any]).flatMap { extractText($0) },
            images: original?.images ?? [],
            video: original?.video,
            playlist: original?.playlist,
            poll: original?.poll
        )
    }

    private func addAttachment(_ attachment: [String: Any], to post: inout ChannelPost) {
        if let image = attachment["backstageImageRenderer"] as? [String: Any] {
            post.images = [Self.largestImage(in: image["image"])].compactMap { $0 }
        } else if let gallery = attachment["postMultiImageRenderer"] as? [String: Any] {
            post.images = (gallery["images"] as? [[String: Any]] ?? []).compactMap {
                Self.largestImage(in: ($0["backstageImageRenderer"] as? [String: Any])?["image"])
            }
        } else if let video = attachment["videoRenderer"] as? [String: Any] {
            post.video = parseVideoRenderer(video)
        } else if let poll = (attachment["pollRenderer"] ?? attachment["quizRenderer"]) as? [String: Any] {
            post.poll = ChannelPost.Poll(
                choices: (poll["choices"] as? [[String: Any]] ?? []).compactMap {
                    ($0["text"] as? [String: Any]).flatMap { extractText($0) }
                },
                totalVotes: (poll["totalVotes"] as? [String: Any]).flatMap { extractText($0) })
        } else {
            post.playlist = try? parsePlaylists(from: attachment).first
        }
    }

    private static func largestImage(in value: Any?) -> ChannelPost.Image? {
        guard let thumbnail = ((value as? [String: Any])?["thumbnails"] as? [[String: Any]])?.last,
            let address = thumbnail["url"] as? String,
            // Avatars come without a scheme.
            let url = URL(string: address.hasPrefix("//") ? "https:\(address)" : address)
        else { return nil }
        let width = Double(thumbnail["width"] as? Int ?? 1)
        let height = Double(thumbnail["height"] as? Int ?? 1)
        return ChannelPost.Image(url: url, aspectRatio: width > 0 && height > 0 ? width / height : 1)
    }

    private static func textRuns(_ value: Any?) -> [ChannelPost.TextRun] {
        guard let dict = value as? [String: Any] else { return [] }
        if let text = dict["simpleText"] as? String { return [ChannelPost.TextRun(text: text)] }
        return (dict["runs"] as? [[String: Any]] ?? []).compactMap { run in
            guard let text = run["text"] as? String else { return nil }
            return ChannelPost.TextRun(
                text: text, url: (run["navigationEndpoint"] as? [String: Any]).flatMap(linkURL(from:)))
        }
    }

    private static func linkURL(from endpoint: [String: Any]) -> URL? {
        if let address = (endpoint["urlEndpoint"] as? [String: Any])?["url"] as? String {
            // Outside links go through youtube.com/redirect, which has the real address in `q`.
            let components = URLComponents(string: address)
            if components?.path == "/redirect",
                let target = components?.queryItems?.first(where: { $0.name == "q" })?.value
            {
                return webURL(target)
            }
            return webURL(address)
        }
        if let videoId = (endpoint["watchEndpoint"] as? [String: Any])?["videoId"] as? String {
            return URL(string: "https://www.youtube.com/watch?v=\(videoId)")
        }
        return nil
    }

    /// A channel writes these links, so only web addresses are followed.
    private static func webURL(_ address: String) -> URL? {
        guard let url = URL(string: address), ["http", "https"].contains(url.scheme?.lowercased()) else { return nil }
        return url
    }
}
