#if os(iOS)
import SmartTubeIOSCore
import SwiftUI

// MARK: - Transcript

extension PlayerView {

    @ViewBuilder var moreMenuTranscriptRow: some View {
        if hasTranscript {
            Button {
                showMoreMenu = false
                showTranscript = true
            } label: {
                Label(String(localized: "Transcript", bundle: .module), systemImage: AppSymbol.transcript)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.primary)
            .accessibilityIdentifier(AccessibilityID.Player.transcriptRow)
            Divider()
        }
    }

    /// The captions of a stream that is still running only reach back a little.
    var hasTranscript: Bool { !vm.availableCaptions.isEmpty && vm.playerInfo?.isLiveNow != true }

    /// The room beside the video that the transcript takes in full screen.
    var transcriptSideWidth: CGFloat { showTranscript && !usesWatchPage ? 340 : 0 }

    /// Leaves the video uncovered: below it in portrait, at its side in full screen.
    @ViewBuilder func transcriptPanel(pageSize: CGSize) -> some View {
        if showTranscript {
            let videoHeight = WatchPageLayout.videoHeight(pageSize: pageSize, videoAspect: videoAspect)
            TranscriptPanel(
                vm: vm, videoId: vm.currentVideo?.id ?? video.id, onClose: { showTranscript = false }
            )
            .frame(
                maxWidth: usesWatchPage ? .infinity : transcriptSideWidth,
                // Clear of the progress bar on the video's edge.
                maxHeight: usesWatchPage ? max(pageSize.height - videoHeight - 8, 0) : .infinity
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            .transition(.move(edge: usesWatchPage ? .bottom : .trailing))
        }
    }
}
#endif
