import Foundation
import SmartTubeIOSCore

// MARK: - Comments
//
// Shared between PlaybackViewModel (standard player) and TOSPlayerViewModel
// (TOS player). `videoId` is supplied to `load` so each adapter can keep its own
// video-id resolution (`(vm.playerInfo?.video ?? video).id` vs. `self.videoId`).

/// Fetches a video's comments and their replies batch by batch, and publishes new ones.
@MainActor
@Observable
final class CommentsController {

    /// The replies to one comment, as far as they are loaded.
    struct Replies: Equatable {
        fileprivate(set) var comments: [Comment] = []
        fileprivate(set) var nextToken: String?
        fileprivate(set) var isLoading = false
        fileprivate(set) var loadFailed = false
        fileprivate(set) var isExpanded = false
    }

    private(set) var comments: [Comment] = []
    private(set) var sort = CommentSort.top
    private(set) var isLoading = false
    /// The last batch, first or later, didn't arrive.
    private(set) var loadFailed = false
    private(set) var nextToken: String?
    /// By the ID of the comment they answer.
    private(set) var replies: [String: Replies] = [:]
    /// The video `comments` belongs to. The standard player keeps one controller across videos.
    private(set) var videoId: String?

    /// How to open the comments in each order. Empty until loaded, and when comments are turned off.
    private var tokens: [CommentSort: String] = [:]
    /// Comments that YouTube accepted without saying which ID they got.
    @ObservationIgnored private var idsUnknown: Set<String> = []
    /// Goes up when the list starts over, after which older answers no longer belong in it.
    @ObservationIgnored private var generation = 0
    /// The latest fetch; tests await it.
    @ObservationIgnored private(set) var loadTask: Task<Void, Never>?

    /// How often to look for a comment that YouTube didn't confirm, and how long to wait each time.
    private static let confirmationChecks = 3
    private static let confirmationDelay = Duration.seconds(2)

    private let api: any CommentsService
    private let sleep: @Sendable (Duration) async throws -> Void
    private let logError: (String) -> Void

    init(
        api: any CommentsService,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        logError: @escaping (String) -> Void = { _ in }
    ) {
        self.api = api
        self.sleep = sleep
        self.logError = logError
    }

    var canSort: Bool { tokens.count > 1 }
    var areCommentsOn: Bool { !tokens.isEmpty }

    // MARK: - Comments

    /// Fetches the first comments for `videoId`. No-op if already loaded or in flight.
    func load(videoId: String) {
        if self.videoId != videoId {
            self.videoId = videoId
            tokens = [:]
            sort = .top
            startOver()
        }
        guard comments.isEmpty, !isLoading else { return }
        loadMore()
    }

    func setSort(_ sort: CommentSort) {
        guard sort != self.sort, tokens[sort] != nil else { return }
        self.sort = sort
        startOver()
        loadMore()
    }

    /// Fetches the next batch, or the first one. Also retries after a failure.
    func loadMore() {
        guard let videoId, !isLoading, comments.isEmpty || nextToken != nil else { return }
        isLoading = true
        loadFailed = false
        let generation = generation
        loadTask = Task {
            do {
                var token = nextToken ?? tokens[sort]
                if token == nil {
                    let tokens = try await api.fetchCommentTokens(videoId: videoId)
                    guard generation == self.generation else { return }
                    self.tokens = tokens
                    token = tokens[sort]
                }
                if let token {
                    let page = try await api.fetchComments(token: token)
                    guard generation == self.generation else { return }
                    append(page.comments, to: &comments)
                    nextToken = page.nextToken
                }
            } catch {
                guard generation == self.generation else { return }
                loadFailed = true
                logError("loading comments failed: \(String(describing: error))")
            }
            isLoading = false
        }
    }

    private func startOver() {
        generation += 1
        loadTask?.cancel()
        comments = []
        replies = [:]
        nextToken = nil
        isLoading = false
        loadFailed = false
    }

    // MARK: - Replies

