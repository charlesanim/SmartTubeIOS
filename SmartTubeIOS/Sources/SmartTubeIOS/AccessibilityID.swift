/// Accessibility identifiers, which UI tests use to find controls.
enum AccessibilityID {
    enum Settings {
        static let voteCountsToggle = "settings.voteCountsToggle"
        static let learnMoreButton = "settings.learnMoreButton"
        /// The row that opens a page of Settings.
        static func page(_ name: String) -> String { "settings.page.\(name)" }
        static let channelLink = "settings.channelLink"
        static let addAccountButton = "settings.addAccountButton"
        static let signInButton = "settings.signInButton"
        static let signOutButton = "settings.signOutButton"
        static let parkedAccountRow = "settings.parkedAccountRow"
        static let playOnTVButton = "settings.playOnTVButton"
        static let newVideoAlertsToggle = "settings.newVideoAlertsToggle"
        static let newVideoAlertsShortsToggle = "settings.newVideoAlertsShortsToggle"
        static let newVideoAlertsChannelsLink = "settings.newVideoAlertsChannelsLink"
        static let shortsAutoScrollToggle = "settings.shortsAutoScrollToggle"
        static let shortsSponsorBlockToggle = "settings.shortsSponsorBlockToggle"
        static let shortsFillScreenToggle = "settings.shortsFillScreenToggle"
        static let hideShortsTabToggle = "settings.hideShortsTabToggle"
        static let thumbnailCacheLimitPicker = "settings.thumbnailCacheLimitPicker"
        static let clearCacheButton = "settings.clearCacheButton"
        static let infoDoneButton = "settings.info.doneButton"
        static let seekBackRow = "settings.seekBackRow"
        static let seekForwardRow = "settings.seekForwardRow"
        static let endOfVideoPicker = "settings.endOfVideoPicker"
        static let useTOSPlayerOnIOSToggle = "settings.useTOSPlayerOnIOSToggle"
        static let preferredQualityPicker = "settings.preferredQualityPicker"
        static let preferredAudioLanguageRow = "settings.preferredAudioLanguageRow"
        static let preferH264Toggle = "settings.preferH264Toggle"
        static let playbackSpeedSlider = "settings.playbackSpeedSlider"
        static let clearLocalHistoryButton = "settings.clearLocalHistoryButton"
        static let iCloudSyncToggle = "settings.iCloudSyncToggle"
        static let themeRow = "settings.themeRow"
        static let accentColorPicker = "settings.accentColorPicker"
        static let thumbnailStylePicker = "settings.thumbnailStylePicker"
        static let gridColumnsPortraitPicker = "settings.gridColumnsPortraitPicker"
        static let gridColumnsLandscapePicker = "settings.gridColumnsLandscapePicker"
        static let disableLiquidGlassToggle = "settings.disableLiquidGlassToggle"
        static let hideShortsToggle = "settings.hideShortsToggle"
        static let hideLiveShortsToggle = "settings.hideLiveShortsToggle"
        static let hideVideoPremieresToggle = "settings.hideVideoPremieresToggle"
        static let perDeviceRecommendationsToggle = "settings.perDeviceRecommendationsToggle"
        static let hideWatchedVideosToggle = "settings.hideWatchedVideosToggle"
        static let hideMostRelevantSectionToggle = "settings.hideMostRelevantSectionToggle"
        static let hideWatchedThresholdStepper = "settings.hideWatchedThresholdStepper"
        static let visibleSectionsLink = "settings.visibleSectionsLink"
        static let sponsorBlockToggle = "settings.sponsorBlockToggle"
        static let sponsorBlockExcludedChannels = "settings.sponsorBlockExcludedChannels"
        static let setPINButton = "settings.setPINButton"
        static let changePINButton = "settings.changePINButton"
        static let removePINButton = "settings.removePINButton"
        static let useTOSPlayerOnMacToggle = "settings.useTOSPlayerOnMacToggle"
        static let disableAnalyticsToggle = "settings.disableAnalyticsToggle"
        static let sendDiagnosticReportButton = "settings.sendDiagnosticReportButton"
        static let resetAllButton = "settings.resetAllButton"
        /// What SponsorBlock does with one kind of segment.
        static func sponsorBlockAction(_ category: String) -> String { "settings.sponsorBlock.\(category)" }
    }

    enum VideoCard {
        static func card(_ videoId: String) -> String { "video.card.\(videoId)" }
        static let title = "video.card.title"
        static let channelName = "video.card.channelName"
    }

