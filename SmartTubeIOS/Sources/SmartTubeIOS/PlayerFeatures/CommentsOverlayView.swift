import SmartTubeIOSCore
import SwiftUI

// MARK: - Comments overlay
//
// Shared between PlayerView (standard player, including tvOS) and
// TOSPlayerView — both rendered an identical dim-backdrop bottom sheet
// listing `CommentRowView`s. tvOS-only focus handling stays behind
// `#if os(tvOS)` since PlayerView renders this on tvOS too.

/// Dim-backdrop bottom sheet with a video's comments: sorting, replies, and writing where possible.
struct CommentsOverlayView: View {
    let controller: CommentsController
    /// Whether the viewer may write; false when signed out and in incognito.
    let canPost: Bool
    let onDismiss: () -> Void
    #if os(tvOS)
    var focusNamespace: Namespace.ID
    #endif
    var accessibilityId: String? = nil

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.opacity(0.5)
                .ignoresSafeArea()
                .onTapGesture { onDismiss() }

            VStack(spacing: 0) {
                header
                Divider()
                CommentsList(controller: controller, canPost: canPost, maxHeight: 400)
            }
            .background(.regularMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 16))
            #if os(tvOS)
            .focusScope(focusNamespace)
            .onExitCommand { onDismiss() }
            #endif
            .padding(.horizontal, 8)
            .safeAreaPadding(.horizontal)
            .padding(.bottom, 8)
        }
        .ignoresSafeArea()
        .accessibilityIdentifier(accessibilityId)
    }

    // MARK: - Header

    private var header: some View {
        HStack {
            Button {
                onDismiss()
            } label: {
                Image(systemName: AppSymbol.xmark)
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close")
            Spacer()
            if controller.canSort {
                CommentsSortMenu(controller: controller)
            } else {
                Color.clear.frame(width: 44, height: 44)
            }
        }
        .overlay { Text("Comments").fontWeight(.semibold) }
        .padding(.horizontal, 4)
    }
}

// MARK: - CommentsSortMenu

/// Switches between the top and the newest comments.
struct CommentsSortMenu: View {
    let controller: CommentsController

    var body: some View {
        Menu {
            Picker(
                "Sort comments", selection: Binding(get: { controller.sort }, set: { controller.setSort($0) })
            ) {
                ForEach(CommentSort.allCases, id: \.self) { sort in
                    Text(sort.title).tag(sort)
                }
            }
        } label: {
            Label {
                Text(controller.sort.title)
            } icon: {
                Image(systemName: AppSymbol.sort)
            }
            .font(.subheadline)
            .padding(.horizontal, 8)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier(AccessibilityID.Comments.sortMenu)
    }
}

// MARK: - CommentsList

/// The comments of `CommentsOverlayView` and the Shorts sheet: threads with replies that load
/// batch by batch, and the button to write one.
struct CommentsList: View {
    let controller: CommentsController
    /// Whether the viewer may write; false when signed out and in incognito.
    let canPost: Bool
    /// Limits the list's height; nil fills the space.
    var maxHeight: CGFloat?

    #if !os(tvOS)
    /// YouTube's limit for one comment.
    private static let maxCommentLength = 10_000

    /// What the open composer writes.
    private struct Draft: Identifiable {
        let id = UUID()
        let videoId: String
        /// Nil for a new comment.
        let repliesTo: Comment?
    }
    @State private var draft: Draft?
    #endif

    var body: some View {
        VStack(spacing: 0) {
            content
            #if !os(tvOS)
            if canPost, controller.areCommentsOn {
                Divider()
                PublicPostButton(title: "Add a comment…") { startDraft(repliesTo: nil) }
                    .accessibilityIdentifier(AccessibilityID.Comments.addButton)
            }
            #endif
        }
        #if !os(tvOS)
        .sheet(item: $draft) { composer(for: $0) }
        #endif
    }

    // MARK: - List

