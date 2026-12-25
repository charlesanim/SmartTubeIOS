import Foundation

/// Remembers linked TVs. They live in the Keychain, because whoever has a TV's ID can control it.
public struct PairedTVStore: Sendable {
    private static let key = "st_paired_tvs"
    private static let deviceKey = "st_lounge_device_id"
    private let service: String

    public init(keychainService: String = "com.smarttube.tv") {
        service = keychainService
    }

    public func load() -> [PairedTV] {
        guard let stored = TokenManager.kcGet(service: service, key: Self.key) else { return [] }
        return (try? JSONDecoder().decode([PairedTV].self, from: Data(stored.utf8))) ?? []
    }

    public func save(_ tvs: [PairedTV]) {
        let data = tvs.isEmpty ? nil : try? JSONEncoder().encode(tvs)
        TokenManager.kcSet(service: service, key: Self.key, value: data.flatMap { String(data: $0, encoding: .utf8) })
    }

    /// The random ID this install shows to TVs, created on first use.
    public func deviceId() -> String {
        if let id = TokenManager.kcGet(service: service, key: Self.deviceKey) { return id }
        let id = UUID().uuidString.lowercased()
        TokenManager.kcSet(service: service, key: Self.deviceKey, value: id)
        return id
    }
}
