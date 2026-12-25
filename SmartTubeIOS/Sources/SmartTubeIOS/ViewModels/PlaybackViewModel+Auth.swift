import Foundation
import SmartTubeIOSCore
import os

private let playerLog = CrashlyticsLogger(category: "Player")

// MARK: - Auth Token

extension PlaybackViewModel {

    /// Updates the local auth flag used for LOGIN_REQUIRED retry logic.
    /// `account` is `AuthService.accountSession`, which tells a refreshed token from another account's.
    public func updateAuthToken(_ token: String?, account: Int = 0) {
        let hadToken = hasAuthToken
        let isNewAccount = account != authAccount || (hadToken && token == nil)
        let isUnchanged = !isNewAccount && token == currentAuthToken
        hasAuthToken = token != nil
        currentAuthToken = token
        authAccount = account
        // Propagate the token to the PlaybackViewModel's own API instance so that
        // WatchtimeTracker sends authenticated watch-time pings (fixes watch history
        // not being recorded for signed-in users — GitHub issue #51).
        Task { await api.setAuthToken(token) }
        // Keep the cache's InnerTubeAPI instance in sync so prefetch requests
        // can make authenticated calls (e.g. fetchAuthenticatedTrackingURLs).
        Task { await VideoPreloadCache.shared.setAuthToken(token) }
        // The player view calls this whenever it appears.
        guard !isUnchanged else { return }
        accountStateTask?.cancel()
        if isNewAccount {
            // Signed out, or switching accounts: stop reporting to the old account, and
            // evict account-bound cache data
            tracker.setTrackingURLs(nil)
            likeDislike.setLikeStatus(.none)
            subscription.accountChanged()
            watchPage?.isSubscribed = nil
            needsAccountState = true
            Task { await VideoPreloadCache.shared.evictAuthSensitiveData() }
        } else if hadToken {
            // Token refreshed: tracking URLs bound to the old token are stale.
            // BUG-016 fix: also clear WatchtimeTracker so any in-flight checkpoint between
            // the token refresh and the next video load uses nil URLs rather than stale ones.
            tracker.setTrackingURLs(nil)
            needsAccountState = true
            Task { await VideoPreloadCache.shared.evictTrackingURLs() }
        }
        if let token, needsAccountState {
            needsAccountState = false
            loadAccountState(token: token)
        }
    }

    /// Looks up where to report the open video to, and whether the account likes it.
    private func loadAccountState(token: String) {
        guard let videoId = currentVideo?.id else { return }
        accountStateTask = Task { [weak self, api] in
            await api.setAuthToken(token)
            await VideoPreloadCache.shared.setAuthToken(token)
            if self?.recordsHistory == true {
                let urls = await api.fetchHistoryTrackingURLs(videoId: videoId)
                guard !Task.isCancelled, let self, self.currentVideo?.id == videoId else { return }
                self.tracker.setTrackingURLs(urls)
            }
            let info = await VideoPreloadCache.shared.fetchNextInfo(videoId: videoId, using: api)
            guard !Task.isCancelled, let self, self.currentVideo?.id == videoId, let info else { return }
            self.likeDislike.setLikeStatus(info.likeStatus)
            self.watchPage = info.watchPage
        }
    }

    /// Propagates the YouTube.com SAPISID cookie to the PlaybackViewModel's own
    /// InnerTubeAPI instance so WEB_CREATOR requests use SAPISIDHASH auth.
    public func updateSAPISID(_ sapisid: String?) {
        Task { await api.setSAPISID(sapisid) }
        Task { await VideoPreloadCache.shared.setSAPISID(sapisid) }
    }
}
