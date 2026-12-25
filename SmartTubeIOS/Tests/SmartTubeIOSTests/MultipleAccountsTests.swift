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

    @Test("The copy of an account that couldn't be stored stays until signing out")
    func keepsUnstoredCopy() async {
        let auth = makeAuth()
        let store = ParkedAccountStore(keychainService: service)
        signIn(auth, gaiaId: "1", name: "Ann")  // Never committed, so its token isn't stored.
        auth.removeParkedAccount(id: "2")
        await auth.lastWrite?.value
        #expect(store.load().map(\.refreshToken) == ["refresh-Ann"])
        auth.clearSession()
        auth.clearKeychain()
        await auth.lastWrite?.value
        #expect(store.load().isEmpty)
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
        #expect(auth.accountName == "Ann")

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
        let relaunched = makeAuth()
        relaunched.clearSession()  // Before its refresh and cookie tasks get to run.
        #expect(relaunched.parkedAccounts.map(\.name) == ["Ben"])
        await relaunched.lastWrite?.value
        #expect(store.load().map(\.name) == ["Ben"])
    }

    @Test("A cancelled sign-in doesn't replace the account, even if Google's answer is already here")
    func ignoresCancelledSignIn() throws {
        let auth = makeAuth()
        let url = try #require(URL(string: "https://oauth2.googleapis.com/token"))
        let answer = Data(#"{"access_token":"new","refresh_token":"new-r","expires_in":3600}"#.utf8)
        let ok = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))

        auth.currentDeviceCode = "code"
        auth.cancelSignIn()
        #expect(throws: CancellationError.self) {
            try auth.completeExchange(of: "code", data: answer, response: ok)
        }
        #expect(!auth.isSignedIn)

        auth.currentDeviceCode = "code"
        try auth.completeExchange(of: "code", data: answer, response: ok)
        #expect(auth.refreshToken == "new-r")
        auth.signOut()
    }

    @Test("An account saved without its token's expiry still gets a new token")
    func refreshesWithoutExpiry() async {
        let tokens = TokenManager(keychainService: service)
        await tokens.setToken(access: "a", refresh: "r", expiry: nil, accountName: "Ann", avatarURL: nil)
        let auth = makeAuth()
        #expect(auth.accessToken == nil)
        #expect(auth.tokenExpiry != nil)
        auth.signOut()
    }

    @Test("Quitting while the active account is being replaced loses neither account")
    func interruptedSwitch() async {
        let ann = ParkedAccount(gaiaId: "1", name: "Ann", avatarURL: nil, pageId: "brand", refreshToken: "refresh-Ann")
        let ben = ParkedAccount(gaiaId: "2", name: "Ben", avatarURL: nil, pageId: nil, refreshToken: "refresh-Ben")
        let store = ParkedAccountStore(keychainService: service)
        store.save([ann, ben])
        // The old account's values are gone, and only the new one's first value is saved.
        TokenManager.kcSet(service: service, key: "st_refresh_token", value: "refresh-Ann")

        let auth = makeAuth()
        defer { cleanUp(auth) }
        #expect(auth.accountName == "Ann")
        #expect(auth.gaiaId == "1")
        #expect(auth.activePageId == "brand")
        #expect(auth.parkedAccounts == [ben])
        auth.clearSession()  // Before its refresh and cookie tasks get to run.
        await auth.lastWrite?.value
        #expect(TokenManager(keychainService: service).initialSnapshot.gaiaId == "1")
        #expect(store.load() == [ben])
    }

    @Test("Replacing the active account leaves nothing of the old one behind")
    func replacingAccount() async {
        let tokens = TokenManager(keychainService: service)
        await tokens.setAccount(
            ParkedAccount(
                gaiaId: "1", name: "Ann", avatarURL: URL(string: "https://a/b"), pageId: "brand", refreshToken: "r"),
            access: "a", expiry: Date())
        await tokens.setSAPISID("cookie")
        await tokens.setAccount(
            ParkedAccount(gaiaId: nil, name: nil, avatarURL: nil, pageId: nil, refreshToken: "r2"),
            access: nil, expiry: nil)
        let saved = TokenManager(keychainService: service).initialSnapshot
        #expect(saved.refreshToken == "r2")
        #expect(saved.accessToken == nil && saved.tokenExpiry == nil && saved.sapisid == nil)
        #expect(saved.accountName == nil && saved.accountAvatarURL == nil)
        #expect(saved.pageId == nil && saved.gaiaId == nil)
    }

    @Test("Signing out forgets the account's Watch Later marks")
    func signOutResetsWatchLater() {
        let auth = makeAuth()
        defer { cleanUp(auth) }
        signIn(auth, gaiaId: "1", name: "Ann")
        let account = WatchLaterMembershipStore.shared.account
        auth.signOut()
        #expect(WatchLaterMembershipStore.shared.account > account)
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

@MainActor
@Suite("Account switch — feeds and cache", .serialized)
struct AccountSwitchDataTests {

    private func feed(_ id: String, token: String? = nil) -> VideoGroup {
        VideoGroup(
            title: id, videos: [Video(id: id, title: id, channelTitle: "C")], nextPageToken: token)
    }

    @Test("The previous account's feed disappears before the next account's token arrives")
    func homeFeedClears() async {
        let api = MockInnerTubeAPI()
        api.homeRowsResult = [feed("ann")]
        let home = HomeViewModel(api: api)
        defer { home.cancel() }
        await home.updateAuthToken("ann", account: 1)
        for _ in 0..<1_000 where home.isRefreshing { await Task.yield() }
        #expect(home.mergedVideos.map(\.id) == ["ann"])

        await home.updateAuthToken(nil, account: 2)
        #expect(home.mergedVideos.isEmpty)
        #expect(home.isLoadingAny)

        api.homeRowsResult = [feed("ben")]
        await home.updateAuthToken("ben", account: 2)
        for _ in 0..<1_000 where home.isRefreshing { await Task.yield() }
        #expect(home.mergedVideos.map(\.id) == ["ben"])
    }

    @Test("A page requested for the previous account isn't added to the next one's feed")
    func stalePageIsDropped() async {
        let api = MockInnerTubeAPI()
        api.homeRowsResult = [feed("ann", token: "page-2")]
        let home = HomeViewModel(api: api)
        defer { home.cancel() }
        await home.updateAuthToken("ann", account: 1)
        for _ in 0..<1_000 where home.isRefreshing { await Task.yield() }
        #expect(home.mergedVideos.map(\.id) == ["ann"])

        api.homeRowsResult = [feed("late")]
        home.loadMore(sectionId: BrowseSection.SectionType.home.rawValue)
        await home.updateAuthToken(nil, account: 2)
        for _ in 0..<1_000 { await Task.yield() }
        #expect(api.calls.contains { $0.method == "fetchHomeRows" && $0.args == ["page-2"] })
        #expect(home.mergedVideos.isEmpty)
    }

    @Test("The cache drops what belongs to the previous account, also when it arrives late")
    func cacheDropsAccountData() async throws {
        let cache = VideoPreloadCache.shared
        let id = "account-switch-\(UUID().uuidString)"
        let urls = try trackingURLs()
        let info = PlayerInfo(
            video: Video(id: id, title: "T", channelTitle: "C"), formats: [], hlsURL: nil, dashURL: nil,
            captionTracks: [], trackingURLs: urls, endCards: [])
        let old = await cache.accountSession
        await cache.store(playerInfo: info, for: id, session: old)
        await cache.store(trackingURLs: urls, for: id, session: old)
        #expect(await cache.consume(videoId: id).playerInfo != nil)

        await cache.endAccountSession(token: nil, sapisid: nil)
        #expect(await cache.consume(videoId: id).playerInfo == nil)
        await cache.store(playerInfo: info, for: id, session: old)
        await cache.store(trackingURLs: urls, for: id, session: old)
        let cached = await cache.consume(videoId: id)
        #expect(cached.playerInfo == nil)
        #expect(cached.trackingURLs == nil)
    }

    private func trackingURLs() throws -> PlaybackTrackingURLs {
        PlaybackTrackingURLs(
            playbackURL: try #require(URL(string: "https://www.youtube.com/api/stats/playback?ei=e&vm=v&of=o")),
            watchtimeURL: try #require(URL(string: "https://www.youtube.com/api/stats/watchtime?ei=e&vm=v&of=o")))
    }

    @Test("Ending an account's session doesn't clear credentials that have replaced its own")
    func keepsNewerCredentials() async {
        let api = InnerTubeAPI()
        await api.setAuthToken("ben")
        await api.setSAPISID("ben")
        await api.clearCredentials(token: "ann", sapisid: "ann")
        #expect(await api.authToken == "ben")
        #expect(await api.hasSAPISID)
        await api.clearCredentials(token: "ben", sapisid: "ben")
        #expect(await api.authToken == nil)
        #expect(await !api.hasSAPISID)
    }

    @Test("An open player stops reporting to the account that was signed out or switched away from")
    func playerStopsReporting() throws {
        let player = PlaybackViewModel(api: InnerTubeAPI())
        player.updateAuthToken("ann")
        player.tracker.setTrackingURLs(try trackingURLs())
        #expect(player.tracker.hasTrackingSession)
        // The player view repeats this whenever it appears.
        player.updateAuthToken("ann")
        #expect(player.tracker.hasTrackingSession)
        player.updateAuthToken(nil)
        #expect(!player.tracker.hasTrackingSession)
    }

    @Test("Another account's token resets an open player, also without a signed-out moment in between")
    func playerFollowsAccount() throws {
        let player = PlaybackViewModel(api: InnerTubeAPI())
        player.updateAuthToken("ann", account: 1)
        player.tracker.setTrackingURLs(try trackingURLs())
        player.likeDislike.setLikeStatus(.like)
        player.updateAuthToken("ann-2", account: 1)
        #expect(player.likeStatus == .like)
        player.tracker.setTrackingURLs(try trackingURLs())
        player.updateAuthToken("ben", account: 2)
        #expect(player.likeStatus == .none)
        #expect(!player.tracker.hasTrackingSession)
    }

    #if !os(tvOS)
    @Test("So does the embedded player")
    func embeddedPlayerStopsReporting() throws {
        let player = TOSPlayerViewModel(videoId: "v", api: InnerTubeAPI())
        player.tracker.setTrackingURLs(try trackingURLs())
        player.lastTrackingResolveFailureAt = Date()
        player.updateAuthToken(nil)
        #expect(!player.tracker.hasTrackingSession)
        #expect(player.lastTrackingResolveFailureAt == nil)
    }
    #endif
}
