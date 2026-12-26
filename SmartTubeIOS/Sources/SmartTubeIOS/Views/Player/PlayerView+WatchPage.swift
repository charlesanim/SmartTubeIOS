#if os(iOS)
import AVKit
import SmartTubeIOSCore
import SwiftUI

private let watchPageLog = CrashlyticsLogger(category: "Player")

// MARK: - Portrait watch page
//
// On an iPhone held upright the video sits at the top, with its details, comments and related
// videos below it. In every other shape the video fills the screen, as it does on iPad.

extension PlayerView {

    var usesWatchPage: Bool { horizontalSizeClass == .compact && verticalSizeClass == .regular }

    /// The video as it is now: auto-advance changes it under the view.
    var shownVideo: Video {
        let opened = vm.currentVideo ?? video
        // The player's answer has the description, but no age and sometimes no channel.
        guard var loaded = vm.playerInfo?.video, loaded.id == opened.id else { return opened }
        if loaded.publishedTimeText == nil { loaded.publishedTimeText = opened.publishedTimeText }
        if loaded.channelTitle.isEmpty { loaded.channelTitle = opened.channelTitle }
        if loaded.channelId == nil { loaded.channelId = opened.channelId }
        if loaded.channelAvatarURL == nil { loaded.channelAvatarURL = opened.channelAvatarURL }
        return loaded
    }

    /// A stream that is still running has no end to download to.
    var canDownload: Bool { !(vm.playerInfo?.isLiveNow ?? shownVideo.isLive) }

    private var shownChannelId: String? { vm.watchPage?.channelId ?? shownVideo.channelId }

    // MARK: - Layout

