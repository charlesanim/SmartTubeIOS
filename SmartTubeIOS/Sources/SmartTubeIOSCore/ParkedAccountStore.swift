import Foundation

// MARK: - ParkedAccount

/// A signed-in Google account that isn't the active one. It holds just what is needed to
/// make it active again; access tokens and cookies are fetched afresh on every switch.
public struct ParkedAccount: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    /// Numeric Google Account ID, when known.
    public let gaiaId: String?
    public let name: String?
    public let avatarURL: URL?
    /// The Brand Account that was selected when the account was parked.
    public let pageId: String?
    public let refreshToken: String

    public init(gaiaId: String?, name: String?, avatarURL: URL?, pageId: String?, refreshToken: String) {
        self.id = gaiaId ?? UUID().uuidString
        self.gaiaId = gaiaId
        self.name = name
        self.avatarURL = avatarURL
        self.pageId = pageId
        self.refreshToken = refreshToken
    }
}

// MARK: - ParkedAccountStore

/// Keeps the parked accounts in the Keychain, next to TokenManager's active account.
public struct ParkedAccountStore: Sendable {
    private static let key = "st_parked_accounts"
    private let service: String

    public init(keychainService: String = "com.smarttube.auth") {
        service = keychainService
    }

    public func load() -> [ParkedAccount] {
        guard let stored = TokenManager.kcGet(service: service, key: Self.key) else { return [] }
        return (try? JSONDecoder().decode([ParkedAccount].self, from: Data(stored.utf8))) ?? []
    }

    public func save(_ accounts: [ParkedAccount]) {
        let data = accounts.isEmpty ? nil : try? JSONEncoder().encode(accounts)
        TokenManager.kcSet(service: service, key: Self.key, value: data.flatMap { String(data: $0, encoding: .utf8) })
    }
}
