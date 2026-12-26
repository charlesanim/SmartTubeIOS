import Foundation
import Testing

@testable import SmartTubeIOS
@testable import SmartTubeIOSCore

/// The Testing module has a `Comment` too.
private typealias VideoComment = SmartTubeIOSCore.Comment

private func json(_ text: String) throws -> [String: Any] {
    try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
}

// MARK: - Parser

@Suite("CommentsParser")
struct CommentsParserTests {

    private func continuation(_ token: String) -> String {
        #"{"continuationCommand":{"token":"\#(token)"}}"#
    }

    /// One comment as YouTube splits it up: a reference in the list, and an entity with the content.
    private func entity(_ id: String, author: String, toolbar: String = "{}") -> String {
        #"""
        {"payload":{"commentEntityPayload":{"key":"K\#(id)","author":\#(author),"toolbar":\#(toolbar),
          "properties":{"commentId":"\#(id)","content":{"content":"text \#(id)"},"publishedTime":"1 day ago"}}}}
        """#
    }

    @Test("Reads a token for each order from the sort menu")
    func sortTokens() throws {
        let next = try json(
            #"""
            {"engagementPanels":[
              {"engagementPanelSectionListRenderer":{"panelIdentifier":"engagement-panel-structured-description",
                "content":\#(continuation("X"))}},
              {"engagementPanelSectionListRenderer":{"panelIdentifier":"engagement-panel-comments-section",
                "header":{"engagementPanelTitleHeaderRenderer":{"menu":{"sortFilterSubMenuRenderer":{"subMenuItems":[
                  {"title":"Top","serviceEndpoint":\#(continuation("T"))},
                  {"title":"Newest","serviceEndpoint":\#(continuation("N"))}]}}}},
                "content":\#(continuation("C"))}}]}
            """#)
        #expect(CommentsParser.tokens(from: next) == [.top: "T", .newest: "N"])
    }

    @Test("Without a sort menu there is one order, and without a panel no comments")
    func tokenFallback() throws {
        let next = try json(
            #"""
            {"engagementPanels":[{"engagementPanelSectionListRenderer":{
              "panelIdentifier":"engagement-panel-comments-section","content":{"x":[\#(continuation("C"))]}}}]}
            """#)
        #expect(CommentsParser.tokens(from: next) == [.top: "C"])
        #expect(CommentsParser.tokens(from: try json("{}")).isEmpty)
    }

    @Test("Reads threads in the order of the list, with their replies and the next batch")
    func threads() throws {
        let page = CommentsParser.page(
            from: try json(
                #"""
                {"onResponseReceivedEndpoints":[
                  {"reloadContinuationItemsCommand":{"continuationItems":[{"commentsHeaderRenderer":{}}]}},
                  {"reloadContinuationItemsCommand":{"continuationItems":[
                    {"commentThreadRenderer":{
                      "commentViewModel":{"commentViewModel":{"commentKey":"KB","pinnedText":"Pinned by x"}},
                      "replies":{"commentRepliesRenderer":{"contents":[
                        {"continuationItemRenderer":{"continuationEndpoint":\#(continuation("R"))}}]}}}},
                    {"commentThreadRenderer":{"commentViewModel":{"commentViewModel":{"commentKey":"KA"}}}},
                    {"continuationItemRenderer":{"continuationEndpoint":\#(continuation("P2"))}}]}}],
                 "frameworkUpdates":{"entityBatchUpdate":{"mutations":[
                   \#(entity("A", author: #"{"displayName":"","channelCommand":{"innertubeCommand":{"browseEndpoint":{"canonicalBaseUrl":"/user/Mel"}}}}"#, toolbar: #"{"likeCountNotliked":" ","replyCount":"0"}"#)),
                   \#(entity("B", author: #"{"displayName":"@b","avatarThumbnailUrl":"https://a/b","isCreator":true}"#, toolbar: #"{"likeCountNotliked":"2K","replyCount":"16"}"#))]}}}
                """#))
        #expect(
            page.comments == [
                VideoComment(
                    id: "B", author: "@b", authorAvatarURL: URL(string: "https://a/b"), text: "text B",
                    likeCount: "2K", publishedTime: "1 day ago", replyCount: "16", repliesToken: "R", isPinned: true,
                    isCreator: true),
                VideoComment(id: "A", author: "Mel", text: "text A", publishedTime: "1 day ago"),
            ])
        #expect(page.nextToken == "P2")
    }

    @Test("Reads replies, whose next batch hides behind a button")
    func replies() throws {
        let page = CommentsParser.page(
            from: try json(
                #"""
                {"onResponseReceivedEndpoints":[{"appendContinuationItemsAction":{"continuationItems":[
                    {"commentViewModel":{"commentKey":"KA.1"}},
                    {"continuationItemRenderer":{"button":{"buttonRenderer":{"command":\#(continuation("R2"))}}}}]}}],
                 "frameworkUpdates":{"entityBatchUpdate":{"mutations":[
                   \#(entity("A.1", author: #"{"displayName":"@r"}"#))]}}}
                """#))
        #expect(page.comments.map(\.id) == ["A.1"])
        #expect(page.comments.first?.threadId == "A")
        #expect(page.nextToken == "R2")
    }

    @Test("A new comment counts unless YouTube says it failed")
    func posted() throws {
        let created = try json(
            #"""
            {"actions":[{"runAttestationCommand":{}},{"createCommentAction":{"contents":{"commentThreadRenderer":{
              "commentViewModel":{"commentViewModel":{"commentKey":"KA"}}}}}}],
             "frameworkUpdates":{"entityBatchUpdate":{"mutations":[\#(entity("A", author: #"{"displayName":"@me"}"#))]}}}
            """#)
        #expect(try CommentsParser.posted(from: created)?.author == "@me")
        #expect(try CommentsParser.posted(from: json(#"{"actions":[{"createCommentReplyAction":{}}]}"#)) == nil)

        // What YouTube answers with status 200 when it doesn't accept the sign-in.
        let refused = try json(
            #"{"actions":[{"showErrorAction":{"errorMessage":{"messageRenderer":{"text":{"simpleText":"Comment failed to post."}}}}}]}"#
        )
        #expect(throws: PublicPostError.refused(reason: "Comment failed to post.", status: nil)) {
            try CommentsParser.posted(from: refused)
        }
        // The TV client's answer to a comment that did get posted.
        #expect(try CommentsParser.posted(from: json(#"{"responseContext":{}}"#)) == nil)
    }
}

// MARK: - Publishing

@Suite("Publishing")
struct PublicPostTests {

    /// Compared with messages that YouTube's servers understood.
    @Test("Addresses posts the way YouTube expects")
    func params() {
        #expect(PublicPostParams.comment(videoId: "aqz-KE-bpKQ") == "EgthcXotS0UtYnBLUSoCCABQBw%3D%3D")
        #expect(
            PublicPostParams.reply(videoId: "aqz-KE-bpKQ", threadId: "Ugyy2G5xdRISEhCQmNZ4AaABAg")
                == "EgthcXotS0UtYnBLUSIaVWd5eTJHNXhkUklTRWhDUW1OWjRBYUFCQWcqAggAUAc%3D")
        #expect(
            PublicPostParams.liveChat(videoId: "2EeYa0tFwrk", channelId: "UC6RJ7-PaXg6TIH2BzZfTV7w")
                == "Q2lrcUp3b1lWVU0yVWtvM0xWQmhXR2MyVkVsSU1rSjZXbVpVVmpkM0Vnc3lSV1ZaWVRCMFJuZHlheEFCR0FRJTNE")
    }

    @Test("Only failures that surely posted nothing are reported as such")
    func errors() {
        #expect(PublicPostError(APIError.httpError(403)) == .refused(reason: nil, status: 403))
        #expect(PublicPostError(APIError.httpError(503)) == .unconfirmed(detail: "HTTP 503"))
        #expect(PublicPostError(URLError(.notConnectedToInternet)) == .offline)
        #expect(PublicPostError(URLError(.timedOut)) == .unconfirmed(detail: "network -1001"))
        #expect(PublicPostError(PublicPostError.signedOut) == .signedOut)
    }

    @Test("Nothing is sent without a sign-in")
    func signedOut() async {
        let api = InnerTubeAPI(authToken: nil, session: URLSession(configuration: .ephemeral))
        await #expect(throws: PublicPostError.signedOut) { try await api.postComment("hi", videoId: "v") }
    }
}

// MARK: - Controller

/// Serves pages by token. A token without a page fails, until one is added.
private actor FakeComments: CommentsService {
    private var pages: [String: CommentPage]
    private let tokens: [CommentSort: String]
    private(set) var requests: [String] = []
    private var postError: PublicPostError?
    private let sendsPostsBack: Bool

    init(
        _ pages: [String: CommentPage], tokens: [CommentSort: String] = [.top: "top", .newest: "new"],
        sendsPostsBack: Bool = true
    ) {
        self.sendsPostsBack = sendsPostsBack
        self.pages = pages
        self.tokens = tokens
    }

    func add(_ page: CommentPage, for token: String) { pages[token] = page }
    func failPosts(with error: PublicPostError) { postError = error }

    func fetchCommentTokens(videoId: String) -> [CommentSort: String] { tokens }
    func fetchComments(token: String) throws -> CommentPage {
        requests.append(token)
        guard let page = pages[token] else { throw URLError(.notConnectedToInternet) }
        return page
    }
    func postComment(_ text: String, videoId: String) throws -> VideoComment? {
        if let postError { throw postError }
        return !sendsPostsBack ? nil : VideoComment(id: "mine", author: "@me", text: text)
    }
    func postReply(_ text: String, videoId: String, threadId: String) throws -> VideoComment? {
        VideoComment(id: "\(threadId).mine", author: "@me", text: text)
    }
}

@MainActor
@Suite("CommentsController")
struct CommentsControllerTests {

    private func page(_ ids: [String], next: String? = nil) -> CommentPage {
        CommentPage(
            comments: ids.map { VideoComment(id: $0, author: "@a", text: $0, repliesToken: "replies-\($0)") },
            nextToken: next)
    }

    private func loaded(_ api: FakeComments) async -> CommentsController {
        let controller = CommentsController(api: api)
        controller.load(videoId: "v")
        await controller.loadTask?.value
        return controller
    }

    @Test("Loads batch by batch and skips repeats")
    func batches() async {
        let api = FakeComments(["top": page(["1", "2"], next: "p2"), "p2": page(["2", "3"])])
        let controller = await loaded(api)
        #expect(controller.comments.map(\.id) == ["1", "2"])
        controller.loadMore()
        await controller.loadTask?.value
        #expect(controller.comments.map(\.id) == ["1", "2", "3"])
        controller.loadMore()
        controller.load(videoId: "v")
        #expect(await api.requests == ["top", "p2"])
        #expect(!controller.isLoading)
    }

    @Test("Changing the order starts over, and a late answer for the old one is dropped")
    func sorting() async {
        let api = FakeComments(["top": page(["1"], next: "p2"), "p2": page(["2"]), "new": page(["9"])])
        let controller = await loaded(api)
        controller.loadMore()
        let late = controller.loadTask
        controller.setSort(.newest)
        await late?.value
        await controller.loadTask?.value
        #expect(controller.comments.map(\.id) == ["9"])
        #expect(controller.sort == .newest)
    }

    @Test("Another video starts over in the default order")
    func otherVideo() async {
        let controller = await loaded(FakeComments(["top": page(["1"]), "new": page(["9"])]))
        controller.setSort(.newest)
        controller.load(videoId: "w")
        #expect(controller.comments.isEmpty)
        await controller.loadTask?.value
        #expect(controller.comments.map(\.id) == ["1"])
        #expect(controller.sort == .top)
    }

    @Test("A failed batch keeps what is there and can be retried")
    func retry() async {
        let api = FakeComments(["top": page(["1"], next: "p2")])
        let controller = await loaded(api)
        controller.loadMore()
        await controller.loadTask?.value
        #expect(controller.loadFailed)
        #expect(controller.comments.map(\.id) == ["1"])
        await api.add(page(["2"]), for: "p2")
        controller.loadMore()
        await controller.loadTask?.value
        #expect(!controller.loadFailed)
        #expect(controller.comments.map(\.id) == ["1", "2"])
    }

    @Test("Turned-off comments are neither an error nor writable")
    func turnedOff() async {
        let controller = await loaded(FakeComments([:], tokens: [:]))
        #expect(!controller.loadFailed)
        #expect(!controller.isLoading)
        #expect(!controller.areCommentsOn)
    }

    @Test("Replies load when opened, once, and then batch by batch")
    func replies() async {
        let api = FakeComments([
            "top": page(["1"]), "replies-1": page(["1.a"], next: "r2"), "r2": page(["1.b"]),
        ])
        let controller = await loaded(api)
        let comment = controller.comments[0]
        controller.toggleReplies(to: comment)
        await controller.loadTask?.value
        controller.toggleReplies(to: comment)
        #expect(controller.replies["1"]?.isExpanded == false)
        controller.toggleReplies(to: comment)
        controller.loadMoreReplies(to: comment)
        await controller.loadTask?.value
        #expect(controller.replies["1"]?.comments.map(\.id) == ["1.a", "1.b"])
        #expect(controller.replies["1"]?.nextToken == nil)
        #expect(await api.requests == ["top", "replies-1", "r2"])
    }

    @Test("A new comment comes first, and a new reply opens its thread")
    func posting() async throws {
        let controller = await loaded(FakeComments(["top": page(["1"])]))
        try await controller.post("hello", videoId: "v")
        #expect(controller.comments.map(\.id) == ["mine", "1"])

        // A reply to a reply goes to the same thread.
        try await controller.reply("hi", to: VideoComment(id: "1.a", author: "@a", text: ""), videoId: "v")
        #expect(controller.replies["1"]?.comments.map(\.id) == ["1.mine"])
        #expect(controller.replies["1"]?.isExpanded == true)
        #expect(controller.replies["1"]?.nextToken == "replies-1")
    }

    @Test("A comment that YouTube doesn't send back shows, but can't be answered yet")
    func postingWithoutAnswer() async throws {
        let controller = await loaded(FakeComments(["top": page(["1"])], sendsPostsBack: false))
        try await controller.post("hello", videoId: "v")
        #expect(controller.comments.map(\.text) == ["hello", "1"])
        #expect(controller.comments.map(controller.canReply) == [false, true])
    }

    @Test("An unconfirmed comment counts once it shows up among the newest")
    func confirmation() async throws {
        let mine = VideoComment(id: "real", author: "@me", text: "hello", publishedTime: "3 seconds ago")
        let old = VideoComment(id: "old", author: "@b", text: "hello", publishedTime: "2 days ago")
        let api = FakeComments(["top": page(["1"]), "new": CommentPage(comments: [old], nextToken: nil)])
        await api.failPosts(with: .unconfirmed(detail: "HTTP 503"))
        let controller = CommentsController(api: api, sleep: { _ in })
        controller.load(videoId: "v")
        await controller.loadTask?.value
        await #expect(throws: PublicPostError.unconfirmed(detail: "HTTP 503")) {
            try await controller.post("hello", videoId: "v")
        }

        await api.add(CommentPage(comments: [mine, old], nextToken: nil), for: "new")
        try await controller.post("hello", videoId: "v")
        #expect(controller.comments.map(\.id) == ["real", "1"])

        // The same text again: the first comment doesn't prove that the second one was posted.
        await #expect(throws: PublicPostError.unconfirmed(detail: "HTTP 503")) {
            try await controller.post("hello", videoId: "v")
        }
    }

    @Test("A refused comment is not shown")
    func refusedPost() async {
        let api = FakeComments(["top": page(["1"])])
        await api.failPosts(with: .refused(reason: nil, status: 403))
        let controller = await loaded(api)
        await #expect(throws: PublicPostError.refused(reason: nil, status: 403)) {
            try await controller.post("hello", videoId: "v")
        }
        #expect(controller.comments.map(\.id) == ["1"])
    }
}
