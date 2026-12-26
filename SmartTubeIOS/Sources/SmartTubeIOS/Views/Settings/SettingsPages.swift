import SmartTubeIOSCore
import SwiftUI

// MARK: - Settings pages
//
// One page per row of `SettingsView`. Each page is its own view so that it observes
// `SettingsStore` directly and updates while the root list is covered.

enum SettingsPage: String {
    case player, shorts, interface, general, notifications, sponsorBlock, deArrow, dislikes, parentalControls,
        experimental, about

    var title: LocalizedStringKey {
        switch self {
        case .player: "Player"
        case .shorts: "Shorts"
        case .interface: "Interface"
        case .general: "General"
        case .notifications: "Notifications"
        case .sponsorBlock: "SponsorBlock"
        case .deArrow: "DeArrow"
        case .dislikes: "Return YouTube Dislike"
        case .parentalControls: "Parental Controls"
        case .experimental: "Experimental"
        case .about: "About"
        }
    }

    /// A white symbol or logo and the color of the tile it is on.
    enum Icon {
        case symbol(String, Color)
        case logo(BrandLogo, Color)
    }

    var icon: Icon {
        switch self {
        case .player: .symbol(AppSymbol.playerSettings, .red)
        case .shorts: .symbol(AppSymbol.shortsTab, .red)
        case .interface: .symbol(AppSymbol.interfaceSettings, .blue)
        case .general: .symbol(AppSymbol.settings, .gray)
        case .notifications: .symbol(AppSymbol.notificationSettings, .red)
        case .sponsorBlock: .logo(.sponsorBlock, .green)
        case .deArrow: .logo(.deArrow, .indigo)
        case .dislikes: .symbol(AppSymbol.dislikeSettings, .pink)
        case .parentalControls: .symbol(AppSymbol.lock, .orange)
        case .experimental: .symbol(AppSymbol.experimental, .purple)
        case .about: .symbol(AppSymbol.info, .gray)
        }
    }

    @MainActor @ViewBuilder
    var destination: some View {
        switch self {
        case .player: PlayerSettingsPage()
        case .shorts:
            #if os(iOS)
            SettingsPageForm(page: .shorts) { ShortsSettingsSection() }
            #else
            EmptyView()
            #endif
        case .interface: InterfaceSettingsPage()
        case .general: GeneralSettingsPage()
        case .notifications:
            #if os(iOS)
            SettingsPageForm(page: .notifications) { NewVideoAlertsSettingsSection() }
            #else
            EmptyView()
            #endif
        case .sponsorBlock: SponsorBlockSettingsPage()
        case .deArrow: DeArrowSettingsPage()
        case .dislikes: DislikesSettingsPage()
        case .parentalControls: ParentalControlsSettingsPage()
        case .experimental:
            #if os(macOS)
            ExperimentalSettingsPage()
            #else
            EmptyView()
            #endif
        case .about: AboutSettingsPage()
        }
    }
}

/// Shared layout of a settings page: title card, then the page's sections.
private struct SettingsPageForm<Content: View>: View {
    let page: SettingsPage
    @ViewBuilder let content: Content
    @State private var showInfo = false

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    SettingsIconTile(page: page, size: 60)
                        .accessibilityHidden(true)
                    Text(page.title)
                        .font(.title2.weight(.bold))
                    // One button, so "Learn more..." wraps as part of the description.
                    Button {
                        showInfo = true
                    } label: {
                        (Text(page.summary).foregroundStyle(.secondary)
                            + Text(verbatim: " ")  // verbatim: separator between two localized strings
                            + Text("Learn more...").foregroundStyle(.tint))
                            .multilineTextAlignment(.leading)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier(AccessibilityID.Settings.learnMoreButton)
                }
                .padding(.vertical, 8)
            }
            content
        }
        #if os(macOS)
        .formStyle(.grouped)
        #endif
        .pageBackground(grouped: true)
        .sheet(isPresented: $showInfo) { SettingsPageInfoView(page: page) }
        .navigationTitle(page.title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}

// MARK: - Player

struct PlayerSettingsPage: View {
    @Environment(SettingsStore.self) private var store

