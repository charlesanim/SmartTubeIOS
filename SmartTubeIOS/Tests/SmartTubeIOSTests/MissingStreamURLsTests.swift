import Foundation
import Testing

@testable import SmartTubeIOSCore

/// Answers every request with the kind of `/player` response YouTube gives the iOS client:
/// the video plays, and its formats are listed, but none of them has a URL.
private final class URLlessPlayerProtocol: URLProtocol, @unchecked Sendable {
    static let body = Data(
        """
        {"playabilityStatus": {"status": "OK"},
         "videoDetails": {"title": "Me at the zoo", "lengthSeconds": "19"},
         "streamingData": {
           "serverAbrStreamingUrl": "https://example.com/videoplayback",
           "adaptiveFormats": [{"itag": 137, "mimeType": "video/mp4; codecs=\\"avc1\\"", "height": 1080}]}}
        """.utf8)

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url,
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
        else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.body)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite("Player responses without stream URLs")
struct MissingStreamURLsTests {

    @Test("The iOS client reports missing URLs, not an unavailable video")
    func reportsMissingURLs() async {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [URLlessPlayerProtocol.self]
        let api = InnerTubeAPI(authToken: nil, session: URLSession(configuration: configuration))
        await #expect {
            try await api.fetchPlayerInfo(videoId: "jNQXAC9IVRw")
        } throws: { error in
            if case APIError.streamURLsMissing = error { true } else { false }
        }
    }

    @Test("Missing URLs lead to the other clients, signed in or not", arguments: [true, false])
    func triesOtherClients(isSignedIn: Bool) {
        #expect(APIError.streamURLsMissing.canRetryWithOtherClients(isSignedIn: isSignedIn))
    }

    @Test("Sign-in errors lead to the other clients only when signed in", arguments: [true, false])
    func signInErrors(isSignedIn: Bool) {
        #expect(APIError.signInRequired.canRetryWithOtherClients(isSignedIn: isSignedIn) == isSignedIn)
        #expect(APIError.httpError(403).canRetryWithOtherClients(isSignedIn: isSignedIn) == isSignedIn)
    }

    @Test("Blocked networks and unavailable videos aren't asked for again")
    func finalErrors() {
        #expect(!APIError.ipBlocked("VPN").canRetryWithOtherClients(isSignedIn: true))
        #expect(!APIError.unavailable("Private video").canRetryWithOtherClients(isSignedIn: true))
    }
}
