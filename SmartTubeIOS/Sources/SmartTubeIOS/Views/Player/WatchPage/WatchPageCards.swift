#if os(iOS)
import SmartTubeIOSCore
import SwiftUI

// MARK: - WatchPageCard

/// A rounded card in the row between the details and the related videos.
private struct WatchPageCard<Content: View>: View {
    let title: LocalizedStringKey
    var count: String?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text(title, bundle: .module).fontWeight(.bold)
                if let count { Text(count).foregroundStyle(.white.opacity(0.65)) }
            }
            .font(.subheadline)
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(12)
        .background(.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
        .contentShape(Rectangle())
    }
}

// MARK: - CommentsCard

struct CommentsCard: View {
    let comment: Comment?
    let count: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            WatchPageCard(title: "Comments", count: count) {
                if let comment {
                    HStack(alignment: .top, spacing: 10) {
                        ChannelAvatar(url: comment.authorAvatarURL, name: comment.author)
                            .frame(width: 24, height: 24)
                        Text(comment.text)
                            .font(.footnote)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(AccessibilityID.WatchPage.commentsCard)
    }
}

// MARK: - LiveChatCard

struct LiveChatCard: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            WatchPageCard(title: "Live Chat") {
                Label {
                    Text("Open the chat", bundle: .module)
                } icon: {
                    Image(systemName: AppSymbol.liveChat)
                }
                .font(.footnote)
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(AccessibilityID.WatchPage.liveChatCard)
    }
}

// MARK: - TranscriptCard

struct TranscriptCard: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            WatchPageCard(title: "Transcript") {
                Label {
                    Text("Read or search what is said", bundle: .module)
                } icon: {
                    Image(systemName: AppSymbol.transcript)
                }
                .font(.footnote)
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(AccessibilityID.WatchPage.transcriptCard)
    }
}

// MARK: - ChaptersCard

struct ChaptersCard: View {
    let vm: PlaybackViewModel

    var body: some View {
        WatchPageCard(title: "Chapters", count: "\(vm.chapters.count)") {
            HStack(spacing: 0) {
                Text(vm.currentChapter?.title ?? vm.chapters.first?.title ?? "")
                    .font(.footnote)
                    .lineLimit(2)
                Spacer(minLength: 8)
                button(
                    AppSymbol.previousChapter, "Previous Chapter",
                    id: AccessibilityID.WatchPage.previousChapterButton, isEnabled: vm.hasPreviousChapter,
                    action: vm.skipToPreviousChapter)
                button(
                    AppSymbol.nextChapter, "Next Chapter", id: AccessibilityID.WatchPage.nextChapterButton,
                    isEnabled: vm.hasNextChapter, action: vm.skipToNextChapter)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityID.WatchPage.chaptersCard)
    }

    private func button(
        _ symbol: String, _ label: LocalizedStringKey, id: String, isEnabled: Bool, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .opacity(isEnabled ? 1 : 0.35)
                .frame(width: 44, height: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .accessibilityLabel(Text(label, bundle: .module))
        .accessibilityIdentifier(id)
    }
}

// MARK: - RelatedVideoCard

/// A related video: an edge-to-edge thumbnail with the title and channel below it.
struct RelatedVideoCard: View {
    let video: Video
    let onSelect: () -> Void
    let onAddToQueue: () -> Void
    /// Nil when signed out.
    let onWatchLater: (() -> Void)?

    var body: some View {
        VStack(spacing: 0) {
            Button(action: onSelect) { thumbnail }
                .accessibilityHidden(true)
            HStack(alignment: .top, spacing: 0) {
                Button(action: onSelect) { details }
                    .accessibilityIdentifier(AccessibilityID.WatchPage.relatedCard)
                menu
            }
            .padding(.leading, WatchPageLayout.sideMargin)
            .padding(.top, 10)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
    }

    private var thumbnail: some View {
        Color.clear
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay {
                ThumbnailFillView(
                    primaryURL: video.maxResThumbnailURL, fallbackURLs: video.highResThumbnailFallbackURLs)
            }
            .clipped()
            .overlay(alignment: .bottomTrailing) {
                if let badge {
                    Text(badge)
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(
                            video.isLive ? Color.red : .black.opacity(0.7), in: RoundedRectangle(cornerRadius: 5)
                        )
                        .padding(8)
                }
            }
            .contentShape(Rectangle())
    }

    private var badge: String? {
        if video.isLive { return String(localized: "LIVE", bundle: .module) }
        return video.formattedDuration.isEmpty ? nil : video.formattedDuration
    }

    private var details: some View {
        HStack(alignment: .top, spacing: 12) {
            ChannelAvatar(url: video.channelAvatarURL, name: video.channelTitle)
                .frame(width: 36, height: 36)
            VStack(alignment: .leading, spacing: 4) {
                Text(video.title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(2)
                Text(summary)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.65))
                    .lineLimit(2)
            }
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(Rectangle())
    }

    private var summary: String {
        [video.channelTitle, video.formattedViewCount, video.publishedTimeText ?? ""]
            .filter { !$0.isEmpty }
            .joined(separator: " • ")
    }

    private var menu: some View {
        Menu {
            Button(action: onAddToQueue) {
                Label(String(localized: "Add to Queue", bundle: .module), systemImage: AppSymbol.addToQueue)
            }
            if let onWatchLater {
                Button(action: onWatchLater) {
                    Label(String(localized: "Save to Watch Later", bundle: .module), systemImage: AppSymbol.watchLater)
                }
            }
            if let url = video.shareURL { ShareLink(item: url) }
        } label: {
            Image(systemName: AppSymbol.more)
                .frame(width: 44, height: 36)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(Text("More", bundle: .module))
    }
}
#endif
