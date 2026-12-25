import Foundation
import Testing

@testable import SmartTubeIOS
@testable import SmartTubeIOSCore

@Suite("Direct player is the iOS default")
@MainActor
struct DirectPlayerDefaultTests {

    @Test("embedded player is off by default, including for settings saved before the field existed")
    func embeddedPlayerDefaultsOff() throws {
        #expect(AppSettings().useTOSPlayerOnIOS == false)
        let old = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        #expect(old.useTOSPlayerOnIOS == false)
    }

    @Test("embedded player choice survives encode/decode")
    func embeddedPlayerRoundTrips() throws {
        var settings = AppSettings()
        settings.useTOSPlayerOnIOS = true
        let decoded = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings))
        #expect(decoded.useTOSPlayerOnIOS)
    }

    @Test("incognito playback does not record history")
    func incognitoDoesNotRecord() {
        let vm = PlaybackViewModel(api: InnerTubeAPI())
        #expect(vm.recordsHistory)
        vm.isIncognito = true
        #expect(vm.recordsHistory == false)
    }

    @Test(
        "Firebase is enabled only for a real app ID",
        arguments: [
            ("1:1234567890:ios:321abc456def7890", true),
            ("1:000000000000:ios:0000000000000000", false),
            ("1:YOUR_SENDER_ID:ios:YOUR_GOOGLE_APP_ID", false),
            (nil, false),
        ] as [(String?, Bool)])
    func firebaseNeedsRealAppID(appID: String?, usable: Bool) {
        #expect(CrashlyticsLogger.isUsableAppID(appID) == usable)
    }
}
