import SmartTubeIOSCore
import SwiftUI

// MARK: - ChannelTabSection

/// The items of a channel tab, with its progress, error and empty states. Sits in the channel
/// page's scroll view.
struct ChannelTabSection<Item: Identifiable & Sendable, Content: View>: View where Item.ID: Sendable {
    let list: PagedList<Item>
    let emptyMessage: String
    let load: () async -> Void
    let loadMore: () async -> Void
    @ViewBuilder let content: ([Item]) -> Content

    var body: some View {
        VStack(spacing: 0) {
            if !list.items.isEmpty { content(list.items) }
            if list.isLoading {
                ProgressView().frame(maxWidth: .infinity).padding()
            } else if let error = list.error {
                VStack(spacing: 12) {
                    Text(error.localizedDescription)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button(String(localized: "Retry", bundle: .module)) {
                        Task { await list.items.isEmpty ? load() : loadMore() }
                    }
                }
                .frame(maxWidth: .infinity)
                .padding()
            } else if list.hasLoaded, list.items.isEmpty {
                Text(emptyMessage)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 40)
                    .accessibilityIdentifier(AccessibilityID.Channel.emptyTab)
            }
        }
        // Not `.task`: leaving the tab early would cancel the request and leave the list empty.
        .onAppear { Task { await load() } }
    }
}

// MARK: - ChannelSearchField

struct ChannelSearchField: View {
    @Binding var text: String
    let onSearch: (String) -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: AppSymbol.search)
                .foregroundStyle(.secondary)
            TextField(String(localized: "Search this channel", bundle: .module), text: $text)
                #if !os(tvOS)
            .textFieldStyle(.plain)
                #endif
                .submitLabel(.search)
                .onSubmit { onSearch(text) }
                .accessibilityIdentifier(AccessibilityID.Channel.searchField)
            if !text.isEmpty {
                Button {
                    text = ""
                    onSearch("")
                } label: {
                    Image(systemName: AppSymbol.xmarkCircle)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Clear Search", bundle: .module))
                .accessibilityIdentifier(AccessibilityID.Channel.clearSearchButton)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.secondary.opacity(0.15), in: RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal)
    }
}

// MARK: - ChannelPlaylistsGrid

struct ChannelPlaylistsGrid: View {
    let playlists: [PlaylistInfo]
    let onSelect: (PlaylistInfo) -> Void
    let onReachEnd: () -> Void

    #if os(tvOS)
    private static let columnCount = 4

    // Rows, not LazyVGrid: the focus engine can't reach its first row — see VideoGridSection.
    var body: some View {
        LazyVStack(alignment: .leading, spacing: videoGridRowSpacing) {
            ForEach(Array(stride(from: 0, to: playlists.count, by: Self.columnCount)), id: \.self) { start in
                HStack(alignment: .top, spacing: videoGridRowSpacing) {
                    ForEach(start..<start + Self.columnCount, id: \.self) { index in
                        if index < playlists.count {
                            button(playlists[index]).frame(maxWidth: .infinity)
                        } else {
                            Color.clear.frame(maxWidth: .infinity)
                        }
                    }
                }
            }
        }
        .padding()
        .focusSection()
    }
    #else
    @Environment(SettingsStore.self) private var store
    @Environment(\.isLandscapeLayout) private var isLandscapeLayout

    var body: some View {
        LazyVGrid(
            columns: videoGridColumns(store.settings, landscape: isLandscapeLayout), spacing: videoGridRowSpacing
        ) {
            ForEach(playlists) { button($0) }
        }
        .id(isLandscapeLayout)  // reset on column-count change — see VideoGridSection (#82)
        .padding()
    }
    #endif

    private func button(_ playlist: PlaylistInfo) -> some View {
        Button {
            onSelect(playlist)
        } label: {
            card(playlist)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(AccessibilityID.Channel.playlistCard(playlist.id))
        .onAppear {
            if playlist.id == playlists.last?.id { onReachEnd() }
        }
    }

    private func card(_ playlist: PlaylistInfo) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Color.secondary.opacity(0.2)
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay {
                    AsyncImage(url: playlist.thumbnailURL) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        Color.clear
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(alignment: .bottomTrailing) {
                    if let count = playlist.videoCount {
                        Label("\(count)", systemImage: AppSymbol.playlist)
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 3))
                            .foregroundStyle(.white)
                            .padding(4)
                    }
                }
            Text(playlist.title)
                .font(.subheadline.weight(.medium))
                .lineLimit(2, reservesSpace: true)
                .multilineTextAlignment(.leading)
                .padding(.horizontal, 2)
        }
        .contentShape(Rectangle())
    }
}

