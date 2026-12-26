#if os(iOS)
import SmartTubeIOSCore
import SwiftUI

// MARK: - WatchPageDetails

/// Title, counts, channel and the like, share and more buttons.
struct WatchPageDetails: View {
    let video: Video
    let page: WatchPageInfo?
    /// Nil while unknown or switched off.
    let votes: VoteCounts?
    /// Nil when signed out, when there is nobody to like as.
    let likeStatus: LikeStatus?
    /// Nil while unknown, which hides the button.
    let isSubscribed: Bool?
    let onDescription: () -> Void
    let onChannel: () -> Void
    let onSubscribe: () -> Void
    let onLike: () -> Void
    let onDislike: () -> Void
    /// Nil when this video can't be downloaded.
    let downloads: VideoDownloadService?
    let onMore: () -> Void

    /// Five of them, the picture and "Subscribed" just fit on most iPhones.
    private static let iconWidth: CGFloat = 38

    @State private var isConfirmingUnsubscribe = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: onDescription) {
                VStack(alignment: .leading, spacing: 6) {
                    title
                    summaryRow
                }
                .padding(.vertical, 12)
                .contentShape(Rectangle())
            }
            .accessibilityElement(children: .combine)
            .accessibilityHint(Text("Shows the description", bundle: .module))
            .accessibilityIdentifier(AccessibilityID.WatchPage.detailsButton)
            actionRow
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .padding(.horizontal, WatchPageLayout.sideMargin)
    }

    // MARK: - Title and counts

    /// One line that fades out where it doesn't fit.
    private var title: some View {
        Text(video.title)
            .font(.title3.bold())
            .lineLimit(1)
            .fixedSize()
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .clipped()
            .mask {
                LinearGradient(
                    stops: [.init(color: .black, location: 0.88), .init(color: .clear, location: 1)],
                    startPoint: .leading, endPoint: .trailing)
            }
            .accessibilityIdentifier(AccessibilityID.WatchPage.title)
    }

    private var summaryRow: some View {
        HStack(spacing: 8) {
            Text(channelName)
                .fontWeight(.bold)
                .truncationMode(.tail)
            ForEach(summaryParts, id: \.self) { part in
                Text(part)
                    .foregroundStyle(.white.opacity(0.65))
                    .fixedSize()
            }
            Text("more", bundle: .module)
                .fontWeight(.bold)
                .fixedSize()
        }
        .font(.footnote)
        .lineLimit(1)
    }

    private var channelName: String { page?.channelHandle ?? video.channelTitle }

    private var summaryParts: [String] {
        let likes = votes.map { String(localized: "\($0.likesText) likes", bundle: .module) }
        return [page?.viewsText ?? video.formattedViewCount, likes, page?.ageText ?? video.publishedTimeText]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
    }

    // MARK: - Channel and actions

    private var actionRow: some View {
        // The narrowest iPhones have no room for the download button. The more menu has it too.
        ViewThatFits(in: .horizontal) {
            actionRow(showsDownload: true)
            actionRow(showsDownload: false)
        }
    }

    private func actionRow(showsDownload: Bool) -> some View {
        HStack(spacing: 0) {
            Button(action: onChannel) {
                ChannelAvatar(url: page?.channelAvatarURL ?? video.channelAvatarURL, name: video.channelTitle)
                    .frame(width: 40, height: 40)
            }
            .disabled((page?.channelId ?? video.channelId ?? "").isEmpty)
            .accessibilityLabel(video.channelTitle)
            .accessibilityIdentifier(AccessibilityID.WatchPage.channelButton)
            if let isSubscribed {
                subscribeButton(isSubscribed: isSubscribed)
                    .padding(.leading, 12)
            }
            Spacer(minLength: 8)
            if let likeStatus {
                iconButton(
                    likeStatus == .like ? "\(AppSymbol.thumbsUp).fill" : AppSymbol.thumbsUp, "Like",
                    id: AccessibilityID.WatchPage.likeButton, isSelected: likeStatus == .like, action: onLike)
                iconButton(
                    likeStatus == .dislike ? "\(AppSymbol.thumbsDown).fill" : AppSymbol.thumbsDown, "Dislike",
                    id: AccessibilityID.WatchPage.dislikeButton, isSelected: likeStatus == .dislike, action: onDislike)
            }
            if let url = video.shareURL {
                ShareLink(item: url) { icon(AppSymbol.shareArrow) }
                    .accessibilityLabel(Text("Share", bundle: .module))
                    .accessibilityIdentifier(AccessibilityID.WatchPage.shareButton)
            }
            if showsDownload, let downloads {
                DownloadButton(video: video, downloads: downloads)
                    .font(.system(size: 20))
                    .frame(width: Self.iconWidth, height: 44)
                    .contentShape(Rectangle())
            }
            iconButton(
                AppSymbol.more, "More", id: AccessibilityID.WatchPage.moreButton, isSelected: false, action: onMore)
        }
        // The icons have a margin of their own.
        .padding(.trailing, -7)
    }

    private func subscribeButton(isSubscribed: Bool) -> some View {
        Button {
            if isSubscribed { isConfirmingUnsubscribe = true } else { onSubscribe() }
        } label: {
            Text(isSubscribed ? "Subscribed" : "Subscribe", bundle: .module)
                .font(.subheadline.weight(.semibold))
                .fixedSize()
                .foregroundStyle(isSubscribed ? .white : .black)
                .padding(.horizontal, 16)
                .frame(height: 36)
                .background(isSubscribed ? Color.white.opacity(0.15) : .white, in: Capsule())
        }
        .accessibilityIdentifier(AccessibilityID.WatchPage.subscribeButton)
        .confirmationDialog(
            Text("Unsubscribe from \(video.channelTitle)?", bundle: .module),
            isPresented: $isConfirmingUnsubscribe, titleVisibility: .visible
        ) {
            Button(role: .destructive, action: onSubscribe) { Text("Unsubscribe", bundle: .module) }
        }
    }

    private func icon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 20))
            .frame(width: Self.iconWidth, height: 44)
            .contentShape(Rectangle())
    }

    private func iconButton(
        _ symbol: String, _ label: LocalizedStringKey, id: String, isSelected: Bool, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) { icon(symbol) }
            .accessibilityLabel(Text(label, bundle: .module))
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityIdentifier(id)
    }
}

// MARK: - ChannelAvatar

/// The channel's picture, or its first letter while that is loading or unknown.
struct ChannelAvatar: View {
    let url: URL?
    let name: String

    var body: some View {
        AsyncImage(url: url) { image in
            image.resizable().scaledToFill()
        } placeholder: {
            Circle()
                .fill(.white.opacity(0.15))
                .overlay { Text(name.prefix(1).uppercased()).font(.headline) }
        }
        .clipShape(Circle())
    }
}
#endif