    var body: some View {
        @Bindable var store = store
        SettingsPageForm(page: .player) {
            Section {
                PlaybackSpeedControl(speed: $store.settings.playbackSpeed)

                if usesDirectPlayer { streamPickers }

                #if os(tvOS)
                Picker("Seek Back", selection: $store.settings.seekBackSeconds) {
                    ForEach(AppSettings.availableSeekOptions, id: \.self) { seconds in
                        Text("\(seconds) s").tag(seconds)
                    }
                }
                .accessibilityIdentifier(AccessibilityID.Settings.seekBackRow)
                Picker("Seek Forward", selection: $store.settings.seekForwardSeconds) {
                    ForEach(AppSettings.availableSeekOptions, id: \.self) { seconds in
                        Text("\(seconds) s").tag(seconds)
                    }
                }
                .accessibilityIdentifier(AccessibilityID.Settings.seekForwardRow)
                #elseif os(macOS)
                Stepper(
                    "Seek Back: \(store.settings.seekBackSeconds) s",
                    value: $store.settings.seekBackSeconds,
                    in: 5...60,
                    step: 5
                )
                .accessibilityIdentifier(AccessibilityID.Settings.seekBackRow)
                Stepper(
                    "Seek Forward: \(store.settings.seekForwardSeconds) s",
                    value: $store.settings.seekForwardSeconds,
                    in: 5...60,
                    step: 5
                )
                .accessibilityIdentifier(AccessibilityID.Settings.seekForwardRow)
                #endif

                if usesDirectPlayer { displayOptions }
            } header: {
                Text("Playback")
            }
            Section {
                Picker("When Video Ends", selection: $store.settings.endOfVideoAction) {
                    Text("Nothing").tag(AppSettings.EndOfVideoAction.nothing)
                    Text("Loop").tag(AppSettings.EndOfVideoAction.loop)
                    Text("Autoplay").tag(AppSettings.EndOfVideoAction.autoplay)
                }
                .accessibilityIdentifier(AccessibilityID.Settings.endOfVideoPicker)
                if store.settings.endOfVideoAction == .autoplay {
                    Toggle("Shuffle", isOn: $store.settings.shuffleEnabled)
                }
            } header: {
                Text("Repeat and Autoplay")
            }
            Section {
                Toggle("Background Playback", isOn: $store.settings.backgroundPlaybackEnabled)
            } header: {
                Text("Background")
            } footer: {
                #if os(iOS)
                Text(
                    "Keeps audio playing when you leave the app or lock the screen. YouTube's embedded player may still stop."
                )
                #else
                Text("Keeps audio playing when you leave the app.")
                #endif
            }
            #if os(iOS)
            Section {
                Toggle("YouTube Embedded Player (shows ads)", isOn: $store.settings.useTOSPlayerOnIOS)
                    .accessibilityIdentifier(AccessibilityID.Settings.useTOSPlayerOnIOSToggle)
            } header: {
                Text("Compatibility")
            } footer: {
                Text(
                    "Plays videos in YouTube's own player. Ads will play and quality can't be chosen. Try it if videos refuse to play."
                )
            }
            #endif
        }
    }

    /// YouTube's embedded player ignores the stream and display options.
    private var usesDirectPlayer: Bool {
        #if os(iOS)
        !store.settings.useTOSPlayerOnIOS
        #else
        true
        #endif
    }

    @ViewBuilder
    private var streamPickers: some View {
        @Bindable var store = store
        Picker("Default Quality", selection: $store.settings.preferredQuality) {
            ForEach(AppSettings.VideoQuality.allCases, id: \.self) { quality in
                Text(quality.rawValue.capitalized).tag(quality)
            }
        }
        .accessibilityIdentifier(AccessibilityID.Settings.preferredQualityPicker)

        Picker("Preferred Audio Language", selection: $store.settings.preferredAudioLanguage) {
            Text("System Default").tag(nil as String?)
            Divider()
            Text("English").tag("en" as String?)
            Text("Spanish").tag("es" as String?)
            Text("French").tag("fr" as String?)
            Text("German").tag("de" as String?)
            Text("Japanese").tag("ja" as String?)
            Text("Korean").tag("ko" as String?)
            Text("Portuguese (Brazil)").tag("pt-BR" as String?)
            Text("Chinese (Simplified)").tag("zh-Hans" as String?)
            Divider()
            Text("Original Track Only").tag("original" as String?)
        }
        .accessibilityIdentifier(AccessibilityID.Settings.preferredAudioLanguageRow)
    }