    func toggleReplies(to comment: Comment) {
        var thread = replies[comment.id] ?? Replies(nextToken: comment.repliesToken)
        thread.isExpanded.toggle()
        replies[comment.id] = thread
        if thread.isExpanded, thread.comments.isEmpty { loadMoreReplies(to: comment) }
    }

    /// Fetches the next replies. Also retries after a failure.
    func loadMoreReplies(to comment: Comment) {
        guard let thread = replies[comment.id], !thread.isLoading, let token = thread.nextToken else { return }
        replies[comment.id]?.isLoading = true
        replies[comment.id]?.loadFailed = false
        let generation = generation
        loadTask = Task {
            do {
                let page = try await api.fetchComments(token: token)
                guard generation == self.generation else { return }
                append(page.comments, to: &replies[comment.id, default: Replies()].comments)
                replies[comment.id]?.nextToken = page.nextToken
            } catch {
                guard generation == self.generation else { return }
                replies[comment.id]?.loadFailed = true
                logError("loading replies failed: \(String(describing: error))")
            }
            replies[comment.id]?.isLoading = false
        }
    }

    /// Batches can overlap when comments arrive in between.
    private func append(_ new: [Comment], to list: inout [Comment]) {
        var known = Set(list.map(\.id))
        list += new.filter { known.insert($0.id).inserted }
    }

    // MARK: - Posting

    /// A reply needs the comment's ID on YouTube.
    func canReply(to comment: Comment) -> Bool { !idsUnknown.contains(comment.id) }

    /// Publishes a comment and shows it first. Throws `PublicPostError`.
    func post(_ text: String, videoId: String) async throws {
        let posted: Comment
        let known = Set(comments.map(\.id))
        do {
            posted = try await api.postComment(text, videoId: videoId) ?? ownComment(text)
        } catch PublicPostError.unconfirmed(let detail) {
            logError("comment not confirmed: \(detail)")
            guard let found = await findNewComment(text, videoId: videoId, known: known) else {
                throw PublicPostError.unconfirmed(detail: detail)
            }
            posted = found
        }
        guard videoId == self.videoId else { return }
        // A page that loaded meanwhile can have it already.
        comments.removeAll { $0.id == posted.id }
        comments.insert(posted, at: 0)
    }

    /// Publishes a reply in the thread of `comment`, which may be a reply itself. Throws `PublicPostError`.
    func reply(_ text: String, to comment: Comment, videoId: String) async throws {
        let threadId = comment.threadId
        let posted = try await api.postReply(text, videoId: videoId, threadId: threadId) ?? ownComment(text)
        guard videoId == self.videoId, let parent = comments.first(where: { $0.id == threadId }) else { return }
        var thread = replies[threadId] ?? Replies(nextToken: parent.repliesToken)
        append([posted], to: &thread.comments)
        thread.isExpanded = true
        replies[threadId] = thread
    }

    /// Looks among the newest comments for one with this text that is less than a minute old and wasn't
    /// in the list before. The app doesn't know the user's own handle to compare the author with.
    private func findNewComment(_ text: String, videoId: String, known: Set<String>) async -> Comment? {
        for _ in 0..<Self.confirmationChecks {
            guard (try? await sleep(Self.confirmationDelay)) != nil else { return nil }
            guard let token = try? await api.fetchCommentTokens(videoId: videoId)[.newest],
                let page = try? await api.fetchComments(token: token)
            else { continue }
            let found = page.comments.first {
                $0.text == text && $0.publishedTime.contains("second") && !known.contains($0.id)
            }
            if let found { return found }
        }
        return nil
    }

    /// Stands in for a published comment that YouTube didn't send back.
    private func ownComment(_ text: String) -> Comment {
        let id = UUID().uuidString
        idsUnknown.insert(id)
        return Comment(
            id: id, author: String(localized: "You", bundle: .module), text: text,
            publishedTime: String(localized: "Just now", bundle: .module))
    }
}
