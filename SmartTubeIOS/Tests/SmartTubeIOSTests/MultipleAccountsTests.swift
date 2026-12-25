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

    @Test("Signing in again keeps the Brand Account and the refresh token")
    func signingInAgainKeepsDetails() {
        let auth = makeAuth()
        defer { cleanUp(auth) }
        signIn(auth, gaiaId: "1", name: "Ann")
        auth.activePageId = "brand"

        auth.beginAccount(gaiaId: "1")
        #expect(auth.activePageId == "brand")
        #expect(auth.refreshToken == "refresh-Ann")

        signIn(auth, gaiaId: "2", name: "Ben")
        auth.beginAccount(gaiaId: "1")
        #expect(auth.activePageId == "brand")
        #expect(auth.refreshToken == "refresh-Ann")
        #expect(auth.parkedAccounts.map(\.name) == ["Ben"])
    }

    @Test("An account that learns its ID late replaces its parked copy")
    func lateIdReplacesCopy() {
        let auth = makeAuth()
        defer { cleanUp(auth) }
        signIn(auth, gaiaId: "1", name: "Old")
        signIn(auth, gaiaId: nil, name: "New")
        auth.gaiaId = "1"
        signIn(auth, gaiaId: "2", name: "Ben")
        #expect(auth.parkedAccounts.map(\.name) == ["New"])
    }

    @Test("A switch survives a relaunch, also when it was interrupted")
    func survivesRelaunch() async {
        let auth = makeAuth()
        defer { cleanUp(auth) }
        signIn(auth, gaiaId: "1", name: "Ann")
        auth.activePageId = "brand"
        signIn(auth, gaiaId: "2", name: "Ben")
        #expect(auth.activateParkedAccount(id: "1"))
        await auth.lastWrite?.value

        let tokens = TokenManager(keychainService: service).initialSnapshot
        #expect(tokens.refreshToken == "refresh-Ann")
        #expect(tokens.pageId == "brand")
        #expect(tokens.gaiaId == "1")
        let store = ParkedAccountStore(keychainService: service)
        #expect(store.load().map(\.name) == ["Ben"])

        // Midway, an account can be saved both as the active one and as a parked one.
        let copy = ParkedAccount(gaiaId: "1", name: "Ann", avatarURL: nil, pageId: nil, refreshToken: "refresh-Ann")
        store.save(store.load() + [copy])
        #expect(makeAuth().parkedAccounts.map(\.name) == ["Ben"])
    }

    @Test("Recognizes session cookies, but leaves consent cookies alone")
    func sessionCookies() throws {
        func isSession(_ name: String, _ domain: String = ".youtube.com") throws -> Bool {
            AuthService.isGoogleSessionCookie(
                try #require(HTTPCookie(properties: [.name: name, .value: "x", .domain: domain, .path: "/"])))
        }
        #expect(try isSession("SAPISID"))
        #expect(try isSession("__Secure-YT_TVFAS"))
        #expect(try isSession("DEVICE_INFO"))
        #expect(try !isSession("SOCS"))
        #expect(try !isSession("SAPISID", "example.com"))
    }

    @Test("Results of the previous account's requests don't change Watch Later marks")
    func watchLaterIgnoresOldAccount() throws {
        let defaults = try #require(UserDefaults(suiteName: "test-\(UUID().uuidString)"))
        let store = WatchLaterMembershipStore(defaults: defaults)
        let old = store.account
        store.reset()
        let video = Video(id: "v", title: "T", channelTitle: "C")
        store.markSaved(video, setVideoId: nil, account: old)
        #expect(!store.contains("v"))
        store.markSaved(video, setVideoId: nil, account: store.account)
        store.markRemoved("v", account: old)
        #expect(store.contains("v"))
    }

    @Test("Reads the account ID from an ID token")
    func idToken() {
        // {"iss":"x","sub":"1234567890"}
        #expect(AuthService.gaiaId(fromIDToken: "h.eyJpc3MiOiJ4Iiwic3ViIjoiMTIzNDU2Nzg5MCJ9.s") == "1234567890")
        #expect(AuthService.gaiaId(fromIDToken: "not a token") == nil)
    }
}
