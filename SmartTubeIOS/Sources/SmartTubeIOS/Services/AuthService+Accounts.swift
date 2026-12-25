import Foundation
import SmartTubeIOSCore

#if canImport(WebKit)
import WebKit
#endif

extension AuthService {

    // MARK: - Several Google accounts
    //
    // One account is active at a time and fills AuthService's own properties. The others
    // wait in `parkedAccounts` with their refresh tokens.

    /// Makes a parked account the active one and parks the current one.
    public func switchAccount(to id: ParkedAccount.ID) {
        guard activateParkedAccount(id: id) else { return }
        startWebSessionCleanup()
        // The access token is nil until this finishes, and feeds reload when the new one arrives.
        Task {
            do { try await fetchUserInfo() } catch {
                authLog.error("switchAccount() failed: \(String(describing: error))")
            }
            // Offline, for example. Keeps trying, or the feeds would stay signed out.
            if accessToken == nil { scheduleProactiveRefresh() }
            await fetchYouTubeWebCookies()
        }
    }

    /// Forgets a parked account. The active account is not affected.
    public func removeParkedAccount(id: ParkedAccount.ID) {
        parkedAccounts.removeAll { $0.id == id }
        let parked = parkedAccounts
        persist { _, store in store.save(parked) }
    }

    /// The part of `switchAccount` that needs no network. Returns false if there is no such account.
    func activateParkedAccount(id: ParkedAccount.ID) -> Bool {
        guard let target = parkedAccounts.first(where: { $0.id == id }) else { return false }
        authLog.notice("switching account; \(self.parkedAccounts.count) parked")
        cancelSignIn()
        beginAccount(gaiaId: target.gaiaId)
        parkedAccounts.removeAll { $0.id == id }

        refreshToken = target.refreshToken
        // Already expired, so every path that checks the expiry fetches a token.
        tokenExpiry = Date(timeIntervalSince1970: 0)
        accountName = target.name
        accountAvatarURL = target.avatarURL
        isSignedIn = true
        restorePageId(target.pageId)
        commitAccount()
        return true
    }

    /// Clears the way for `gaiaId`'s tokens: parks the active account, unless it is the same
    /// one signing in again, and drops a parked copy of the new one. What is already known
    /// about the new account carries over. Follow up with `commitAccount`.
    func beginAccount(gaiaId newId: String?) {
        let isSameAccount = newId != nil && newId == gaiaId
        let known = knownAccount(gaiaId: newId)
        if !isSameAccount {
            if let current = activeAsParked() {
                // An account can learn its ID after a copy with that ID was parked.
                if let gaiaId { parkedAccounts.removeAll { $0.gaiaId == gaiaId } }
                parkedAccounts.append(current)
            }
            WatchLaterMembershipStore.shared.reset()
        }
        if let newId { parkedAccounts.removeAll { $0.gaiaId == newId } }

        clearActiveAccount()
        if !isSameAccount { endAccountSession() }
        gaiaId = newId
        refreshToken = known?.refreshToken
        restorePageId(known?.pageId)
    }

    /// The active or parked account with this ID.
    func knownAccount(gaiaId id: String?) -> ParkedAccount? {
        guard let id else { return nil }
        return id == gaiaId ? activeAsParked() : parkedAccounts.first { $0.gaiaId == id }
    }

    private func activeAsParked() -> ParkedAccount? {
        refreshToken.map {
            ParkedAccount(
                gaiaId: gaiaId, name: accountName, avatarURL: accountAvatarURL, pageId: activePageId,
                refreshToken: $0)
        }
    }

    /// Selects a Brand Account without announcing it: feeds would reload with the previous
    /// account's token. They reload by themselves once the new token arrives.
    private func restorePageId(_ pageId: String?) {
        activePageId = pageId
        ActiveChannel.shared.set(pageId: pageId)
    }

