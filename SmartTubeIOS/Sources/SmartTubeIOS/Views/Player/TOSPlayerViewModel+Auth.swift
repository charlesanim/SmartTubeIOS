#if !os(tvOS)
import Foundation
import SmartTubeIOSCore

// MARK: - Auth Token
//
// Mirrors PlaybackViewModel+Auth.swift exactly. TOSPlayerViewModel owns its own
// InnerTubeAPI instance (TOSPlayerViewModel.swift:132), just like PlaybackViewModel
// does — without this propagation, WatchtimeTracker's pings carry no auth header
// even for signed-in users, so playback through the TOS player (the iOS default
// since 4.6) never registers in YouTube's watch history. Same root cause as
// GitHub issue #51, just never ported to the TOS pipeline (GitHub issue #78).

extension TOSPlayerViewModel {

    /// Completes authentication propagation before the embed can report `ready`.
    /// The player can reach `ready` immediately after appearing, so fire-and-forget
    /// actor updates can otherwise leave the first tracking-URL request anonymous.
    func prepareAuthentication(token: String?, sapisid: String?, account: Int) async {
        authAccount = account
        await api.setAuthToken(token)
        await api.setSAPISID(sapisid)
        await VideoPreloadCache.shared.setAuthToken(token)
        await VideoPreloadCache.shared.setSAPISID(sapisid)
        tracker.setTrackingURLs(nil)
    }

    /// Propagates the auth token to this view model's own API instance so
    /// WatchtimeTracker sends authenticated watch-time pings.
    /// `account` is `AuthService.accountSession`, which tells a refreshed token from another account's.
    public func updateAuthToken(_ token: String?, account: Int = 0) {
        Task { await api.setAuthToken(token) }
        Task { await VideoPreloadCache.shared.setAuthToken(token) }
        // Any tracking URLs already fetched (or in-flight) may be stale/anonymous —
        // mirrors PlaybackViewModel+Auth.swift's BUG-016 fix. The next checkpoint resolves them again.
        trackingSessionTask?.cancel()
        trackingSessionTask = nil
        lastTrackingResolveFailureAt = nil
        tracker.setTrackingURLs(nil)
        likeStatusTask?.cancel()
        if token == nil || account != authAccount {
            // Signed out, or switching accounts.
            likeDislike.setLikeStatus(.none)
            needsLikeStatus = true
        }
        authAccount = account
        guard let token, needsLikeStatus else { return }
        needsLikeStatus = false
        likeStatusTask = Task { [weak self, api, videoId] in
            await api.setAuthToken(token)
            await VideoPreloadCache.shared.setAuthToken(token)
            let info = await VideoPreloadCache.shared.fetchNextInfo(videoId: videoId, using: api)
            guard !Task.isCancelled, let info else { return }
            self?.likeDislike.setLikeStatus(info.likeStatus)
        }
    }

    /// Propagates the YouTube.com SAPISID cookie so WEB_CREATOR requests use
    /// SAPISIDHASH auth.
    public func updateSAPISID(_ sapisid: String?) {
        Task { await api.setSAPISID(sapisid) }
        Task { await VideoPreloadCache.shared.setSAPISID(sapisid) }
    }
}
#endif  // !os(tvOS)
