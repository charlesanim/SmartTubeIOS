/// Accessibility identifiers, which UI tests use to find controls.
enum AccessibilityID {
    enum Settings {
        static let voteCountsToggle = "settings.voteCountsToggle"
    }

    enum Player {
        static let voteCountsRow = "player.moreMenu.voteCountsRow"
        static let likeRow = "player.moreMenu.likeRow"
        static let dislikeRow = "player.moreMenu.dislikeRow"
        static let liveChatRow = "player.moreMenu.liveChatRow"
    }

    enum TOSPlayer {
        static let liveChatRow = "tosPlayer.moreMenu.liveChatRow"
    }

    enum LiveChat {
        static let overlay = "liveChat.overlay"
        static let closeButton = "liveChat.closeButton"
    }
}
