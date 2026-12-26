#if os(iOS)
import SmartTubeIOSCore
import SwiftUI

// MARK: - DownloadMenuItem

/// The download commands for a menu: those that fit what the download does at the moment.
struct DownloadMenuItem: View {
    let video: Video
    let downloads: VideoDownloadService
    var onSelect: () -> Void = {}
    @State private var store = DownloadStore.shared

    private var isKnown: Bool { store.contains(video.id) || downloads.phase(of: video.id) != nil }

    var body: some View {
        if isKnown {
            Button {
                downloads.isShowingList = true
                onSelect()
            } label: {
                Label(String(localized: "Show in Downloads", bundle: .module), systemImage: AppSymbol.library)
            }
        }
        if store.contains(video.id) {
            Button(role: .destructive) {
                store.remove(videoId: video.id)
                onSelect()
            } label: {
                Label(String(localized: "Delete Download", bundle: .module), systemImage: AppSymbol.delete)
            }
        } else if let phase = downloads.phase(of: video.id), !phase.isFailed {
            Button {
                downloads.cancel(video.id)
                onSelect()
            } label: {
                Label(String(localized: "Cancel Download", bundle: .module), systemImage: AppSymbol.xmark)
            }
        } else {
            Button {
                downloads.download(video)
                onSelect()
            } label: {
                Label(String(localized: "Download", bundle: .module), systemImage: AppSymbol.download)
            }
        }
    }
}

// MARK: - DownloadButton

/// Starts a download with one tap, then shows how far it is. After that, a tap offers to show or undo it.
struct DownloadButton: View {
    let video: Video
    let downloads: VideoDownloadService
    @State private var store = DownloadStore.shared
    @State private var isConfirming = false

    private var phase: VideoDownloadService.Phase? { downloads.phase(of: video.id) }
    private var isDownloaded: Bool { store.contains(video.id) }
    private var isActive: Bool { phase.map { !$0.isFailed } ?? false }

    var body: some View {
        Button {
            if isDownloaded || isActive { isConfirming = true } else { downloads.download(video) }
        } label: {
            if isDownloaded {
                Image(systemName: AppSymbol.downloaded)
            } else if let phase, !phase.isFailed {
                DownloadProgressRing(phase: phase).frame(width: 22, height: 22)
            } else {
                Image(systemName: AppSymbol.download)
            }
        }
        .accessibilityLabel(
            isDownloaded
                ? Text("Downloaded", bundle: .module)
                : isActive ? Text("Downloading…", bundle: .module) : Text("Download", bundle: .module)
        )
        .accessibilityIdentifier(AccessibilityID.WatchPage.downloadButton)
        .confirmationDialog(
            Text(isDownloaded ? "Downloaded" : "Downloading…", bundle: .module), isPresented: $isConfirming
        ) {
            DownloadMenuItem(video: video, downloads: downloads)
        }
    }
}

// MARK: - DownloadProgressRing

struct DownloadProgressRing: View {
    let phase: VideoDownloadService.Phase

    var body: some View {
        if case .downloading(let done) = phase {
            Circle()
                .stroke(.secondary.opacity(0.4), lineWidth: 2.5)
                .overlay {
                    Circle()
                        .trim(from: 0, to: done)
                        .stroke(.primary, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                .animation(.linear(duration: 0.3), value: done)
        } else {
            ProgressView()
        }
    }
}

extension VideoDownloadService.Phase {
    var isFailed: Bool {
        if case .failed = self { true } else { false }
    }
}
#endif
