import Foundation
import Testing

@testable import SmartTubeIOSCore

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var response: (statusCode: Int, body: Data) = (200, Data())
    nonisolated(unsafe) static var requestedURL: URL?

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.requestedURL = request.url
        guard let url = request.url,
            let httpResponse = HTTPURLResponse(
                url: url, statusCode: Self.response.statusCode, httpVersion: "HTTP/1.1", headerFields: nil)
        else { return }
        client?.urlProtocol(self, didReceive: httpResponse, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Self.response.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite("ReturnYouTubeDislikeService", .serialized)
struct ReturnYouTubeDislikeServiceTests {

    private func fetch(status: Int = 200, json: String) async throws -> VoteCounts? {
        StubURLProtocol.response = (status, Data(json.utf8))
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        return try await ReturnYouTubeDislikeService(session: URLSession(configuration: config))
            .fetchVotes(videoId: "abc&d=1")
    }

    @Test("Parses likes and dislikes and sends only the escaped video ID")
    func parsesVotes() async throws {
        let votes = try await fetch(
            json: #"{"id":"x","likes":1200,"dislikes":34,"rating":4.9,"viewCount":9,"deleted":false}"#)
        #expect(votes == VoteCounts(likes: 1200, dislikes: 34))
        #expect(StubURLProtocol.requestedURL?.query == "videoId=abc%26d%3D1")
    }

    @Test("Unknown videos have no counts")
    func unknownVideo() async throws {
        #expect(try await fetch(status: 404, json: #"{"title":"Not Found"}"#) == nil)
        #expect(try await fetch(json: #"{"likes":5}"#) == nil)
    }

    @Test("Server errors throw, so the caller can retry")
    func serverError() async {
        await #expect(throws: (any Error).self) { try await fetch(status: 500, json: "{}") }
    }
}
