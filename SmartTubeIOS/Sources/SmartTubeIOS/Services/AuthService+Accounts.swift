import Foundation
import SmartTubeIOSCore

extension AuthService {

    // MARK: - Several Google accounts
    //
    // One account is active at a time and fills AuthService's own properties. The others
    // wait in `parkedAccounts` with their refresh tokens.

    /// Makes a parked account the active one and parks the current one.
    public func switchAccount(to id: ParkedAccount.ID) {
        guard activateParkedAccount(id: id) else { return }
        // The access token is nil until this finishes, and feeds reload when the new one arrives.
        Task {
            do { try await fetchUserInfo() } catch {
                authLog.error("switchAccount() failed: \(String(describing: error))")
            }
            await fetchYouTubeWebCookies()
        }
    }

    /// Forgets a parked account. The active account is not affected.
    public func removeParkedAccount(id: ParkedAccount.ID) {
        parkedAccounts.removeAll { $0.id == id }
        parkedAccountStore.save(parkedAccounts)
    }

    /// The part of `switchAccount` that needs no network. Returns false if there is no such account.
    func activateParkedAccount(id: ParkedAccount.ID) -> Bool {
        guard let target = parkedAccounts.first(where: { $0.id == id }) else { return false }
        authLog.notice("switching account; \(self.parkedAccounts.count) parked")
        cancelSignIn()
        beginAccount(gaiaId: target.gaiaId)
        parkedAccounts.removeAll { $0.id == id }
        parkedAccountStore.save(parkedAccounts)

        refreshToken = target.refreshToken
        // Already expired, so every path that checks the expiry fetches a token.
        tokenExpiry = Date(timeIntervalSince1970: 0)
        accountName = target.name
        accountAvatarURL = target.avatarURL
        isSignedIn = true
        saveToKeychain()
        setActivePageId(target.pageId)
        return true
    }

    /// Clears the way for `gaiaId`'s tokens: parks the active account, unless it is the same
    /// one signing in again, and drops a parked copy of the new one.
    func beginAccount(gaiaId newId: String?) {
        let isSameAccount = newId != nil && newId == gaiaId
        if !isSameAccount, let refreshToken {
            parkedAccounts.append(
                ParkedAccount(
                    gaiaId: gaiaId, name: accountName, avatarURL: accountAvatarURL,
                    pageId: activePageId, refreshToken: refreshToken))
        }
        if !isSameAccount { WatchLaterMembershipStore.shared.reset() }
        if let newId { parkedAccounts.removeAll { $0.gaiaId == newId } }
        parkedAccountStore.save(parkedAccounts)

        clearActiveAccount()
        Self.deleteGoogleSessionCookies()
        gaiaId = newId
        Task {
            await tokenManager.setPageId(nil)
            await tokenManager.setSAPISID(nil)
            await tokenManager.setGaiaId(newId)
        }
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

    /// Removes the web session that `fetchYouTubeWebCookies` set up, so requests for the next
    /// account don't carry the previous one's cookies. Consent cookies stay.
    static func deleteGoogleSessionCookies() {
        let names: Set = ["SID", "HSID", "SSID", "APISID", "SAPISID", "SIDCC", "LSID", "LOGIN_INFO"]
        let securePrefixes = ["__Secure-1P", "__Secure-3P", "__Host-"]
        for cookie in HTTPCookieStorage.shared.cookies ?? []
        where cookie.domain.hasSuffix("google.com") || cookie.domain.hasSuffix("youtube.com") {
            if names.contains(cookie.name) || securePrefixes.contains(where: cookie.name.hasPrefix) {
                HTTPCookieStorage.shared.deleteCookie(cookie)
            }
        }
    }
}