    @ViewBuilder
    private var displayOptions: some View {
        @Bindable var store = store
        Picker("Hide Controls After", selection: $store.settings.controlsHideTimeout) {
            Text("2s").tag(2)
            Text("3s").tag(3)
            Text("4s").tag(4)
            Text("5s").tag(5)
            Text("8s").tag(8)
            Text("10s").tag(10)
        }

        Picker("Video Fit", selection: $store.settings.videoGravityMode) {
            Text("Fit (letterbox)").tag(AppSettings.VideoGravityMode.fit)
            Text("Fill (crop)").tag(AppSettings.VideoGravityMode.fill)
        }

        Toggle("Prefer H.264 Codec", isOn: $store.settings.preferH264)
            .accessibilityIdentifier(AccessibilityID.Settings.preferH264Toggle)
    }
}

/// Slider over a few fixed speeds; a picker on tvOS, which has no Slider.
private struct PlaybackSpeedControl: View {
    @Binding var speed: Double

    private let stops = AppSettings.playbackSpeedStops

    var body: some View {
        #if os(tvOS)
        Picker("Playback Speed", selection: $speed) {
            // A speed picked in the player may not be one of the stops.
            ForEach(stops.contains(speed) ? stops : (stops + [speed]).sorted(), id: \.self) { value in
                Text(label(for: value)).tag(value)
            }
        }
        #else
        VStack(spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text("Playback Speed")
                Spacer()
                Text(label(for: speed))
                    .font(.title3.weight(.semibold))
                    .monospacedDigit()
            }
            Slider(value: stopIndex, in: 0...Double(stops.count - 1), step: 1) {
                Text("Playback Speed")
            }
            .labelsHidden()
            .accessibilityValue(label(for: speed))
            .accessibilityIdentifier(AccessibilityID.Settings.playbackSpeedSlider)
            stopLabels
        }
        .padding(.vertical, 4)
        #endif
    }

    #if !os(tvOS)
    /// The stops are evenly spaced on the slider, so it moves over their indices.
    private var stopIndex: Binding<Double> {
        Binding(
            get: { Double(AppSettings.nearestPlaybackSpeedStop(to: speed)) },
            set: { speed = stops[Int($0.rounded())] }
        )
    }

    /// One label under each stop. The fixed width keeps the outer labels under the
    /// thumb, which stops half its width before the end of the track.
    private var stopLabels: some View {
        HStack(spacing: 0) {
            ForEach(stops, id: \.self) { stop in
                if stop != stops.first { Spacer(minLength: 0) }
                Text(label(for: stop))
                    .font(.caption2.weight(stop == speed ? .bold : .regular))
                    .foregroundStyle(stop == speed ? .primary : .secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(width: 32)
            }
        }
        .accessibilityHidden(true)
    }
    #endif

    private func label(for speed: Double) -> String {
        String(format: "%.3g\u{d7}", speed)
    }
}

// MARK: - General

struct GeneralSettingsPage: View {
    @Environment(SettingsStore.self) private var store

    var body: some View {
        @Bindable var store = store
        SettingsPageForm(page: .general) {
            Section {
                Picker("Watch History", selection: $store.settings.historyState) {
                    Text("Enabled").tag(AppSettings.HistoryState.enabled)
                    Text("Disabled").tag(AppSettings.HistoryState.disabled)
                }
                if !LocalWatchHistoryStore.shared.entries.isEmpty {
                    Button("Clear Watch History on This Device", role: .destructive) {
                        LocalWatchHistoryStore.shared.clear()
                    }
                    .accessibilityIdentifier(AccessibilityID.Settings.clearLocalHistoryButton)
                }
            } header: {
                Text("History")
            } footer: {
                Text(
                    "Watch history is saved on this device. SmartTube also tries to report watches to your YouTube account, but YouTube may not always record them."
                )
            }
            Section {
                Toggle("Sync to iCloud", isOn: $store.settings.iCloudSyncEnabled)
                    .accessibilityIdentifier(AccessibilityID.Settings.iCloudSyncToggle)
            } header: {
                Text("iCloud")
            }
            CacheSettingsSection()
        }
    }
}

// MARK: - Interface

struct InterfaceSettingsPage: View {
    @Environment(SettingsStore.self) private var store

    private enum ThumbnailStyle: Hashable {
        case standard, highResolution, compact
    }

    /// UI-only view over the two independent `compactThumbnails` / `highResThumbnails` flags.
    private var thumbnailStyle: Binding<ThumbnailStyle> {
        Binding(
            get: {
                if store.settings.compactThumbnails { return .compact }
                return store.settings.highResThumbnails ? .highResolution : .standard
            },
            set: { style in
                store.settings.compactThumbnails = style == .compact
                store.settings.highResThumbnails = style == .highResolution
            }
        )
    }

