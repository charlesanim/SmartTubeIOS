import Foundation

/// Reads comments out of InnerTube's WEB `/next` and `/comment/create_*` responses.
enum CommentsParser {

    typealias JSON = [String: Any]

    // MARK: - Tokens

    /// The panel's sort menu lists Top first and Newest second. Without a menu, the panel's own
    /// token opens the comments in YouTube's default order.
    static func tokens(from next: JSON) -> [CommentSort: String] {
        for panel in next["engagementPanels"] as? [JSON] ?? [] {
            guard let section = dict(panel, "engagementPanelSectionListRenderer"),
                (section["panelIdentifier"] as? String)?.contains("comment") == true
            else { continue }
            let menu = dict(
                section, "header", "engagementPanelTitleHeaderRenderer", "menu", "sortFilterSubMenuRenderer")
            let items = menu?["subMenuItems"] as? [JSON] ?? []
            var tokens: [CommentSort: String] = [:]
            for (sort, item) in zip([CommentSort.top, .newest], items) {
                tokens[sort] = token(in: item["serviceEndpoint"])
            }
            if tokens[.top] == nil { tokens[.top] = token(in: section["content"]) }
            if !tokens.isEmpty { return tokens }
        }
        return [:]
    }

    // MARK: - Pages

    static func page(from response: JSON) -> CommentPage {
        let entities = entities(in: response)
        var comments: [Comment] = []
        var nextToken: String?
        for endpoint in response["onResponseReceivedEndpoints"] as? [JSON] ?? [] {
            for case let command as JSON in endpoint.values {
                for item in command["continuationItems"] as? [JSON] ?? [] {
                    if let next = dict(item, "continuationItemRenderer") {
                        nextToken = token(in: next)
                    } else if let comment = comment(from: item, entities: entities) {
                        comments.append(comment)
                    }
                }
            }
        }
        return CommentPage(comments: comments, nextToken: nextToken)
    }

    // MARK: - Posting

    /// Returns the new comment if the answer contains it. Throws unless YouTube says it was created.
    static func posted(from response: JSON) throws -> Comment? {
        for action in response["actions"] as? [JSON] ?? [] {
            guard let created = dict(action, "createCommentAction") ?? dict(action, "createCommentReplyAction")
            else { continue }
            return dict(created, "contents").flatMap { comment(from: $0, entities: entities(in: response)) }
        }
        throw PublicPostError.unsuccessful(response)
    }

    // MARK: - Comments

    /// `item` is a thread, or a reply on its own. Comments are only references to entities, which
    /// the response lists separately.
    private static func comment(from item: JSON, entities: [String: JSON]) -> Comment? {
        let thread = dict(item, "commentThreadRenderer")
        let holder = thread ?? item
        let nested = dict(holder, "commentViewModel")
        guard let reference = dict(nested, "commentViewModel") ?? nested,
            let key = reference["commentKey"] as? String,
            let entity = entities[key],
            let properties = dict(entity, "properties"),
            let id = properties["commentId"] as? String
        else { return nil }
        let author = dict(entity, "author")
        let toolbar = dict(entity, "toolbar")
        let replies = dict(thread, "replies", "commentRepliesRenderer")
        return Comment(
            id: id,
            author: name(of: author),
            authorAvatarURL: (author?["avatarThumbnailUrl"] as? String).flatMap { URL(string: $0) },
            text: dict(properties, "content")?["content"] as? String ?? "",
            likeCount: count(toolbar?["likeCountNotliked"]),
            publishedTime: properties["publishedTime"] as? String ?? "",
            replyCount: count(toolbar?["replyCount"]),
            repliesToken: token(in: replies?["contents"]) ?? token(in: replies?["subThreads"]),
            isPinned: reference["pinnedText"] != nil,
            isCreator: author?["isCreator"] as? Bool ?? false
        )
    }

    /// Some authors come without a display name; the address of their channel has one.
    private static func name(of author: JSON?) -> String {
        if let name = author?["displayName"] as? String, !name.isEmpty { return name }
        let channel = dict(author, "channelCommand", "innertubeCommand", "browseEndpoint")
        let path = channel?["canonicalBaseUrl"] as? String ?? ""
        return path.hasPrefix("/channel/") ? "" : String(path.split(separator: "/").last ?? "")
    }

    /// YouTube leaves a zero blank in some places and writes it out in others.
    private static func count(_ value: Any?) -> String {
        let text = (value as? String ?? "").trimmingCharacters(in: .whitespaces)
        return text == "0" ? "" : text
    }

    private static func entities(in response: JSON) -> [String: JSON] {
        let mutations = dict(response, "frameworkUpdates", "entityBatchUpdate")?["mutations"] as? [JSON] ?? []
        var entities: [String: JSON] = [:]
        for mutation in mutations {
            if let entity = dict(mutation, "payload", "commentEntityPayload"), let key = entity["key"] as? String {
                entities[key] = entity
            }
        }
        return entities
    }

    // MARK: - Helpers

    /// The first continuation token at any depth.
    private static func token(in value: Any?) -> String? {
        if let list = value as? [Any] {
            for element in list { if let found = token(in: element) { return found } }
        }
        guard let object = value as? JSON else { return nil }
        if let token = dict(object, "continuationCommand")?["token"] as? String { return token }
        for element in object.values { if let found = token(in: element) { return found } }
        return nil
    }

    private static func dict(_ json: JSON?, _ path: String...) -> JSON? {
        path.reduce(json) { $0?[$1] as? JSON }
    }
}