    /// Saves the new active account and the parked ones. An account that moves between the two
    /// is saved in its new place before it leaves the old one, so quitting midway loses none.
    /// `removeActiveFromParked` clears up a leftover copy on the next launch.
    func commitAccount() {
        let parked = parkedAccounts
        let (access, refresh, expiry) = (accessToken, refreshToken, tokenExpiry)
        let (name, avatar, page, gaia) = (accountName, accountAvatarURL, activePageId, gaiaId)
        persist { tokens, store in
            let leaving = store.load().filter { old in !parked.contains { $0.id == old.id } }
            store.save(parked + leaving)
            await tokens.setToken(
                access: access, refresh: refresh, expiry: expiry, accountName: name, avatarURL: avatar)
            await tokens.setSAPISID(nil)
            await tokens.setPageId(page)
            await tokens.setGaiaId(gaia)
            store.save(parked)
        }
    }

    func removeActiveFromParked() {
        guard let refreshToken else { return }
        parkedAccounts.removeAll { $0.refreshToken == refreshToken || ($0.gaiaId != nil && $0.gaiaId == gaiaId) }
    }

    /// Runs Keychain writes one after another, so an older one can't overwrite a newer one.
    func persist(_ write: @escaping @Sendable (TokenManager, ParkedAccountStore) async -> Void) {
        let previous = lastWrite
        lastWrite = Task { [tokenManager, parkedAccountStore] in
            await previous?.value
            await write(tokenManager, parkedAccountStore)
        }
    }

    /// Drops what the app remembers for the account that is no longer active.
    func endAccountSession() {
        accountSession += 1
        Self.deleteGoogleSessionCookies()
        Task { await VideoPreloadCache.shared.endAccountSession() }
    }

    /// Reads the numeric account ID (`sub`) from an OpenID Connect ID token. The token comes
    /// straight from Google over TLS, so its signature isn't checked.
    static func gaiaId(fromIDToken token: String) -> String? {
        let parts = token.split(separator: ".")
        guard parts.count == 3 else { return nil }
        var payload = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
        guard let data = Data(base64Encoded: payload),
            let claims = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return claims["sub"] as? String
    }

    /// Removes the previous account's web session from the embedded players too.
    /// `fetchYouTubeWebCookies` waits for this before it sets up the next one.
    func startWebSessionCleanup() {
        #if canImport(WebKit)
        let previous = webSessionCleanup
        webSessionCleanup = Task {
            await previous?.value
            let store = WKWebsiteDataStore.default().httpCookieStore
            for cookie in await store.allCookies() where Self.isGoogleSessionCookie(cookie) {
                await store.deleteCookie(cookie)
            }
            // A web view may have copied its cookies over in the meantime.
            Self.deleteGoogleSessionCookies()
        }
        #endif
    }

    /// Removes the web session that `fetchYouTubeWebCookies` set up, so requests for the next
    /// account don't carry the previous one's cookies.
    static func deleteGoogleSessionCookies() {
        for cookie in HTTPCookieStorage.shared.cookies ?? [] where isGoogleSessionCookie(cookie) {
            HTTPCookieStorage.shared.deleteCookie(cookie)
        }
    }

    /// Whether `cookie` signs someone in to Google or YouTube, on the web or as a TV.
    /// Others, such as consent cookies, aren't tied to an account.
    static func isGoogleSessionCookie(_ cookie: HTTPCookie) -> Bool {
        let names: Set = [
            "SID", "HSID", "SSID", "APISID", "SAPISID", "SIDCC", "LSID", "LOGIN_INFO", "DEVICE_INFO",
        ]
        let prefixes = ["__Secure-1P", "__Secure-3P", "__Secure-YT_", "__Host-"]
        return (cookie.domain.hasSuffix("google.com") || cookie.domain.hasSuffix("youtube.com"))
            && (names.contains(cookie.name) || prefixes.contains(where: cookie.name.hasPrefix))
    }
}
