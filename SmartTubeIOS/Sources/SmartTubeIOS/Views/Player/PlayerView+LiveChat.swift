#if !os(tvOS)
import SmartTubeIOSCore
import SwiftUI

// MARK: - Live chat

extension PlayerView {

    @ViewBuilder var moreMenuLiveChatRow: some View {
        if (vm.playerInfo?.video ?? vm.currentVideo ?? video).isLive {
            Button {
                showMoreMenu = false
                showLiveChat = true
            } label: {
                Label("Live Chat", systemImage: AppSymbol.liveChat)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.primary)
            .accessibilityIdentifier(AccessibilityID.Player.liveChatRow)
            Divider()
        }
    }

    var liveChatOverlay: some View {
        LiveChatOverlayView(
            chat: vm.liveChat,
            // `video` is the one this view opened with; `playerInfo` is empty while the next one loads.
            videoId: vm.currentVideo?.id ?? video.id,
            canPost: authService.isSignedIn && !vm.isIncognito,
            onDismiss: { showLiveChat = false }
        )
    }
}
#endif
