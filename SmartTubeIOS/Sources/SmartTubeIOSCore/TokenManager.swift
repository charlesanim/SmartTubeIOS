import Foundation
import os

private let tokenLog = Logger(subsystem: appSubsystem, category: "Auth")

// MARK: - TokenManager
//
// Actor that owns all Keychain storage for OAuth tokens.
//
// AuthService creates and holds a TokenManager, reading initial token state
// via `initialSnapshot` (nonisolated — safe from synchronous init).
// Consumers that want to react to future token changes subscribe to `updates`.
//
// Conservative scope (task #62): AuthService delegates Keychain I/O here but
// still maintains its own @Observable stored vars for UI binding. The
// AsyncStream is available for future consumer migration but not yet consumed
// by InnerTubeAPI / VideoPreloadCache.

public actor TokenManager {

    // MARK: - Types

    public enum Update: Sendable {
        case refreshed(token: String?, expiresAt: Date?)
        case signedOut
    }

    public struct Snapshot: Sendable {
        public let accessToken: String?
        public let refreshToken: String?
        public let tokenExpiry: Date?
        public let accountName: String?
        public let accountAvatarURL: URL?
        /// YouTube.com SAPISID cookie for WEB_CREATOR SAPISIDHASH auth.
        public let sapisid: String?
        /// Selected Brand Account (nil = primary account).
        public let pageId: String?
        /// Numeric Google Account ID, when known. Tells accounts apart when several are signed in.
        public let gaiaId: String?
    }

    // MARK: - State

    private var accessToken: String?
    private var refreshToken: String?
    private var tokenExpiry: Date?
    private var accountName: String?
    private var accountAvatarURL: URL?
    private var sapisid: String?
    private var pageId: String?

    private let service: String

    // MARK: - Stream

    private var continuation: AsyncStream<Update>.Continuation?

    /// Subscribe to receive future token updates without polling AuthService.
    /// `nonisolated let` — accessible without `await`, safe cross-actor.
    public nonisolated let updates: AsyncStream<Update>

    // MARK: - Initial snapshot

    /// Snapshot of Keychain values at init time.
    /// `nonisolated let` — AuthService.init() reads this without `await`.
    public nonisolated let initialSnapshot: Snapshot

    // MARK: - Init

    public init(keychainService: String = "com.smarttube.auth") {
        service = keychainService

        var cont: AsyncStream<Update>.Continuation!
        let stream = AsyncStream<Update> { cont = $0 }
        updates = stream
        continuation = cont

        let snap = Snapshot(
            accessToken: Self.kcGet(service: keychainService, key: "st_access_token"),
            refreshToken: Self.kcGet(service: keychainService, key: "st_refresh_token"),
            tokenExpiry: {
                guard let s = Self.kcGet(service: keychainService, key: "st_token_expiry")
                else { return nil }
                return ISO8601DateFormatter().date(from: s)
            }(),
            accountName: Self.kcGet(service: keychainService, key: "st_account_name"),
            accountAvatarURL: Self.kcGet(service: keychainService, key: "st_avatar_url")
                .flatMap(URL.init(string:)),
            sapisid: Self.kcGet(service: keychainService, key: "st_sapisid"),
            pageId: Self.kcGet(service: keychainService, key: "st_page_id"),
            gaiaId: Self.kcGet(service: keychainService, key: "st_gaia_id")
        )
        initialSnapshot = snap
        accessToken = snap.accessToken
        refreshToken = snap.refreshToken
        tokenExpiry = snap.tokenExpiry
        accountName = snap.accountName
        accountAvatarURL = snap.accountAvatarURL
        sapisid = snap.sapisid
        pageId = snap.pageId
    }

    // MARK: - Reads

    public func currentAccessToken() -> String? { accessToken }
    public func currentRefreshToken() -> String? { refreshToken }
    public func currentTokenExpiry() -> Date? { tokenExpiry }
    public func currentAccountName() -> String? { accountName }
    public func currentAvatarURL() -> URL? { accountAvatarURL }
    public func currentPageId() -> String? { pageId }
    public func isSignedIn() -> Bool { accessToken != nil }

    // MARK: - Mutations

    public func setToken(
        access: String?,
        refresh: String?,
        expiry: Date?,
        accountName: String?,
        avatarURL: URL?
    ) {
        self.accessToken = access
        self.refreshToken = refresh
        self.tokenExpiry = expiry
        self.accountName = accountName
        self.accountAvatarURL = avatarURL
        persistToKeychain()
        continuation?.yield(.refreshed(token: access, expiresAt: expiry))
    }

    /// Replaces everything about the active account. The old account's values are deleted first,
    /// so quitting midway can't leave one account's tokens next to another one's ID.
    /// Returns whether the refresh token, which can't be fetched again, is safely stored.
    @discardableResult
    public func setAccount(_ account: ParkedAccount, access: String?, expiry: Date?) -> Bool {
        sapisid = nil
        deleteFromKeychain()
        // First, because launch reconciliation recognizes the account by it.
        Self.kcSet(service: service, key: "st_refresh_token", value: account.refreshToken)
        setGaiaId(account.gaiaId)
        setPageId(account.pageId)
        setToken(
            access: access, refresh: account.refreshToken, expiry: expiry, accountName: account.name,
            avatarURL: account.avatarURL)
        return isStored(refreshToken: account.refreshToken)
    }

    /// Whether the Keychain has this as the active account's token.
    public func isStored(refreshToken: String) -> Bool {
        Self.kcGet(service: service, key: "st_refresh_token") == refreshToken
    }

    /// Persists the SAPISID cookie to Keychain so it survives app restarts and
    /// is available on the next launch without requiring a fresh cookie exchange.
    public func setSAPISID(_ value: String?) {
        sapisid = value
        Self.kcSet(service: service, key: "st_sapisid", value: value)
    }

    public func setPageId(_ value: String?) {
        pageId = value
        Self.kcSet(service: service, key: "st_page_id", value: value)
    }

    public func setGaiaId(_ value: String?) {
        Self.kcSet(service: service, key: "st_gaia_id", value: value)
    }

    public func clearToken() {
        accessToken = nil
        refreshToken = nil
        tokenExpiry = nil
        accountName = nil
        accountAvatarURL = nil
        sapisid = nil
        pageId = nil
        deleteFromKeychain()
        continuation?.yield(.signedOut)
    }

    // MARK: - Private Keychain I/O

    private func persistToKeychain() {
        let fmt = ISO8601DateFormatter()
        Self.kcSet(service: service, key: "st_access_token", value: accessToken)
        Self.kcSet(service: service, key: "st_refresh_token", value: refreshToken)
        Self.kcSet(service: service, key: "st_token_expiry", value: tokenExpiry.map { fmt.string(from: $0) })
        Self.kcSet(service: service, key: "st_account_name", value: accountName)
        Self.kcSet(service: service, key: "st_avatar_url", value: accountAvatarURL?.absoluteString)
    }

    private func deleteFromKeychain() {
        for key in [
            "st_access_token", "st_refresh_token", "st_token_expiry",
            "st_account_name", "st_avatar_url", "st_sapisid", "st_page_id", "st_gaia_id",
        ] {
            Self.kcDelete(service: service, key: key)
        }
    }

    // MARK: - Static (nonisolated) Keychain helpers
    // Static methods are nonisolated — safe to call from actor init.

    static func kcGet(service: String, key: String) -> String? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: key,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
            let data = result as? Data
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func kcSet(service: String, key: String, value: String?) {
        guard let value, let data = value.data(using: .utf8) else { return kcDelete(service: service, key: key) }
        // Updating in place never leaves a moment without a value.
        let itemQuery: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: key,
        ]
        let changes: [CFString: Any] = [
            kSecValueData: data,
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlock,
        ]
        let updated = SecItemUpdate(itemQuery as CFDictionary, changes as CFDictionary)
        guard updated == errSecItemNotFound else {
            // The old value stays: these are refresh tokens, and a failed write must not lose them.
            if updated != errSecSuccess {
                tokenLog.error("Keychain update of \(key, privacy: .public) failed: \(updated)")
            }
            return
        }
        let addQuery: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: key,
            kSecValueData: data,
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlock,
        ]
        let added = SecItemAdd(addQuery as CFDictionary, nil)
        if added != errSecSuccess { tokenLog.error("Keychain add of \(key, privacy: .public) failed: \(added)") }
    }

    private static func kcDelete(service: String, key: String) {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: key,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
