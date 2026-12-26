import SwiftUI

// MARK: - SettingsPageInfo

/// What "Learn more..." shows for a settings page: what the page is for, then its sections.
struct SettingsPageInfo {
    struct Item {
        /// Same text as the section's header on the page.
        let title: LocalizedStringKey
        let text: LocalizedStringKey
    }

    let about: LocalizedStringKey
    let items: [Item]
}

extension SettingsPage {
    /// Shown under the title at the top of the page.
    var summary: LocalizedStringKey {
        switch self {
        case .player: "Choose how videos play and what happens when they end."
        case .shorts: "Choose how the Shorts player behaves."
        case .interface: "Change how the app looks and which videos it shows."
        case .general: "Manage your watch history, sync and storage."
        case .notifications: "Get alerts when channels you subscribe to post videos."
        case .sponsorBlock: "Skip sponsors, intros and other parts of a video."
        case .deArrow: "Replace clickbait titles and thumbnails."
        case .dislikes: "See how many people liked and disliked a video."
        case .parentalControls: "Lock Settings with a PIN."
        case .experimental: "Try features that are still being tested."
        case .about: "See app information, control analytics and get help."
        }
    }

    var info: SettingsPageInfo {
        switch self {
        case .player:
            #if os(iOS)
            let compatibility: [SettingsPageInfo.Item] = [
                .init(title: "Compatibility", text: "Play videos in YouTube's own player, which shows ads.")
            ]
            #else
            let compatibility: [SettingsPageInfo.Item] = []
            #endif
            return SettingsPageInfo(
                about: "Player is where you set how videos play.",
                items: [
                    .init(title: "Playback", text: "Speed, quality, audio language and the player's controls."),
                    .init(
                        title: "Repeat and Autoplay",
                        text: "Whether a video stops, repeats or leads to another one."
                    ),
                    .init(title: "Background", text: "Whether audio keeps playing after you leave the app."),
                ] + compatibility
            )
        case .shorts:
            return SettingsPageInfo(
                about: "Shorts is where you set how short videos play.",
                items: [
                    .init(
                        title: "Playback",
                        text:
                            "Whether the next Short starts by itself, how the video fills the screen and whether sponsors are skipped."
                    )
                ]
            )
        case .interface:
            return SettingsPageInfo(
                about: "Interface is where you change how SmartTube looks and what appears in it.",
                items: [
                    .init(title: "Appearance", text: "Theme, accent color and how videos are laid out."),
                    .init(title: "Videos", text: "Which videos are hidden, such as Shorts or ones you have watched."),
                    .init(title: "Home", text: "Which sections appear and in what order."),
                ]
            )
        case .general:
            return SettingsPageInfo(
                about: "General is where you control what SmartTube remembers.",
                items: [
                    .init(title: "History", text: "Turn watch history on or off, or clear it from this device."),
                    .init(
                        title: "iCloud",
                        text:
                            "Keep subscriptions, RSS feeds, watch progress and your queue the same on all your devices."
                    ),
                    .init(title: "Cache", text: "How much storage saved thumbnails may use."),
                ]
            )
        case .notifications:
            return SettingsPageInfo(
                about: "Notifications tells you about new videos from your subscriptions.",
                items: [
                    .init(title: "Notifications", text: "Turn alerts on or off, and choose which channels send them.")
                ]
            )
        case .sponsorBlock:
            return SettingsPageInfo(
                about:
                    "SponsorBlock skips parts of a video, such as sponsors and intros, that other viewers have marked.",
                items: [
                    .init(title: "Segments", text: "Turn SponsorBlock on or off."),
                    .init(title: "Categories", text: "What to do with each kind of segment."),
                    .init(title: "Exceptions", text: "Short segments and channels that are never skipped."),
                ]
            )
        case .deArrow:
            return SettingsPageInfo(
                about: "DeArrow swaps misleading titles and thumbnails for clearer ones suggested by other viewers.",
                items: [
                    .init(title: "Titles and Thumbnails", text: "Turn DeArrow on or off.")
                ]
            )
        case .dislikes:
            return SettingsPageInfo(
                about: "Return YouTube Dislike estimates the dislike counts that YouTube no longer shows.",
                items: [
                    .init(title: "Votes", text: "Show or hide like and dislike counts in the player's menu.")
                ]
            )
        case .parentalControls:
            return SettingsPageInfo(
                about: "Parental Controls stops other people from changing your settings. Videos are not locked.",
                items: [
                    .init(title: "Settings PIN", text: "Set, change or remove the PIN that opens Settings.")
                ]
            )
        case .experimental:
            return SettingsPageInfo(
                about: "Experimental has features that are still being tested and may not work well.",
                items: [
                    .init(title: "Player", text: "Play videos in YouTube's own player, which shows ads.")
                ]
            )
        case .about:
            return SettingsPageInfo(
                about: "About has information about SmartTube and ways to get help.",
                items: [
                    .init(title: "App", text: "The version you have and a link to the project."),
                    .init(title: "Privacy", text: "Turn analytics and crash reports on or off."),
                    .init(title: "Support", text: "Send a report to the developers when something goes wrong."),
                    .init(title: "Reset", text: "Return every setting to its default."),
                ]
            )
        }
    }
}

// MARK: - SettingsPageInfoView

struct SettingsPageInfoView: View {
    let page: SettingsPage
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let info = page.info
        NavigationStack {
            List {
                Section {
                    Text(info.about)
                }
                Section {
                    ForEach(info.items.indices, id: \.self) { index in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(info.items[index].title)
                                .font(.headline)
                            Text(info.items[index].text)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)
                        #if os(tvOS)
                        .focusable()  // lets the remote scroll the list
                        #endif
                    }
                } header: {
                    Text("What's Inside")
                }
            }
            .navigationTitle(page.title)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier(AccessibilityID.Settings.infoDoneButton)
                }
            }
        }
        #if os(iOS)
        .presentationDetents([.medium, .large])
        #elseif os(macOS)
        .frame(minWidth: 420, minHeight: 380)
        #endif
    }
}