    @ViewBuilder private var content: some View {
        if !controller.comments.isEmpty {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    ForEach(controller.comments) { thread($0) }
                    if controller.loadFailed {
                        retryButton { controller.loadMore() }
                    } else if let token = controller.nextToken {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            // Scrolling this far fetches the next batch.
                            .task(id: token) { controller.loadMore() }
                    }
                }
                .padding()
            }
            .frame(maxHeight: maxHeight ?? .infinity)
        } else if controller.isLoading {
            ProgressView()
                .padding(40)
        } else if controller.loadFailed {
            retryButton { controller.loadMore() }
                .padding(40)
        } else {
            Text(controller.areCommentsOn ? "No comments yet." : "No comments available.")
                .foregroundStyle(.secondary)
                .padding(40)
        }
    }

    private func thread(_ comment: Comment) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            row(comment)
            VStack(alignment: .leading, spacing: 12) {
                let replies = controller.replies[comment.id]
                if comment.repliesToken != nil || replies != nil {
                    repliesToggle(comment, isExpanded: replies?.isExpanded == true)
                }
                if let replies, replies.isExpanded {
                    ForEach(replies.comments) { row($0) }
                    if replies.isLoading {
                        ProgressView()
                    } else if replies.loadFailed {
                        retryButton { controller.loadMoreReplies(to: comment) }
                    } else if replies.nextToken != nil {
                        linkButton("Show more replies") { controller.loadMoreReplies(to: comment) }
                    }
                }
            }
            .padding(.leading, CommentRowView.textInset)
        }
    }

    private func row(_ comment: Comment) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            CommentRowView(comment: comment)
            #if !os(tvOS)
            if canPost, controller.canReply(to: comment) {
                linkButton("Reply") { startDraft(repliesTo: comment) }
                    .foregroundStyle(.secondary)
                    .padding(.leading, CommentRowView.textInset)
                    .accessibilityIdentifier(AccessibilityID.Comments.replyButton)
            }
            #endif
        }
    }

    private func repliesToggle(_ comment: Comment, isExpanded: Bool) -> some View {
        Button {
            controller.toggleReplies(to: comment)
        } label: {
            Label {
                if isExpanded {
                    Text("Hide replies")
                } else if comment.replyCount.isEmpty {
                    Text("Show replies")
                } else {
                    Text("Replies (\(comment.replyCount))")
                }
            } icon: {
                Image(systemName: isExpanded ? AppSymbol.chevronUp : AppSymbol.chevronDown)
            }
            .font(.footnote.weight(.semibold))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(AccessibilityID.Comments.repliesButton)
    }

    private func linkButton(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.footnote.weight(.semibold))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func retryButton(action: @escaping () -> Void) -> some View {
        VStack(spacing: 8) {
            Text("Could not load comments.")
                .foregroundStyle(.secondary)
            Button("Try Again", action: action)
        }
        .font(.callout)
        .frame(maxWidth: .infinity)
    }

    // MARK: - Writing

    #if !os(tvOS)
    private func startDraft(repliesTo comment: Comment?) {
        guard let videoId = controller.videoId else { return }
        draft = Draft(videoId: videoId, repliesTo: comment)
    }

    @ViewBuilder private func composer(for draft: Draft) -> some View {
        if let comment = draft.repliesTo {
            // YouTube keeps all replies in one list, so a reply to a reply names who it's for.
            let isNested = comment.id != comment.threadId && comment.author.hasPrefix("@")
            PublicPostComposer(
                title: "Reply", videoId: draft.videoId, initialText: isNested ? "\(comment.author) " : "",
                maxLength: Self.maxCommentLength
            ) { try await controller.reply($0, to: comment, videoId: draft.videoId) }
        } else {
            PublicPostComposer(title: "Add a comment", videoId: draft.videoId, maxLength: Self.maxCommentLength) {
                try await controller.post($0, videoId: draft.videoId)
            }
        }
    }
    #endif
}

private extension CommentSort {
    var title: LocalizedStringKey {
        switch self {
        case .top: "Top"
        case .newest: "Newest"
        }
    }
}

private extension View {
    @ViewBuilder
    func accessibilityIdentifier(_ id: String?) -> some View {
        if let id {
            self.accessibilityIdentifier(id)
        } else {
            self
        }
    }
}
