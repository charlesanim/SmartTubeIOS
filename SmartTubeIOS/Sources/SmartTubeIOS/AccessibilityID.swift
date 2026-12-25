/// Accessibility identifiers, which UI tests use to find controls.
enum AccessibilityID {
    enum Settings {
        static let voteCountsToggle = "settings.voteCountsToggle"
        static let channelLink = "settings.channelLink"
        static let addAccountButton = "settings.addAccountButton"
        static let signInButton = "settings.signInButton"
        static let signOutButton = "settings.signOutButton"
        static let parkedAccountRow = "settings.parkedAccountRow"
        static let playOnTVButton = "settings.playOnTVButton"
    }

    enum Player {
        static let voteCountsRow = "player.moreMenu.voteCountsRow"
        static let likeRow = "player.moreMenu.likeRow"
        static let dislikeRow = "player.moreMenu.dislikeRow"
        static let liveChatRow = "player.moreMenu.liveChatRow"
        static let playOnTVRow = "player.moreMenu.playOnTVRow"
    }

    enum TOSPlayer {
        static let liveChatRow = "tosPlayer.moreMenu.liveChatRow"
        static let playOnTVRow = "tosPlayer.moreMenu.playOnTVRow"
    }

    enum LiveChat {
        static let overlay = "liveChat.overlay"
        static let closeButton = "liveChat.closeButton"
    }

    enum TVRemote {
        static let message = "tvRemote.message"
        static let fallbackButton = "tvRemote.fallbackButton"
        static let handOffButton = "tvRemote.handOffButton"
        static let doneButton = "tvRemote.doneButton"
        static let codeField = "tvRemote.codeField"
        static let linkButton = "tvRemote.linkButton"
        static let volumeSlider = "tvRemote.volumeSlider"
        static let disconnectButton = "tvRemote.disconnectButton"
        static let positionSlider = "tvRemote.positionSlider"
        static let playPauseButton = "tvRemote.playPauseButton"
        static let miniBarButton = "tvMiniBar.openButton"

        static func cast(named name: String) -> String { "tvRemote.cast.\(name)" }

        static func tv(named name: String) -> String { "tvRemote.tv.\(name)" }
    }
}
