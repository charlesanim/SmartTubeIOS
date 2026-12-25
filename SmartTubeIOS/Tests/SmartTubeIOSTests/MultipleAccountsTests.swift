import Foundation
import Testing

@testable import SmartTubeIOS
@testable import SmartTubeIOSCore

@Suite("ParkedAccountStore")
struct ParkedAccountStoreTests {

    @Test("Accounts survive a relaunch, and saving none removes them")
    func roundTrip() {
        let service = "test-parked-\(UUID().uuidString)"
        let account = ParkedAccount(
            gaiaId: "42", name: "Ann", avatarURL: URL(string: "https://a/b"), pageId: "7", refreshToken: "r")
        ParkedAccountStore(keychainService: service).save([account])
        #expect(ParkedAccountStore(keychainService: service).load() == [account])

        ParkedAccountStore(keychainService: service).save([])
        #expect(ParkedAccountStore(keychainService: service).load().isEmpty)
    }
}

@MainActor
@Suite("AuthService — several accounts", .serialized)
struct MultipleAccountsTests {

    private let service = "test-accounts-\(UUID().uuidString)"

    private func makeAuth() -> AuthService {
        AuthService(
            tokenManager: TokenManager(keychainService: service),
            parkedAccountStore: ParkedAccountStore(keychainService: service))
    }

    /// Mimics what a finished device-code exchange does to AuthService.
    private func signIn(_ auth: AuthService, gaiaId: String?, name: String) {
        auth.beginAccount(gaiaId: gaiaId)
        auth.refreshToken = "refresh-\(name)"
        auth.accessToken = "access-\(name)"
        auth.accountName = name
        auth.isSignedIn = true
    }

    private func cleanUp(_ auth: AuthService) {
        auth.resetChannels()
        auth.parkedAccounts.forEach { auth.removeParkedAccount(id: $0.id) }
    }

    @Test("Adding an account parks the current one")
    func addingParks() {
        let auth = makeAuth()
        defer { cleanUp(auth) }
        signIn(auth, gaiaId: "1", name: "Ann")
        #expect(auth.parkedAccounts.isEmpty)

        signIn(auth, gaiaId: "2", name: "Ben")
        #expect(auth.accountName == "Ben")
        #expect(auth.parkedAccounts.map(\.name) == ["Ann"])
        #expect(auth.parkedAccounts.map(\.refreshToken) == ["refresh-Ann"])
    }

    @Test("Switching swaps the accounts and drops the old one's access token")
    func switching() {
        let auth = makeAuth()
        defer { cleanUp(auth) }
        signIn(auth, gaiaId: "1", name: "Ann")
        auth.activePageId = "brand"
        signIn(auth, gaiaId: "2", name: "Ben")
        #expect(auth.activePageId == nil)

        #expect(auth.activateParkedAccount(id: "1"))
        #expect(auth.isSignedIn)
        #expect(auth.accountName == "Ann")
        #expect(auth.refreshToken == "refresh-Ann")
        #expect(auth.accessToken == nil)
        #expect(auth.sapisid == nil)
        #expect(auth.activePageId == "brand")
        #expect(ActiveChannel.shared.pageId == "brand")
        #expect(auth.parkedAccounts.map(\.name) == ["Ben"])

        #expect(!auth.activateParkedAccount(id: "missing"))
        #expect(auth.accountName == "Ann")
    }

    @Test("Signing in again with a known account doesn't duplicate it")
    func noDuplicates() {
        let auth = makeAuth()
        defer { cleanUp(auth) }
        signIn(auth, gaiaId: "1", name: "Ann")
        signIn(auth, gaiaId: "1", name: "Ann")
        #expect(auth.parkedAccounts.isEmpty)

        signIn(auth, gaiaId: "2", name: "Ben")
        signIn(auth, gaiaId: "1", name: "Ann")
        #expect(auth.parkedAccounts.map(\.name) == ["Ben"])
    }

    @Test("Signing out keeps the other accounts, and one can be switched to")
    func signOutKeepsOthers() {
        let auth = makeAuth()
        defer { cleanUp(auth) }
        signIn(auth, gaiaId: "1", name: "Ann")
        signIn(auth, gaiaId: "2", name: "Ben")
        auth.signOut()
        #expect(!auth.isSignedIn)
        #expect(auth.parkedAccounts.map(\.name) == ["Ann"])

        #expect(auth.activateParkedAccount(id: "1"))
        #expect(auth.accountName == "Ann")
        #expect(auth.parkedAccounts.isEmpty)
    }

    @Test("Reads the account ID from an ID token")
    func idToken() {
        // {"iss":"x","sub":"1234567890"}
        #expect(AuthService.gaiaId(fromIDToken: "h.eyJpc3MiOiJ4Iiwic3ViIjoiMTIzNDU2Nzg5MCJ9.s") == "1234567890")
        #expect(AuthService.gaiaId(fromIDToken: "not a token") == nil)
    }
}
