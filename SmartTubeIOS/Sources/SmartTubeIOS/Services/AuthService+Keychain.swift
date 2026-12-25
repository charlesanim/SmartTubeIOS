import Foundation
import SmartTubeIOSCore

extension AuthService {

    // MARK: - Persistence (delegates to TokenManager)

    func saveToKeychain() {
        let access = accessToken
        let refresh = refreshToken
        let expiry = tokenExpiry
        let name = accountName
        let avatar = accountAvatarURL
        persist { tokens, _ in
            await tokens.setToken(
                access: access,
                refresh: refresh,
                expiry: expiry,
                accountName: name,
                avatarURL: avatar
            )
        }
    }

    func loadFromKeychain() {
        let snap = tokenManager.initialSnapshot
        accessToken = snap.accessToken
        refreshToken = snap.refreshToken
        tokenExpiry = snap.tokenExpiry
        accountName = snap.accountName
        accountAvatarURL = snap.accountAvatarURL
        sapisid = snap.sapisid
        gaiaId = snap.gaiaId
        activePageId = snap.pageId
        ActiveChannel.shared.set(pageId: snap.pageId)
        // If the stored access token has already expired, clear it so that
        // view observers (e.g. HomeView.task(id: auth.accessToken)) don't fire
        // API requests with a stale token. scheduleProactiveRefresh() will
        // obtain a fresh token and set accessToken once it succeeds.
        // Without an expiry, as after an interrupted save, the token can't be trusted either, and
        // nothing would ever refresh it.
        if refreshToken != nil, tokenExpiry == nil { tokenExpiry = Date(timeIntervalSince1970: 0) }
        if let expiry = tokenExpiry, expiry <= Date() {
            accessToken = nil
        }
        isSignedIn = accessToken != nil || refreshToken != nil
        if isSignedIn { scheduleProactiveRefresh() }
        // If signed in but no SAPISID, attempt to obtain it in the background.
        // Trigger even when accessToken is nil (expired) — fetchYouTubeWebCookies
        // calls validAccessToken() which refreshes the token if needed before
        // making any API requests (OAuthLogin → Multilogin).
        if isSignedIn && sapisid == nil {
            Task { await self.fetchYouTubeWebCookies() }
        }
    }

    func clearKeychain() {
        let parked = parkedAccounts
        persist { tokens, store in
            await tokens.clearToken()
            // Drops the copy of the active account that a failed `commitAccount` leaves.
            store.save(parked)
        }
    }
}
