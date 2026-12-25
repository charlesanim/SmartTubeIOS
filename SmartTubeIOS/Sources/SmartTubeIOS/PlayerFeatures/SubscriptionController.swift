import Foundation
import SmartTubeIOSCore

// MARK: - Subscribing

/// Changes the account's subscriptions. The seam lets tests do without YouTube.
protocol ChannelSubscribing: Sendable {
    func setSubscribed(_ subscribed: Bool, channelId: String) async throws
}

extension InnerTubeAPI: ChannelSubscribing {}

/// Whether the viewer follows the channel on screen: on YouTube when signed in, on this device otherwise.
@MainActor
@Observable
final class SubscriptionController {

    /// Nil while unknown, when the button stays hidden.
    private(set) var isSubscribed: Bool?

    /// The change in flight or last finished; tests await it.
    @ObservationIgnored private(set) var changeTask: Task<Void, Never>?

    @ObservationIgnored private var channelId: String?
    /// Changes made in this session. Cached answers from YouTube may be older.
    @ObservationIgnored private var changes: [String: Bool] = [:]

    private let service: any ChannelSubscribing
    private let localStore: LocalSubscriptionStore
    private let logError: (String) -> Void

    init(
        service: any ChannelSubscribing, localStore: LocalSubscriptionStore = .shared,
        logError: @escaping (String) -> Void = { _ in }
    ) {
        self.service = service
        self.localStore = localStore
        self.logError = logError
    }

    /// Shows the state for `channelId`. `reported` is what YouTube said about the account.
    func show(channelId: String?, reported: Bool?, isSignedIn: Bool) async {
        self.channelId = channelId
        guard let channelId else {
            isSubscribed = nil
            return
        }
        if isSignedIn {
            isSubscribed = changes[channelId] ?? reported
            return
        }
        isSubscribed = nil
        let isFollowing = await localStore.isFollowing(channelId)
        if self.channelId == channelId { isSubscribed = isFollowing }
    }

    /// Forgets this session's changes, which belong to the account that made them.
    func accountChanged() {
        changes = [:]
        isSubscribed = nil
    }

    /// Subscribes or unsubscribes. Shows the new state at once, and the old one again if YouTube refuses.
    func toggle(_ channel: LocalChannel, isSignedIn: Bool) {
        guard channel.id == channelId, let old = isSubscribed else { return }
        isSubscribed = !old
        let previous = changeTask
        guard isSignedIn else {
            changeTask = Task { [localStore] in
                await previous?.value
                if old { await localStore.unfollow(channelId: channel.id) } else { await localStore.follow(channel) }
            }
            return
        }
        changes[channel.id] = !old
        changeTask = Task { [service] in
            await previous?.value
            do {
                try await service.setSubscribed(!old, channelId: channel.id)
            } catch {
                logError("subscribe failed: \(String(describing: error))")
                // Unless the account changed, or the viewer tapped again meanwhile.
                guard changes[channel.id] == !old else { return }
                changes[channel.id] = old
                if channelId == channel.id { isSubscribed = old }
            }
        }
    }
}