    var body: some View {
        @Bindable var store = store
        SettingsPageForm(page: .interface) {
            Section {
                Picker("Theme", selection: $store.settings.themeName) {
                    ForEach(AppSettings.ThemeName.allCases, id: \.self) { theme in
                        Text(theme.rawValue).tag(theme)
                    }
                }
                .accessibilityIdentifier(AccessibilityID.Settings.themeRow)
                Picker("Accent Color", selection: $store.settings.accentColor) {
                    ForEach(AppSettings.AccentColorChoice.allCases, id: \.self) { choice in
                        Label {
                            Text(choice.displayName)
                        } icon: {
                            choice.swatch
                        }
                        .tag(choice)
                    }
                }
                .accessibilityIdentifier(AccessibilityID.Settings.accentColorPicker)
                Picker("Thumbnails", selection: thumbnailStyle) {
                    Text("Standard").tag(ThumbnailStyle.standard)
                    Text("High Resolution").tag(ThumbnailStyle.highResolution)
                    Text("Compact").tag(ThumbnailStyle.compact)
                }
                .accessibilityIdentifier(AccessibilityID.Settings.thumbnailStylePicker)
                #if !os(tvOS)
                Picker("Columns (Portrait)", selection: $store.settings.gridColumnsPortrait) {
                    ForEach(AppSettings.availableGridColumnCounts, id: \.self) { Text("\($0)").tag($0) }
                }
                .disabled(store.settings.compactThumbnails)
                .accessibilityIdentifier(AccessibilityID.Settings.gridColumnsPortraitPicker)
                Picker("Columns (Landscape)", selection: $store.settings.gridColumnsLandscape) {
                    ForEach(AppSettings.availableGridColumnCounts, id: \.self) { Text("\($0)").tag($0) }
                }
                .disabled(store.settings.compactThumbnails)
                .accessibilityIdentifier(AccessibilityID.Settings.gridColumnsLandscapePicker)
                #endif
                #if os(iOS)
                if #available(iOS 26.0, *) {
                    Toggle("Disable Liquid Glass", isOn: $store.settings.disableLiquidGlass)
                        .accessibilityIdentifier(AccessibilityID.Settings.disableLiquidGlassToggle)
                }
                #endif
            } header: {
                Text("Appearance")
            }
            Section {
                Toggle("Hide Shorts in Feeds", isOn: $store.settings.hideShorts)
                    .accessibilityIdentifier(AccessibilityID.Settings.hideShortsToggle)
                #if os(iOS)
                Toggle("Hide Shorts Tab", isOn: $store.settings.hideShortsTab)
                    .accessibilityIdentifier(AccessibilityID.Settings.hideShortsTabToggle)
                #endif
                Toggle("Hide Live Shorts", isOn: $store.settings.hideLiveShorts)
                    .accessibilityIdentifier(AccessibilityID.Settings.hideLiveShortsToggle)
                Toggle("Hide Video Premieres", isOn: $store.settings.hideVideoPremieres)
                    .accessibilityIdentifier(AccessibilityID.Settings.hideVideoPremieresToggle)
                Toggle("Per-Device Recommendations", isOn: $store.settings.perDeviceRecommendationsEnabled)
                    .accessibilityIdentifier(AccessibilityID.Settings.perDeviceRecommendationsToggle)
                Toggle("Hide Watched Videos", isOn: $store.settings.hideWatchedVideos)
                    .accessibilityIdentifier(AccessibilityID.Settings.hideWatchedVideosToggle)
                Toggle("Hide Most Relevant section", isOn: $store.settings.hideMostRelevantSection)
                    .accessibilityIdentifier(AccessibilityID.Settings.hideMostRelevantSectionToggle)
                if store.settings.hideWatchedVideos {
                    #if os(tvOS)
                    // tvOS has no Stepper.
                    Picker("Watched threshold", selection: $store.settings.hideWatchedThreshold) {
                        ForEach(Array(stride(from: 50, through: 100, by: 5)), id: \.self) { percent in
                            Text("\(percent)%").tag(Double(percent) / 100)
                        }
                    }
                    .accessibilityIdentifier(AccessibilityID.Settings.hideWatchedThresholdStepper)
                    #else
                    Stepper(
                        "Watched threshold: \(Int(store.settings.hideWatchedThreshold * 100))%",
                        value: $store.settings.hideWatchedThreshold, in: 0.5...1.0, step: 0.05
                    )
                    .accessibilityIdentifier(AccessibilityID.Settings.hideWatchedThresholdStepper)
                    #endif
                }
            } header: {
                Text("Videos")
            }
            Section {
                NavigationLink("Visible Sections") {
                    SectionsSettingsView()
                        .environment(store)
                }
                .accessibilityIdentifier(AccessibilityID.Settings.visibleSectionsLink)
            } header: {
                Text("Home")
            }
        }
    }
}

