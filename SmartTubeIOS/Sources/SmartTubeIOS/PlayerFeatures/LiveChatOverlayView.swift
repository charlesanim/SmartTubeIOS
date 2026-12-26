#if !os(tvOS)
import SmartTubeIOSCore
import SwiftUI

// MARK: - Live chat overlay

/// Bottom panel with a live stream's chat. It leaves the rest of the player
/// uncovered so the stream stays visible, and follows the chat only while on screen.
struct LiveChatOverlayView: View {
    let chat: LiveChatController
    let videoId: String
    /// Whether the viewer may write; false when signed out and in incognito.
    let canPost: Bool
    let onDismiss: () -> Void

    /// The chat that the open composer writes in. The player may move on to another video meanwhile.
    private struct Draft: Identifiable {
        let id = UUID()
        let videoId: String
    }
    @State private var draft: Draft?

    @Environment(\.scenePhase) private var scenePhase

    /// nil in the background, where the player may go on without anyone reading along.
    private var followedVideoId: String? { scenePhase == .background ? nil : videoId }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Live Chat")
                    .fontWeight(.semibold)
                Spacer()
                Button {
                    onDismiss()
                } label: {
                    Image(systemName: AppSymbol.xmark)
                        .font(.system(size: 16, weight: .semibold))
                        .padding(12)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close")
                .accessibilityIdentifier(AccessibilityID.LiveChat.closeButton)
            }
            .padding(.leading, 16)
            Divider()
            if let pinned = chat.pinned {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: AppSymbol.pin)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Pinned")
                    LiveChatRowView(message: pinned)
                        .lineLimit(3)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal)
                .padding(.vertical, 8)
                Divider()
            }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if canPost, chat.canSend {
                Divider()
                PublicPostButton(title: "Say something…") { draft = Draft(videoId: videoId) }
                    .accessibilityIdentifier(AccessibilityID.LiveChat.composeButton)
            }
        }
        .frame(maxWidth: 480, maxHeight: 320)
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityID.LiveChat.overlay)
        .task(id: followedVideoId) {
            if let followedVideoId { await chat.run(videoId: followedVideoId) }
        }
        .sheet(item: $draft) { draft in
            PublicPostComposer(
                title: "Live Chat", videoId: draft.videoId, maxLength: LiveChatController.maxMessageLength
            ) { try await chat.send($0, videoId: draft.videoId) }
        }
    }

    @ViewBuilder private var content: some View {
        if !chat.messages.isEmpty {
            messageList
        } else if chat.state == .connecting {
            ProgressView()
        } else {
            Text(chat.state == .live ? "No messages yet." : "This video has no live chat right now.")
                .foregroundStyle(.secondary)
                .padding()
        }
    }

    private var messageList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(chat.messages) { message in
                    LiveChatRowView(message: message)
                }
                if chat.state == .unavailable {
                    Text("The live chat has ended.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding()
        }
        // Stays pinned to the newest message unless the viewer scrolls up.
        .defaultScrollAnchor(.bottom)
    }
}

private struct LiveChatRowView: View {
    let message: LiveChatMessage

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            AsyncImage(url: message.authorAvatarURL) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                Circle().fill(Color.secondary.opacity(0.3))
            }
            .frame(width: 24, height: 24)
            .clipShape(Circle())
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(message.author)
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundStyle(.secondary)
                Text(message.text)
                    .font(.callout)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
#endif
