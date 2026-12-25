#if !os(tvOS)
import SmartTubeIOSCore
import SwiftUI

// MARK: - Live chat

extension PlayerView {

    @ViewBuilder var moreMenuLiveChatRow: some View {
        if (vm.playerInfo?.video ?? video).isLive {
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
            .accessibilityIdentifier("player.moreMenu.liveChatRow")
            Divider()
        }
    }

    var liveChatOverlay: some View {
        LiveChatOverlayView(
            chat: vm.liveChat,
            videoId: (vm.playerInfo?.video ?? video).id,
            onDismiss: { showLiveChat = false }
        )
    }
}
#endif
