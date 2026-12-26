import SmartTubeIOSCore
import SwiftUI

// MARK: - ChannelSwitcherView
//
// Account page of Settings: lists the signed-in account's channels (primary + Brand
// Accounts), switches channel or Google account, adds and removes accounts and signs out.
// Feed view models reload on `.activeChannelDidChange`.

struct ChannelSwitcherView: View {
    @Environment(AuthService.self) private var auth
    @State private var showSignIn = false
    @State private var isLoading = true

    var body: some View {
        Group {
            if auth.isSignedIn || !auth.parkedAccounts.isEmpty {
                List {
                    if auth.isSignedIn {
                        accountHeader
                        channelsSection
                    }
                    accountsSection
                    if auth.isSignedIn {
                        Section {
                            Button("Sign Out", role: .destructive) { auth.signOut() }
                                .accessibilityIdentifier(AccessibilityID.Settings.signOutButton)
                        }
                    }
                }
            } else {
                ContentUnavailableView {
                    Label("Not Signed In", systemImage: AppSymbol.channel)
                } description: {
                    Text("Sign in to switch between your channels.")
                } actions: {
                    Button("Sign in with Google") { showSignIn = true }
                }
            }
        }
        .pageBackground(grouped: true)
        .navigationTitle("Account")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .sheet(isPresented: $showSignIn) { SignInView() }
        // Not `isSignedIn`: that stays true when another account becomes active.
        .task(id: auth.accountSession) {
            isLoading = true
            await auth.loadChannelsIfNeeded()
            if !Task.isCancelled { isLoading = false }
        }
    }

    private var accountHeader: some View {
        Section {
            VStack(spacing: 12) {
                ChannelAvatarView(url: auth.accountAvatarURL, size: 88)
                Text(auth.accountName ?? "Unknown")
                    .font(.title2.weight(.bold))
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .listRowBackground(Color.clear)
        }
    }

    private var channelsSection: some View {
        Section("Channels") {
            if !auth.channels.isEmpty {
                ForEach(auth.channels.filter(\.isPrimary) + auth.channels.filter { !$0.isPrimary }) { channel in
                    channelRow(channel)
                }
            } else if isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity)
            } else {
                Text("Could not load the channels of this account.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var accountsSection: some View {
        Section {
            ForEach(auth.parkedAccounts) { account in
                accountRow(account)
            }
            Button {
                showSignIn = true
            } label: {
                Label("Add Account", systemImage: AppSymbol.addAccount)
            }
            .accessibilityIdentifier(AccessibilityID.Settings.addAccountButton)
        } header: {
            Text("Other Accounts")
        } footer: {
            if !auth.parkedAccounts.isEmpty {
                #if os(tvOS)
                Text("Select an account to switch to it. Press and hold to remove it.")
                #else
                Text("Tap an account to switch to it. Touch and hold it to remove it.")
                #endif
            }
        }
    }

    private func accountRow(_ account: ParkedAccount) -> some View {
        Button {
            auth.switchAccount(to: account.id)
        } label: {
            HStack(spacing: 12) {
                ChannelAvatarView(url: account.avatarURL, size: 36)
                Text(account.name ?? "Unknown")
                    .foregroundStyle(.primary)
                Spacer()
                Text("Switch")
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(AccessibilityID.Settings.parkedAccountRow)
        .contextMenu {
            Button("Remove Account", systemImage: AppSymbol.delete, role: .destructive) {
                auth.removeParkedAccount(id: account.id)
            }
        }
    }

    private func channelRow(_ channel: YouTubeChannel) -> some View {
        Button {
            auth.selectChannel(channel)
        } label: {
            HStack(spacing: 12) {
                ChannelAvatarView(url: channel.avatarURL, size: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(channel.name)
                        .foregroundStyle(.primary)
                    if channel.isPrimary {
                        Text("Primary account")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if channel.pageId == auth.activePageId {
                    Image(systemName: AppSymbol.checkmark)
                        .foregroundStyle(Color.accentColor)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