// MARK: - SponsorBlock

struct SponsorBlockSettingsPage: View {
    @Environment(SettingsStore.self) private var store

    var body: some View {
        @Bindable var store = store
        SettingsPageForm(page: .sponsorBlock) {
            Section {
                Toggle("Enable SponsorBlock", isOn: $store.settings.sponsorBlockEnabled)
                    .accessibilityIdentifier(AccessibilityID.Settings.sponsorBlockToggle)
            } header: {
                Text("Segments")
            }

            if store.settings.sponsorBlockEnabled {
                Section {
                    ForEach(SponsorSegment.Category.allCases, id: \.self) { cat in
                        HStack(spacing: 14) {
                            Circle()
                                .fill(cat.color)
                                .frame(width: 10, height: 10)
                            Picker(
                                cat.displayName,
                                selection: Binding(
                                    get: { store.settings.sponsorBlockActions[cat] ?? .nothing },
                                    set: { store.settings.sponsorBlockActions[cat] = $0 }
                                )
                            ) {
                                Text("Skip").tag(AppSettings.SponsorBlockAction.skip)
                                Text("Show Toast").tag(AppSettings.SponsorBlockAction.showToast)
                                Text("Nothing").tag(AppSettings.SponsorBlockAction.nothing)
                            }
                            .accessibilityIdentifier(AccessibilityID.Settings.sponsorBlockAction(cat.rawValue))
                        }
                    }
                } header: {
                    Text("Categories")
                } footer: {
                    Text("Skip: skips automatically. Show Toast: shows a skip button. Nothing: plays through.")
                }
                Section {
                    // Minimum segment duration
                    Picker("Min. Segment Length", selection: $store.settings.sponsorBlockMinSegmentDuration) {
                        Text("Off").tag(0.0)
                        Text("1s").tag(1.0)
                        Text("2s").tag(2.0)
                        Text("5s").tag(5.0)
                        Text("10s").tag(10.0)
                    }

                    // Excluded channels
                    NavigationLink("Excluded Channels (\(store.settings.sponsorBlockExcludedChannels.count))") {
                        SponsorBlockExcludedChannelsView()
                    }
                    .accessibilityIdentifier(AccessibilityID.Settings.sponsorBlockExcludedChannels)
                } header: {
                    Text("Exceptions")
                }
            }
        }
    }
}

// MARK: - DeArrow

struct DeArrowSettingsPage: View {
    @Environment(SettingsStore.self) private var store

    var body: some View {
        @Bindable var store = store
        SettingsPageForm(page: .deArrow) {
            Section {
                Toggle("Enable DeArrow", isOn: $store.settings.deArrowEnabled)
            } header: {
                Text("Titles and Thumbnails")
            } footer: {
                Text("Replace clickbait titles and thumbnails with community-sourced alternatives.")
            }
        }
    }
}

// MARK: - Return YouTube Dislike

struct DislikesSettingsPage: View {
    @Environment(SettingsStore.self) private var store

    var body: some View {
        @Bindable var store = store
        SettingsPageForm(page: .dislikes) {
            Section {
                Toggle("Show Dislike Counts", isOn: $store.settings.voteCountsEnabled)
                    .accessibilityIdentifier(AccessibilityID.Settings.voteCountsToggle)
            } header: {
                Text("Votes")
            } footer: {
                Text(
                    "Shows likes and estimated dislikes in the player's menu. The video's ID is sent to returnyoutubedislikeapi.com."
                )
            }
        }
    }
}

// MARK: - Parental Controls

struct ParentalControlsSettingsPage: View {
    @Environment(SettingsStore.self) private var store
    @State private var parentalControlsSheetMode: ParentalControlsMode?

