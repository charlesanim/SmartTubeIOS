#if os(iOS)
import SmartTubeIOSCore
import SwiftUI

// MARK: - Play on TV

extension PlayerView {

    var moreMenuTVRow: some View {
        VStack(spacing: 0) {
            Button {
                showMoreMenu = false
                showTVSheet = true
            } label: {
                Label("Play on TV", systemImage: AppSymbol.tv)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.primary)
            .accessibilityIdentifier(AccessibilityID.Player.playOnTVRow)
            Divider()
        }
    }

    var tvHandoff: TVHandoff {
        TVHandoff(
            // Auto-advance changes the video under the view, so ask the view model first.
            video: { vm.playerInfo?.video ?? playerState.currentVideo ?? video },
            position: { vm.currentTime },
            pausePhone: { if vm.isPlaying { vm.togglePlayPause() } }
        )
    }
}
#endif
