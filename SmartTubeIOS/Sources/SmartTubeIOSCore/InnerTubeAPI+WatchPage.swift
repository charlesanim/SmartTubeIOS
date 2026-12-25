import Foundation

// MARK: - Watch page: channel, counts, related videos and subscribing

extension InnerTubeAPI {

    // MARK: - Subscribing

    /// Subscribes to a channel, or ends the subscription (requires authentication).
    public func setSubscribed(_ subscribed: Bool, channelId: String) async throws {
        var body = makeBody(client: tvClientContext)
        body["channelIds"] = [channelId]
        _ = try await postTV(
            endpoint: subscribed ? "subscription/subscribe" : "subscription/unsubscribe", body: body)
    }

    // MARK: - Parsing

    /// Reads the channel and the counts from a WEB `/next` response.
    func parseWatchPageInfo(from json: [String: Any]) -> WatchPageInfo {
        var info = WatchPageInfo()
        if let owner = firstObject(named: "videoOwnerRenderer", in: json) {
            let avatars = (owner["thumbnail"] as? [String: Any])?["thumbnails"] as? [[String: Any]]
            info.channelAvatarURL = (avatars?.last?["url"] as? String).flatMap { URL(string: $0) }
            if let channel = firstObject(named: "browseEndpoint", in: owner["title"] ?? [:]) {
                info.channelId = channel["browseId"] as? String
                let path = channel["canonicalBaseUrl"] as? String ?? ""
                if path.hasPrefix("/@") { info.channelHandle = String(path.dropFirst()) }
            }
        }
        if let primary = firstObject(named: "videoPrimaryInfoRenderer", in: json) {
            let views = firstObject(named: "videoViewCountRenderer", in: primary["viewCount"] ?? [:])
            info.viewsText = text(views?["shortViewCount"]) ?? text(views?["viewCount"])
            info.ageText = text(primary["relativeDateText"])
        }
        for case let panel as [String: Any] in json["engagementPanels"] as? [Any] ?? [] {
            guard let section = panel["engagementPanelSectionListRenderer"] as? [String: Any],
                (section["panelIdentifier"] as? String)?.contains("comment") == true
            else { continue }
            let header = firstObject(named: "engagementPanelTitleHeaderRenderer", in: section["header"] ?? [:])
            info.commentCountText = text(header?["contextualInfo"])
        }
        return info
    }

    /// Whether the account follows `channelId`, from an authenticated `/next` response.
    func parseIsSubscribed(from json: [String: Any], channelId: String?) -> Bool? {
        for key in ["subscribeButtonRenderer", "subscriptionButton"] {
            for button in objects(named: key, in: json) {
                let owner = button["channelId"] as? String
                guard owner == nil || channelId == nil || owner == channelId else { continue }
                if let subscribed = button["subscribed"] as? Bool { return subscribed }
            }
        }
        return nil
    }

    /// A related video. These carry more than the lockups in feeds: an avatar, a duration and exact labels.
    func parseRelatedLockup(_ lockup: [String: Any]) -> Video? {
        // Mixes and playlists have a video ID too, that of their first video.
        if let type = lockup["contentType"] as? String, type != "LOCKUP_CONTENT_TYPE_VIDEO" { return nil }
        guard var video = parseLockupViewModel(lockup) else { return nil }

        if video.thumbnailURL == nil { video.thumbnailURL = video.sdThumbnailURL }
        for badge in objects(named: "thumbnailBadgeViewModel", in: lockup["contentImage"] ?? [:]) {
            if (badge["badgeStyle"] as? String)?.contains("LIVE") == true { video.isLive = true }
            if let duration = (badge["text"] as? String).flatMap({ parseDuration($0) }) { video.duration = duration }
        }

        let metadata = firstObject(named: "lockupMetadataViewModel", in: lockup["metadata"] ?? [:])
        if let image = metadata?["image"] {
            let avatar = firstObject(named: "avatarViewModel", in: image)?["image"] as? [String: Any]
            let sources = avatar?["sources"] as? [[String: Any]]
            video.channelAvatarURL = (sources?.last?["url"] as? String).flatMap { URL(string: $0) }
            if video.channelId == nil {
                video.channelId = firstObject(named: "browseEndpoint", in: image)?["browseId"] as? String
            }
        }
        // "1y ago" on screen, "1 year ago" in the label.
        for part in objects(named: "metadataParts", in: metadata ?? [:]) {
            guard let label = part["accessibilityLabel"] as? String, label.hasSuffix(" ago") else { continue }
            video.publishedTimeText = label
            video.publishedAt = parseRelativeDate(label)
        }
        return video
    }

    // MARK: - Helpers

    private func text(_ value: Any?) -> String? {
        guard let text = (value as? [String: Any]).flatMap({ extractText($0) }), !text.isEmpty else { return nil }
        return text
    }

    private func firstObject(named key: String, in json: Any) -> [String: Any]? {
        objects(named: key, in: json).first
    }

    /// Every object stored under `key`, at any depth. A list under `key` counts as its objects.
    private func objects(named key: String, in json: Any, depth: Int = 0) -> [[String: Any]] {
        guard depth < 50 else { return [] }
        if let list = json as? [Any] {
            return list.flatMap { objects(named: key, in: $0, depth: depth + 1) }
        }
        guard let object = json as? [String: Any] else { return [] }
        var found: [[String: Any]] = []
        for (name, value) in object {
            if name == key {
                if let match = value as? [String: Any] { found.append(match) }
                if let matches = value as? [[String: Any]] { found += matches }
            } else {
                found += objects(named: key, in: value, depth: depth + 1)
            }
        }
        return found
    }
}