// MARK: - ChannelPostsList

struct ChannelPostsList: View {
    let posts: [ChannelPost]
    let onSelectVideo: (Video) -> Void
    let onSelectPlaylist: (PlaylistInfo) -> Void
    let onReachEnd: () -> Void

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(posts) { post in
                ChannelPostView(post: post, onSelectVideo: onSelectVideo, onSelectPlaylist: onSelectPlaylist)
                    .padding()
                    .onAppear {
                        if post.id == posts.last?.id { onReachEnd() }
                    }
                Divider()
            }
        }
    }
}

private struct ChannelPostView: View {
    let post: ChannelPost
    let onSelectVideo: (Video) -> Void
    let onSelectPlaylist: (PlaylistInfo) -> Void

    @State private var isExpanded = false
    private static let collapsedLineLimit = 6
    /// Above this many characters or line breaks, the text may not fit in the collapsed lines.
    private static let longTextLength = 220

    private var text: AttributedString {
        post.text.reduce(into: AttributedString()) { result, run in
            var part = AttributedString(run.text)
            part.link = run.url
            result += part
        }
    }

    private var isLong: Bool {
        let plain = post.text.map(\.text).joined()
        return plain.count > Self.longTextLength
            || plain.split(separator: "\n", omittingEmptySubsequences: false).count > Self.collapsedLineLimit
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if !post.text.isEmpty {
                Text(text)
                    .font(.subheadline)
                    .lineLimit(isExpanded ? nil : Self.collapsedLineLimit)
                if isLong {
                    Button(
                        isExpanded
                            ? String(localized: "Show less", bundle: .module)
                            : String(localized: "Read more", bundle: .module)
                    ) { isExpanded.toggle() }
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                }
            }
            attachment
            counts
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityID.Channel.post(post.id))
    }

    private var header: some View {
        HStack(spacing: 10) {
            AsyncImage(url: post.authorAvatarURL) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                Color.secondary.opacity(0.3)
            }
            .frame(width: 36, height: 36)
            .clipShape(Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(post.authorName).font(.subheadline.weight(.semibold))
                if let published = post.publishedText {
                    Text(published).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private var attachment: some View {
        if post.images.count == 1, let image = post.images.first {
            postImage(image)
        } else if !post.images.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Array(post.images.enumerated()), id: \.offset) { _, image in
                        postImage(image).frame(height: 260)
                    }
                }
            }
        }
        if let video = post.video {
            #if os(tvOS)
            VideoCardView(video: video, compact: true, onSelect: { onSelectVideo(video) })
            #else
            VideoCardView(video: video, compact: true)
                .onTapGesture { onSelectVideo(video) }
            #endif
        }
        if let playlist = post.playlist {
            Button {
                onSelectPlaylist(playlist)
            } label: {
                Label(playlist.title, systemImage: AppSymbol.playlist)
            }
        }
        if let poll = post.poll {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(poll.choices.enumerated()), id: \.offset) { _, choice in
                    Text(choice)
                        .font(.subheadline)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.4)))
                }
                if let votes = poll.totalVotes {
                    Text(votes).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func postImage(_ image: ChannelPost.Image) -> some View {
        AsyncImage(url: image.url) { loaded in
            loaded.resizable().scaledToFit()
        } placeholder: {
            Color.secondary.opacity(0.2)
        }
        .aspectRatio(image.aspectRatio, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private var counts: some View {
        HStack(spacing: 16) {
            if let likes = post.likeCount {
                Label(likes, systemImage: AppSymbol.thumbsUp)
            }
            #if !os(tvOS)
            // Comments on a post open on YouTube's own page.
            if let url = post.url {
                Link(destination: url) {
                    Label(
                        post.commentCount ?? String(localized: "Comments", bundle: .module),
                        systemImage: AppSymbol.postComments)
                }
            }
            #endif
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}