    var body: some View {
        SettingsPageForm(page: .parentalControls) {
            Section {
                if store.settings.settingsPINHash == nil {
                    Button("Set PIN") { parentalControlsSheetMode = .set }
                        .accessibilityIdentifier(AccessibilityID.Settings.setPINButton)
                } else {
                    Button("Change PIN") { parentalControlsSheetMode = .change }
                        .accessibilityIdentifier(AccessibilityID.Settings.changePINButton)
                    Button("Remove PIN", role: .destructive) { parentalControlsSheetMode = .remove }
                        .accessibilityIdentifier(AccessibilityID.Settings.removePINButton)
                }
            } header: {
                Text("Settings PIN")
            } footer: {
                Text("When a PIN is set, it must be entered every time this Settings screen is opened.")
            }
        }
        .sheet(item: $parentalControlsSheetMode) { mode in
            ParentalControlsSheet(mode: mode)
        }
    }
}

// MARK: - Experimental (macOS)

#if os(macOS)
struct ExperimentalSettingsPage: View {
    @Environment(SettingsStore.self) private var store

    var body: some View {
        @Bindable var store = store
        SettingsPageForm(page: .experimental) {
            Section {
                Toggle("IFrame Player (TOS-compliant, shows ads)", isOn: $store.settings.useTOSPlayerOnMac)
                    .accessibilityIdentifier(AccessibilityID.Settings.useTOSPlayerOnMacToggle)
            } header: {
                Text("Player")
            } footer: {
                Text(
                    "Uses YouTube's official embedded player instead of the direct stream pipeline. Quality selection is unavailable. Ads will play. Useful for videos that refuse to play via the standard path."
                )
            }
        }
    }
}
#endif

// MARK: - About

struct AboutSettingsPage: View {
    @Environment(SettingsStore.self) private var store
    @State private var reportSent = false
    #if os(tvOS)
    @State private var showGithubQR = false
    #endif

    var body: some View {
        @Bindable var store = store
        SettingsPageForm(page: .about) {
            Section {
                LabeledContent("Version", value: appVersion)
                #if os(tvOS)
                Button {
                    showGithubQR = true
                } label: {
                    Label("View on GitHub", systemImage: "chevron.left.forwardslash.chevron.right")
                }
                #else
                Link(destination: URL(string: "https://github.com/milika/SmartTubeIOS")!) {
                    Label("View on GitHub", systemImage: "chevron.left.forwardslash.chevron.right")
                }
                #endif
            } header: {
                Text("App")
            }
            Section {
                Toggle("Disable Analytics & Crash Reporting", isOn: $store.settings.disableAnalytics)
                    .accessibilityIdentifier(AccessibilityID.Settings.disableAnalyticsToggle)
            } header: {
                Text("Privacy")
            } footer: {
                Text("Restart the app for this to take effect.")
            }
            Section {
                Button {
                    CrashlyticsLogger.sendDiagnosticReport()
                    reportSent = true
                } label: {
                    if reportSent {
                        Label("Report Sent", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    } else {
                        Label("Send Diagnostic Report", systemImage: "ladybug")
                    }
                }
                .disabled(reportSent || store.settings.disableAnalytics)
                .accessibilityIdentifier(AccessibilityID.Settings.sendDiagnosticReportButton)
            } header: {
                Text("Support")
            }
            Section {
                Button("Reset All Settings", role: .destructive) { store.reset() }
                    .accessibilityIdentifier(AccessibilityID.Settings.resetAllButton)
            } header: {
                Text("Reset")
            }
        }
        #if os(tvOS)
        .sheet(isPresented: $showGithubQR) {
            GitHubQRView()
        }
        #endif
    }

    private var appVersion: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "\(version) (\(build))"
    }
}

// MARK: - GitHubQRView (tvOS)

#if os(tvOS)
private struct GitHubQRView: View {
    @Environment(\.dismiss) private var dismiss

    private let githubURL = "https://github.com/milika/SmartTubeIOS"

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.opacity(0.85).ignoresSafeArea()

            VStack(spacing: 32) {
                VStack(spacing: 12) {
                    Image(systemName: "chevron.left.forwardslash.chevron.right")
                        .font(.system(size: 56))
                        .foregroundStyle(.white)

                    Text("SmartTube on GitHub")
                        .font(.largeTitle).fontWeight(.bold)

                    Text("Scan the QR code with your phone to view the project on GitHub.")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                QRCodeView(content: githubURL)
                    .frame(width: 280, height: 280)
                    .padding(16)
                    .background(.white)
                    .clipShape(RoundedRectangle(cornerRadius: 20))

                Text(githubURL)
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
            .padding(60)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Button {
                dismiss()
            } label: {
                Label("Close", systemImage: "xmark")
                    .font(.headline)
            }
            .padding(40)
        }
    }
}
#endif
