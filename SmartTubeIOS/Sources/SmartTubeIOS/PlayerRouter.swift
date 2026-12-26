#if os(iOS)
import Foundation
import SmartTubeIOSCore

// MARK: - PlayerRouter
//
// Single "open this video" decision point for iOS.
//
// Every place in the app that lets the user tap a video (Home, Search, Browse,
// Channel, Playlist, Library, RSS, and the deep-link / Share-Extension handlers
// in RootView) calls `open(video:api:)` instead of reaching into
// `PlayerStateStore` or `TOSPlayerStateStore` directly. That keeps the
// TOS-vs-AVPlayer routing decision — and the mini-player conflict rule — in one
// place instead of duplicated across every view.
//
// Routing rules:
//   - While a TV is connected (PlayerStateStore.remote), the video plays there. Incognito
//     videos stay on the phone, since the TV would add them to its own watch history. So do
//     Shorts, which the phone plays in a vertical feed.
//   - If `settings.useTOSPlayerOnIOS` is true (off by default), and this video
//     isn't opened from the downloads and hasn't previously hit a fatal embed
//     error (TOSPlayerStateStore.fallbackVideoId), present the WKWebView-based
//     TOS-compliant player.
//   - Otherwise present the AVPlayer-based pipeline.
// In both cases, any active mini-player for the *other* pipeline is stopped
// first — AVPlayer and TOS playback are mutually exclusive.
@MainActor
@Observable
public final class PlayerRouter {
    private let playerState: PlayerStateStore
    private let tosState: TOSPlayerStateStore
    private let settingsStore: SettingsStore

    public init(playerState: PlayerStateStore, tosState: TOSPlayerStateStore, settingsStore: SettingsStore) {
        self.playerState = playerState
        self.tosState = tosState
        self.settingsStore = settingsStore
    }

    /// Open `video` in whichever player pipeline is currently preferred.
    /// `incognito` (#94) skips recording this video to watch history / resume
    /// position in either pipeline.
    public func open(video: Video, api: InnerTubeAPI, incognito: Bool = false) {
        if playerState.remote.isConnected && !incognito && !video.isShort {
            if playerState.presentation != .hidden { playerState.stop() }
            if tosState.presentation != .hidden { tosState.stop() }
            // Tells whether to keep a watch history.
            playerState.vm.updateSettings(settingsStore.settings)
            playerState.remote.resume(video)
            return
        }
        // The embedded player can only stream, so a downloaded video doesn't go there.
        if settingsStore.settings.useTOSPlayerOnIOS && !video.isDownloaded && tosState.fallbackVideoId != video.id {
            if playerState.presentation != .hidden { playerState.stop() }
            tosState.play(video: video, api: api, incognito: incognito)
            return
        }
        if tosState.presentation != .hidden { tosState.stop() }
        // load() runs before PlayerView appears and syncs settings, so hand them over first —
        // otherwise the first video ignores e.g. a disabled watch history.
        playerState.vm.updateSettings(settingsStore.settings)
        playerState.play(video: video, incognito: incognito)
    }
}
#endif  // os(iOS)
