import SmartTubeIOSCore
import SwiftUI

// MARK: - AccountSettingsSection

/// The active Google account, the other signed-in ones to switch to, and sign-in and sign-out.
struct AccountSettingsSection: View {
    @Environment(AuthService.self) private var auth
    @State private var showSignIn = false

    #if os(tvOS)
    private let avatarSize: CGFloat = 64
    #else
    private let avatarSize: CGFloat = 40
    #endif

    var body: some View {
        Section {
            if auth.isSignedIn {
                accountLabel(name: auth.accountName, avatarURL: auth.accountAvatarURL)
                NavigationLink {
                    ChannelSwitcherView()
                } label: {
                    LabeledContent("Channel", value: auth.activeChannel?.name ?? "")
                }
                .accessibilityIdentifier(AccessibilityID.Settings.channelLink)
            }

            ForEach(auth.parkedAccounts) { account in
                parkedAccountRow(account)
            }

            Button(auth.isSignedIn || !auth.parkedAccounts.isEmpty ? "Add Account" : "Sign in with Google") {
                showSignIn = true
            }
            .accessibilityIdentifier(
                auth.isSignedIn ? AccessibilityID.Settings.addAccountButton : AccessibilityID.Settings.signInButton
            )
            .sheet(isPresented: $showSignIn) { SignInView() }

            if auth.isSignedIn {
                Button("Sign Out", role: .destructive) { auth.signOut() }
                    .accessibilityIdentifier(AccessibilityID.Settings.signOutButton)
            }
        } header: {
            Text("Account")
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

    private func parkedAccountRow(_ account: ParkedAccount) -> some View {
        Button {
            auth.switchAccount(to: account.id)
        } label: {
            HStack {
                accountLabel(name: account.name, avatarURL: account.avatarURL)
                Spacer()
                Text("Switch")
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(AccessibilityID.Settings.parkedAccountRow)
        .contextMenu {
            Button("Remove Account", systemImage: "trash", role: .destructive) {
                auth.removeParkedAccount(id: account.id)
            }
        }
    }

    private func accountLabel(name: String?, avatarURL: URL?) -> some View {
        HStack {
            AsyncImage(url: avatarURL) { phase in
                if case .success(let image) = phase {
                    image.resizable().scaledToFill()
                } else {
                    Circle().fill(Color.secondary.opacity(0.3))
                        .overlay(Image(systemName: "person.fill").foregroundStyle(.secondary))
                }
            }
            .frame(width: avatarSize, height: avatarSize)
            .clipShape(Circle())
            Text(name ?? "Unknown")
        }
    }
}