    enum Shorts {
        static func card(_ videoId: String) -> String { "shorts.card.\(videoId)" }
        static let tab = "shorts.tab"
        static let loadingCover = "shorts.loadingCover"
        static let controlsOverlay = "shorts.controlsOverlay"
        static let errorBanner = "shorts.errorBanner"
        static let emptyState = "shorts.emptyState"
        static let indexLabel = "shorts.indexLabel"
        static let backButton = "shorts.backButton"
        static let channelButton = "shorts.channelButton"
        static let subscribeButton = "shorts.subscribeButton"
        static let title = "shorts.title"
        static let likeButton = "shorts.likeButton"
        static let dislikeButton = "shorts.dislikeButton"
        static let commentsButton = "shorts.commentsButton"
        static let shareButton = "shorts.shareButton"
        static let moreButton = "shorts.moreButton"
        static let progressBar = "shorts.progressBar"
        static let commentsSheet = "shorts.commentsSheet"
        static let autoScrollToggle = "shorts.autoScrollToggle"
        static let searchButton = "shorts.searchButton"
        static let moreSheet = "shorts.moreSheet"
        static let descriptionAction = "shorts.action.description"
        static let saveToPlaylistAction = "shorts.action.saveToPlaylist"
        static let clearScreenAction = "shorts.action.clearScreen"
        static let captionsAction = "shorts.action.captions"
        static let playbackSpeedAction = "shorts.action.playbackSpeed"
        static let dontRecommendChannelAction = "shorts.action.dontRecommendChannel"
        static let reportAction = "shorts.action.report"
        static let descriptionSheet = "shorts.descriptionSheet"
        static let toast = "shorts.toast"
    }

    enum Player {
        static let voteCountsRow = "player.moreMenu.voteCountsRow"
        static let likeRow = "player.moreMenu.likeRow"
        static let dislikeRow = "player.moreMenu.dislikeRow"
        static let liveChatRow = "player.moreMenu.liveChatRow"
        static let playOnTVRow = "player.moreMenu.playOnTVRow"
        static let transcriptRow = "player.moreMenu.transcriptRow"
    }

    /// The portrait page: controls on the video, details and related videos below it. Controls
    /// that the full-screen player has too keep the identifier they have there.
    enum WatchPage {
        static let backButton = "player.backButton"
        static let playPauseButton = "player.playPauseButton"
        static let previousButton = "player.prevBtn"
        static let nextButton = "player.nextBtn"
        static let currentTime = "player.currentTimeLabel"
        static let duration = "player.durationLabel"
        static let fullScreenButton = "player.landscapeLockButton"
        static let progressBar = "player.progressBar"
        static let channelButton = "player.channelName"
        static let moreButton = "player.moreButton"
        static let previousChapterButton = "player.prevChapterBtn"
        static let nextChapterButton = "player.nextChapterBtn"
        static let quickAccessRow = "player.quickAccessRow"
        static let speedRow = "player.quickAccess.speed"
        static let qualityRow = "player.quickAccess.quality"
        static let audioTrackRow = "player.quickAccess.audioTrack"
        static let sleepTimerRow = "player.quickAccess.sleepTimer"
        static let audioOnlyRow = "player.audioOnlyButton"
        static let pipRow = "player.pipButton"
        static let autoplayButton = "watchPage.autoplayButton"
        static let playOnTVButton = "watchPage.playOnTVButton"
        static let captionsButton = "watchPage.captionsButton"
        static let settingsButton = "watchPage.settingsButton"
        static let title = "watchPage.title"
        static let detailsButton = "watchPage.detailsButton"
        static let subscribeButton = "watchPage.subscribeButton"
        static let likeButton = "watchPage.likeButton"
        static let dislikeButton = "watchPage.dislikeButton"
        static let shareButton = "watchPage.shareButton"
        static let downloadButton = "watchPage.downloadButton"
        static let commentsCard = "watchPage.commentsCard"
        static let chaptersCard = "watchPage.chaptersCard"
        static let liveChatCard = "watchPage.liveChatCard"
        static let transcriptCard = "watchPage.transcriptCard"
        static let relatedCard = "watchPage.relatedCard"
    }

    enum Downloads {
        static let emptyState = "downloads.emptyState"
        static let menuRow = "player.moreMenu.downloadButton"

        static func row(_ id: String) -> String { "downloads.videoRow.\(id)" }
    }

    enum Channel {
        static let newVideoAlertsButton = "channel.newVideoAlertsButton"
        static let searchField = "channel.searchField"
        static let clearSearchButton = "channel.clearSearchButton"
        static let emptyTab = "channel.emptyTab"

        static func playlistCard(_ id: String) -> String { "channel.playlist.\(id)" }

        static func post(_ id: String) -> String { "channel.post.\(id)" }
    }

    enum Playlist {
        static let newButton = "playlist.newButton"
        static let nameField = "playlist.nameField"
        static let editMenu = "playlist.editMenu"
        static let renameButton = "playlist.renameButton"
        static let deleteButton = "playlist.deleteButton"
    }

    enum TOSPlayer {
        static let liveChatRow = "tosPlayer.moreMenu.liveChatRow"
        static let playOnTVRow = "tosPlayer.moreMenu.playOnTVRow"
    }

    enum LiveChat {
        static let overlay = "liveChat.overlay"
        static let closeButton = "liveChat.closeButton"
        static let composeButton = "liveChat.composeButton"
    }

    enum Comments {
        static let sortMenu = "comments.sortMenu"
        static let repliesButton = "comments.repliesButton"
        static let replyButton = "comments.replyButton"
        static let addButton = "comments.addButton"
    }

    enum Composer {
        static let textField = "composer.textField"
        static let postButton = "composer.postButton"
        static let cancelButton = "composer.cancelButton"
        static let errorMessage = "composer.errorMessage"
    }

    enum Transcript {
        static let panel = "transcript.panel"
        static let closeButton = "transcript.closeButton"
        static let languageMenu = "transcript.languageMenu"
        static let searchField = "transcript.searchField"
        static let followButton = "transcript.followButton"
        static let line = "transcript.line"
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
