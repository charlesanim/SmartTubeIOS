#if os(iOS)
import SmartTubeIOSCore
import SwiftUI

// MARK: - NewVideoAlertsSettingsSection

struct NewVideoAlertsSettingsSection: View {
    @Environment(SettingsStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var isDenied = false
    @State private var isRefreshOff = false

    var body: some View {
        @Bindable var store = store
        Section {
            Toggle("New Video Alerts", isOn: enabled)
                .accessibilityIdentifier(AccessibilityID.Settings.newVideoAlertsToggle)
            if isDenied {
                settingsButton("Allow notifications in iOS Settings")
            } else if store.settings.newVideoAlertsEnabled, isRefreshOff {
                settingsButton("Turn on Background App Refresh in iOS Settings")
            }
            if store.settings.newVideoAlertsEnabled {
                if !store.settings.hideShorts {
                    Toggle("Include Shorts", isOn: $store.settings.newVideoAlertsIncludeShorts)
                        .accessibilityIdentifier(AccessibilityID.Settings.newVideoAlertsShortsToggle)
                }
                NavigationLink("Channels") { NewVideoAlertChannelsView() }
                    .accessibilityIdentifier(AccessibilityID.Settings.newVideoAlertsChannelsLink)
            }
        } header: {
            Text("Notifications")
        } footer: {
            Text(
                "SmartTube checks your subscriptions in the background. iOS decides when, so alerts can arrive late, and they stop if you swipe the app away in the app switcher."
            )
        }
        // Also after a visit to iOS Settings.
        .task(id: scenePhase) { await refreshStatus() }
    }

    private var enabled: Binding<Bool> {
        Binding(
            get: { store.settings.newVideoAlertsEnabled },
            set: { isOn in
                guard isOn else {
                    store.settings.newVideoAlertsEnabled = false
                    return
                }
                Task {
                    store.settings.newVideoAlertsEnabled = await NewVideoAlerts.shared.requestPermission()
                    await refreshStatus()
                }
            }
        )
    }

    private func refreshStatus() async {
        isDenied = await NewVideoAlerts.shared.isDenied()
        isRefreshOff = UIApplication.shared.backgroundRefreshStatus != .available
    }

    private func settingsButton(_ title: LocalizedStringKey) -> some View {
        Button {
            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
        } label: {
            Label(title, systemImage: AppSymbol.warning)
        }
    }
}

// MARK: - NewVideoAlertChannelsView

/// Every subscribed channel with a switch for its alerts.
private struct NewVideoAlertChannelsView: View {
    @Environment(AuthService.self) private var auth
    @Environment(\.innerTubeAPI) private var api
    @State private var channels: [Channel] = []
    @State private var isLoading = true
    @State private var loadFailed = false
    @State private var query = ""

    var body: some View {
        List(shownChannels) { channel in
            NewVideoAlertChannelToggle(channel: channel)
        }
        .overlay {
            if isLoading {
                ProgressView()
            } else if loadFailed {
                ContentUnavailableView("Couldn't load your channels", systemImage: AppSymbol.warning)
            } else if channels.isEmpty {
                ContentUnavailableView("No subscribed channels", systemImage: AppSymbol.personCircle)
            } else if shownChannels.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
        .searchable(text: $query)
        .navigationTitle("Channels")
        .toolbar(.visible, for: .navigationBar)
        .task { await load() }
    }

    private var shownChannels: [Channel] {
        query.isEmpty ? channels : channels.filter { $0.title.localizedStandardContains(query) }
    }

    private func load() async {
        defer { isLoading = false }
        guard auth.isSignedIn else {
            channels = await LocalSubscriptionStore.shared.allChannels().map { $0.toChannel() }
            return
        }
        do {
            channels = try await api.fetchSubscribedChannels()
                .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        } catch {
            loadFailed = !Task.isCancelled
        }
    }
}

private struct NewVideoAlertChannelToggle: View {
    @Environment(SettingsStore.self) private var store
    let channel: Channel

    var body: some View {
        Toggle(channel.title, isOn: store.newVideoAlertsBinding(for: channel))
    }
}

// MARK: - NewVideoAlertsButton

/// Turns alerts for one channel off and on from its page. Hidden while alerts are off.
struct NewVideoAlertsButton: View {
    @Environment(SettingsStore.self) private var store
    let channel: Channel

    var body: some View {
        if store.settings.newVideoAlertsEnabled {
            let isOn = store.newVideoAlertsBinding(for: channel)
            Button {
                isOn.wrappedValue.toggle()
            } label: {
                Label(
                    isOn.wrappedValue ? "Mute New Video Alerts" : "Unmute New Video Alerts",
                    systemImage: isOn.wrappedValue ? AppSymbol.alertsOn : AppSymbol.alertsOff
                )
            }
            .accessibilityIdentifier(AccessibilityID.Channel.newVideoAlertsButton)
        }
    }
}

private extension SettingsStore {
    func newVideoAlertsBinding(for channel: Channel) -> Binding<Bool> {
        Binding(
            get: { self.settings.newVideoAlertsMutedChannels[channel.id] == nil },
            set: { self.settings.newVideoAlertsMutedChannels[channel.id] = $0 ? nil : channel.title }
        )
    }
}
#endif
