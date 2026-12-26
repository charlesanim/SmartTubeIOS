import Foundation

/// Reads live-chat data out of InnerTube's `/next` and `/live_chat/get_live_chat` responses.
enum LiveChatParser {

    typealias JSON = [String: Any]

    /// The chat token in a WEB `/next` response. A replay's token belongs to a different
    /// endpoint, so finished streams count as having no live chat.
    static func token(from next: JSON) -> String? {
        let results = dict(next, "contents", "twoColumnWatchNextResults")
        guard let chat = dict(results, "conversationBar", "liveChatRenderer"),
            chat["isReplay"] as? Bool != true
        else { return nil }
        return continuation(in: chat)?.token
    }

    static func page(from response: JSON) -> LiveChatPage {
        let chat = dict(response, "continuationContents", "liveChatContinuation")
        let next = chat.flatMap(continuation(in:))
        let actions = chat?["actions"] as? [JSON] ?? []
        return LiveChatPage(
            events: actions.compactMap(event(from:)),
            continuation: next?.token,
            pollDelay: next?.timeoutMs.map { .milliseconds($0) }
        )
    }

    /// Reads the answer to a sent message. Throws unless it contains the message.
    static func sent(from response: JSON) throws -> [LiveChatEvent] {
        let events = (response["actions"] as? [JSON] ?? []).compactMap(event(from:))
        guard events.contains(where: { if case .message = $0 { true } else { false } }) else {
            throw PublicPostError.unsuccessful(response)
        }
        return events
    }

    /// Continuations arrive under a key that names their kind (timed, invalidation, reload);
    /// all of them hold the same fields.
    private static func continuation(in chat: JSON) -> (token: String, timeoutMs: Int?)? {
        guard let first = (chat["continuations"] as? [JSON])?.first else { return nil }
        for case let data as JSON in first.values {
            if let token = data["continuation"] as? String, !token.isEmpty {
                return (token, (data["timeoutMs"] as? NSNumber)?.intValue)
            }
        }
        return nil
    }

    private static func event(from action: JSON) -> LiveChatEvent? {
        let messageRemoval = dict(action, "removeChatItemAction") ?? dict(action, "markChatItemAsDeletedAction")
        if let id = messageRemoval?["targetItemId"] as? String { return .removeMessage(id: id) }
        let authorRemoval =
            dict(action, "removeChatItemByAuthorAction") ?? dict(action, "markChatItemsByAuthorAsDeletedAction")
        if let id = authorRemoval?["externalChannelId"] as? String { return .removeMessages(authorChannelId: id) }
        if let removal = dict(action, "removeBannerForLiveChatCommand") {
            return .unpin(bannerId: removal["targetActionId"] as? String)
        }
        if let banner = dict(action, "addBannerToLiveChatCommand", "bannerRenderer", "liveChatBannerRenderer") {
            return message(from: dict(banner, "contents")).map {
                .pin($0, bannerId: banner["actionId"] as? String)
            }
        }
        return message(from: dict(action, "addChatItemAction", "item")).map(LiveChatEvent.message)
    }

    /// Text messages. Other items (memberships, stickers) have no text renderer and are skipped.
    private static func message(from item: JSON?) -> LiveChatMessage? {
        guard
            let renderer = dict(item, "liveChatTextMessageRenderer")
                ?? dict(item, "liveChatPaidMessageRenderer"),
            let id = renderer["id"] as? String,
            let text = Self.text(renderer["message"]), !text.isEmpty
        else { return nil }
        let photos = dict(renderer, "authorPhoto")?["thumbnails"] as? [JSON]
        return LiveChatMessage(
            id: id,
            author: Self.text(renderer["authorName"]) ?? "",
            authorChannelId: renderer["authorExternalChannelId"] as? String,
            authorAvatarURL: (photos?.last?["url"] as? String).flatMap(URL.init(string:)),
            text: text
        )
    }

    /// Joins text runs. Standard emoji carry the character itself as their ID; custom
    /// ones are images, so their shortcut (":name:") stands in.
    private static func text(_ value: Any?) -> String? {
        guard let object = value as? JSON else { return nil }
        if let simple = object["simpleText"] as? String { return simple }
        return (object["runs"] as? [JSON])?.compactMap { run -> String? in
            if let text = run["text"] as? String { return text }
            guard let emoji = run["emoji"] as? JSON else { return nil }
            let shortcut = (emoji["shortcuts"] as? [String])?.first
            return emoji["isCustomEmoji"] as? Bool == true ? shortcut : emoji["emojiId"] as? String ?? shortcut
        }
        .joined()
    }

    private static func dict(_ json: JSON?, _ path: String...) -> JSON? {
        path.reduce(json) { $0?[$1] as? JSON }
    }
}
