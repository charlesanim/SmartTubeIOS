#if os(iOS)
import SmartTubeIOSCore
import SwiftUI

// MARK: - DownloadsView

/// The downloaded videos, which play without a connection, below those still on their way.
struct DownloadsView: View {
    @Environment(PlayerStateStore.self) private var playerState
    @Environment(PlayerRouter.self) private var playerRouter
    @Environment(\.innerTubeAPI) private var api
    @State private var store = DownloadStore.shared
    @State private var videoToDelete: DownloadedVideo?

    private var downloads: VideoDownloadService { playerState.downloads }

    private var entries: [DownloadedVideo] { store.entries.sorted { $0.downloadedAt > $1.downloadedAt } }

    var body: some View {
        if downloads.items.isEmpty, store.entries.isEmpty {
            emptyState
        } else {
            List {
                ForEach(downloads.items) { item in
                    ActiveDownloadRow(item: item, downloads: downloads)
                        .listRowBackground(Color.clear)
                }
                ForEach(entries) { entry in
                    Button {
                        playerRouter.open(video: entry.video, api: api)
                    } label: {
                        DownloadedVideoRow(entry: entry, thumbnailFile: store.thumbnailFileURL(for: entry.videoId))
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(Color.clear)
                    .accessibilityIdentifier(AccessibilityID.Downloads.row(entry.videoId))
                    .swipeActions {
                        Button(role: .destructive) {
                            store.remove(videoId: entry.videoId)
                        } label: {
                            Text("Delete", bundle: .module)
                        }
                    }
                    .contextMenu {
                        // The share sheet can also save the video to Photos or Files.
                        ShareLink(item: entry.fileURL) {
                            Label(String(localized: "Save or Share…", bundle: .module), systemImage: AppSymbol.share)
                        }
                        Button(role: .destructive) {
                            videoToDelete = entry
                        } label: {
                            Label(String(localized: "Delete Download", bundle: .module), systemImage: AppSymbol.delete)
                        }
                    }
                }
            }
            .listStyle(.plain)
            .alert(
                Text("Delete Download", bundle: .module),
                isPresented: Binding(get: { videoToDelete != nil }, set: { if !$0 { videoToDelete = nil } }),
                presenting: videoToDelete
            ) { entry in
                Button(role: .destructive) {
                    store.remove(videoId: entry.videoId)
                } label: {
                    Text("Delete", bundle: .module)
                }
                Button(role: .cancel) {
                } label: {
                    Text("Cancel", bundle: .module)
                }
            } message: { _ in
                Text(
                    "This video will be removed from your device. You can re-download it from the player.",
                    bundle: .module)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 16) {
            Image(systemName: "arrow.down.to.line.circle")
                .font(.system(size: 52))
                .foregroundStyle(.secondary)
            Text("No Downloaded Videos", bundle: .module)
                .font(.title3)
                .foregroundStyle(.secondary)
            Text("Download a video from the player to watch it offline.", bundle: .module)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityID.Downloads.emptyState)
    }
}

// MARK: - Rows

private struct ActiveDownloadRow: View {
    let item: VideoDownloadService.Item
    let downloads: VideoDownloadService

    var body: some View {
        HStack(spacing: 12) {
            DownloadThumbnail(url: item.video.thumbnailURL)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.video.title)
                    .font(.subheadline)
                    .lineLimit(2)
                Text(status)
                    .font(.caption)
                    .foregroundStyle(item.phase.isFailed ? .red : .secondary)
                if case .downloading(let done) = item.phase { ProgressView(value: done) }
            }
            Spacer(minLength: 0)
            if item.phase.isFailed {
                iconButton(AppSymbol.replay, "Try Again") { downloads.download(item.video) }
            }
            iconButton(AppSymbol.xmark, "Cancel Download") { downloads.cancel(item.id) }
        }
        // The row must not act as one button.
        .buttonStyle(.borderless)
        .padding(.vertical, 4)
    }

    private var status: String {
        switch item.phase {
        case .preparing: String(localized: "Preparing…", bundle: .module)
        case .downloading(let done): done.formatted(.percent.precision(.fractionLength(0)))
        case .saving: String(localized: "Saving…", bundle: .module)
        case .failed(let reason): reason
        }
    }

    private func iconButton(
        _ symbol: String, _ label: LocalizedStringKey, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol).frame(width: 36, height: 44)
        }
        .accessibilityLabel(Text(label, bundle: .module))
    }
}

private struct DownloadedVideoRow: View {
    let entry: DownloadedVideo
    let thumbnailFile: URL

    var body: some View {
        HStack(spacing: 12) {
            DownloadThumbnail(url: thumbnailFile)
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.title)
                    .font(.subheadline)
                    .lineLimit(2)
                Text(entry.channelTitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(details)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    private var details: String {
        let size = (try? entry.fileURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
        return [
            entry.duration > 0 ? formatDuration(entry.duration) : nil,
            size.map { Int64($0).formatted(.byteCount(style: .file)) },
            entry.downloadedAt.formatted(date: .abbreviated, time: .omitted),
        ]
        .compactMap { $0 }
        .joined(separator: " · ")
    }
}

private struct DownloadThumbnail: View {
    let url: URL?

    var body: some View {
        AsyncImage(url: url) { image in
            image.resizable().scaledToFill()
        } placeholder: {
            Rectangle().fill(.secondary.opacity(0.3))
        }
        .frame(width: 100, height: 56)
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}
#endif