    /// Places `stage`, the video with everything on it, for the current shape. It must stay the same
    /// view in both shapes, or rotating would rebuild the player layer.
    func watchPageLayout<Stage: View>(size: CGSize, @ViewBuilder stage: () -> Stage) -> some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 0) {
                stage()
                    .frame(
                        height: usesWatchPage
                            ? WatchPageLayout.videoHeight(pageSize: size, videoAspect: videoAspect) : nil
                    )
                    .overlay(alignment: .bottom) {
                        if usesWatchPage, vm.duration > 0, !shownVideo.isLive {
                            WatchPageProgressBar(vm: vm)
                                .offset(y: WatchPageProgressBar.touchHeight / 2)
                        }
                    }
                    .padding(.trailing, transcriptSideWidth)
                    // The progress bar reaches over the page.
                    .zIndex(1)
                if usesWatchPage { watchPage }
            }
            transcriptPanel(pageSize: size)
            overlayStack
        }
        .animation(.easeOut(duration: 0.2), value: showTranscript)
    }

    var videoAspect: CGFloat? {
        guard let format = vm.selectedFormat ?? vm.availableFormats.first, format.width > 0, format.height > 0
        else { return nil }
        return CGFloat(format.width) / CGFloat(format.height)
    }

    // MARK: - Controls on the video

    var watchPageControls: some View {
        WatchPageControls(
            vm: vm,
            isLive: shownVideo.isLive,
            isAutoplayOn: Binding(
                get: { store.settings.autoplayEnabled },
                set: {
                    store.settings.autoplayEnabled = $0
                    vm.updateSettings(store.settings)
                    vm.showControls()
                }
            ),
            onMinimize: closeOrMinimize,
            // As in the more menu: a TV would record an incognito video, and Shorts stay on the phone.
            onPlayOnTV: vm.isIncognito || shownVideo.isShort ? nil : { showTVSheet = true },
            onCaptions: { showCaptionPicker = true },
            onSettings: { showPlaybackSettings = true },
            onFullScreen: { isLandscapeLocked = true },
            onDoubleTap: handleDoubleTap)
    }

    func closeOrMinimize() {
        if store.settings.miniPlayerEnabled { playerState.minimize() } else { playerState.stop() }
    }

    /// Seeks in the outer thirds of the video, and changes how it fills the screen in the middle.
    func handleDoubleTap(atFraction x: CGFloat) {
        if x < 1.0 / 3.0 {
            vm.seekRelative(seconds: -Double(store.settings.seekBackSeconds))
            seekToastMessage = "← \(store.settings.seekBackSeconds)s"
        } else if x > 2.0 / 3.0 {
            vm.seekRelative(seconds: Double(store.settings.seekForwardSeconds))
            seekToastMessage = "\(store.settings.seekForwardSeconds)s →"
        } else if videoZoom.isZoomed {
            withAnimation(.easeOut(duration: 0.2)) { videoZoom = VideoZoom() }
        } else {
            let newMode: AppSettings.VideoGravityMode = store.settings.videoGravityMode == .fit ? .fill : .fit
            store.settings.videoGravityMode = newMode
            scaleToast = newMode == .fill ? "Fill" : "Fit"
            seekToastMessage = newMode == .fill ? "Fill" : "Fit"  // diagnostic: also set seekToast
        }
    }

    // MARK: - Page below the video

    private var watchPage: some View {
        ScrollView {
            LazyVStack(spacing: 20) {
                WatchPageDetails(
                    video: shownVideo,
                    page: vm.watchPage,
                    votes: store.settings.voteCountsEnabled ? vm.voteCounts.counts(for: shownVideo.id) : nil,
                    likeStatus: authService.isSignedIn ? vm.likeStatus : nil,
                    isSubscribed: vm.subscription.isSubscribed,
                    onDescription: { showDescriptionSheet = true },
                    onChannel: openChannel,
                    onSubscribe: toggleSubscription,
                    onLike: { vm.like() },
                    onDislike: { vm.dislike() },
                    downloads: canDownload ? playerState.downloads : nil,
                    onMore: { showMoreMenu = true })
                watchPageCards
                ForEach(relatedVideos) { related in
                    RelatedVideoCard(
                        video: related,
                        onSelect: { play(related) },
                        onAddToQueue: { addToQueue(related) },
                        onWatchLater: authService.isSignedIn ? { saveToWatchLater(related) } : nil)
                }
            }
            .padding(.bottom, 24)
        }
        // Each video starts at the top of its page.
        .id(shownVideo.id)
        .task(id: PageContentKey(videoId: shownVideo.id, isLoading: vm.isLoading)) {
            // The video itself goes first.
            guard !vm.isLoading, !shownVideo.isDownloaded else { return }
            if store.settings.voteCountsEnabled { vm.voteCounts.load(videoId: shownVideo.id) }
            vm.comments.load(videoId: shownVideo.id)
        }
        .task(
            id: SubscriptionKey(
                channelId: shownChannelId, reported: vm.watchPage?.isSubscribed, isSignedIn: authService.isSignedIn)
        ) {
            await vm.subscription.show(
                channelId: shownChannelId, reported: vm.watchPage?.isSubscribed, isSignedIn: authService.isSignedIn)
        }
    }

    private struct PageContentKey: Hashable {
        let videoId: String
        let isLoading: Bool
    }

    private struct SubscriptionKey: Hashable {
        let channelId: String?
        let reported: Bool?
        let isSignedIn: Bool
    }

    private var relatedVideos: [Video] {
        vm.relatedVideos.filter { related in
            related.id != shownVideo.id
                && related.channelId.map { store.settings.blockedChannels[$0] == nil } ?? true
        }
    }

    @ViewBuilder private var watchPageCards: some View {
        let hasComments = vm.watchPage?.commentCountText != nil || !vm.comments.comments.isEmpty
        let cardCount = [hasComments, !vm.chapters.isEmpty, shownVideo.isLive, hasTranscript].filter { $0 }.count
        if cardCount > 0 {
            ScrollView(.horizontal) {
                HStack(spacing: 10) {
                    Group {
                        if shownVideo.isLive { LiveChatCard { showLiveChat = true } }
                        if hasComments {
                            CommentsCard(
                                comment: vm.comments.comments.first, count: vm.watchPage?.commentCountText,
                                action: openComments)
                        }
                        if !vm.chapters.isEmpty { ChaptersCard(vm: vm) }
                        if hasTranscript { TranscriptCard { showTranscript = true } }
                    }
                    // A single card spans the page; more of them let the next one peek in.
                    .containerRelativeFrame(.horizontal) { width, _ in cardCount == 1 ? width : width * 0.86 }
                }
                .fixedSize(horizontal: false, vertical: true)
                .scrollTargetLayout()
            }
            .contentMargins(.horizontal, WatchPageLayout.sideMargin, for: .scrollContent)
            .scrollIndicators(.hidden)
            .scrollTargetBehavior(.viewAligned)
            .foregroundStyle(.white)
        }
    }

    // MARK: - Actions

    private func openComments() {
        vm.comments.load(videoId: shownVideo.id)
        showCommentsSheet = true
    }

    private func openChannel() {
        guard let channelId = shownChannelId, !channelId.isEmpty else { return }
        // The player covers the app's navigation, so the page behind it opens the channel.
        NotificationCenter.default.post(name: .openChannel, object: nil, userInfo: ["channelId": channelId])
        dismiss()
    }

    private func toggleSubscription() {
        guard let channelId = shownChannelId else { return }
        let avatar = vm.watchPage?.channelAvatarURL ?? shownVideo.channelAvatarURL
        vm.subscription.toggle(
            LocalChannel(id: channelId, title: shownVideo.channelTitle, thumbnailURL: avatar),
            isSignedIn: authService.isSignedIn)
    }

    private func play(_ related: Video) {
        watchPageLog.notice("[watchPage] related video tapped — id=\(related.id)")
        CrashlyticsLogger.setIntendedVideo(id: related.id, title: related.title)
        // Someone watching privately keeps doing so.
        vm.load(video: related, incognito: vm.isIncognito)
    }

    private func addToQueue(_ related: Video) {
        Task {
            await CurrentQueueStore.shared.append(related)
            vm.toastMessage = String(localized: "Added to Queue", bundle: .module)
        }
    }

    private func saveToWatchLater(_ related: Video) {
        let account = WatchLaterMembershipStore.shared.account
        Task {
            do {
                let setVideoId = try await vm.api.addToWatchLater(videoId: related.id)
                WatchLaterMembershipStore.shared.markSaved(related, setVideoId: setVideoId, account: account)
                vm.toastMessage = String(localized: "Saved to Watch Later", bundle: .module)
            } catch {
                watchPageLog.error("[watchPage] addToWatchLater failed: \(String(describing: error))")
                vm.toastMessage = String(localized: "Could Not Save", bundle: .module)
            }
        }
    }

    // MARK: - Playback settings

    /// The sheet behind the gear: what the full-screen player has as buttons along its lower edge.
    var playbackSettingsOverlay: some View {
        ZStack(alignment: .bottom) {
            Color.black.opacity(0.5)
                .ignoresSafeArea()
                .onTapGesture { showPlaybackSettings = false }
            VStack(spacing: 0) {
                settingsRow("Playback Speed", AppSymbol.speed, value: speedText, id: AccessibilityID.WatchPage.speedRow)
                {
                    showSpeedPicker = true
                }
                if !vm.isAudioOnlyMode {
                    // Always listed, so that it does not come and go while the formats load.
                    settingsRow(
                        "Quality", AppSymbol.quality, value: qualityText, id: AccessibilityID.WatchPage.qualityRow,
                        isEnabled: !vm.availableFormats.isEmpty
                    ) { showQualityPicker = true }
                }
                if vm.availableAudioTracks.count > 1 {
                    settingsRow(
                        "Audio Track", AppSymbol.audioTrack, value: vm.selectedAudioTrack?.name ?? "Auto",
                        id: AccessibilityID.WatchPage.audioTrackRow
                    ) { showAudioTrackPicker = true }
                }
                settingsRow(
                    "Sleep Timer", AppSymbol.sleepTimer, value: vm.sleepTimerMinutes.map { "\($0) min" } ?? "Off",
                    id: AccessibilityID.WatchPage.sleepTimerRow
                ) { showSleepTimerPicker = true }
                settingsRow(
                    "Audio-Only", AppSymbol.audioOnly, value: vm.isAudioOnlyMode ? "On" : "Off",
                    id: AccessibilityID.WatchPage.audioOnlyRow
                ) {
                    vm.toggleAudioOnlyLive()
                    store.settings.audioOnlyMode = vm.isAudioOnlyMode
                }
                if store.settings.pipEnabled, let pip = pipController {
                    settingsRow(
                        "Picture in Picture", isPiPActive ? AppSymbol.exitPiP : AppSymbol.enterPiP, value: "",
                        id: AccessibilityID.WatchPage.pipRow
                    ) {
                        if isPiPActive { pip.stopPictureInPicture() } else { pip.startPictureInPicture() }
                    }
                }
                HStack {
                    Label(String(localized: "AirPlay", bundle: .module), systemImage: AppSymbol.airPlay)
                    Spacer()
                    AirPlayRoutePickerView().frame(width: 44, height: 32)
                }
                .padding(.horizontal)
                .padding(.vertical, 8)
            }
            .font(.subheadline)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(AccessibilityID.WatchPage.quickAccessRow)
            .background(.regularMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 16))
            .padding(.horizontal, 8)
            .safeAreaPadding(.bottom)
            .padding(.bottom, 8)
        }
        .ignoresSafeArea()
    }

    private func settingsRow(
        _ title: LocalizedStringKey, _ symbol: String, value: String, id: String, isEnabled: Bool = true,
        action: @escaping () -> Void
    ) -> some View {
        VStack(spacing: 0) {
            Button {
                showPlaybackSettings = false
                action()
            } label: {
                HStack {
                    Label {
                        Text(title, bundle: .module)
                    } icon: {
                        Image(systemName: symbol)
                    }
                    Spacer()
                    Text(value).foregroundStyle(.secondary)
                }
                .padding()
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!isEnabled)
            .opacity(isEnabled ? 1 : 0.4)
            .accessibilityIdentifier(id)
            Divider()
        }
    }

    private var speedText: String {
        let speed = store.settings.playbackSpeed
        return speed == 1 ? "Normal" : String(format: "%.2g×", speed)
    }

    private var qualityText: String {
        vm.selectedFormat?.qualityLabel ?? (vm.pendingQualityLabel.isEmpty ? "Auto" : vm.pendingQualityLabel)
    }
}
#endif
