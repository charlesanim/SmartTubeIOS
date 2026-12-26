import Foundation
import Testing

@testable import SmartTubeIOSCore

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Answers every request with `response`, and keeps what was sent.
private final class PlaylistEditStub: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var response: (status: Int, body: String) = (200, "{}")
    nonisolated(unsafe) static var sent: (path: String, body: [String: Any])?

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url,
            let answer = HTTPURLResponse(
                url: url, statusCode: Self.response.status, httpVersion: nil, headerFields: nil)
        else { return }
        let body = (try? JSONSerialization.jsonObject(with: Self.bodyData(of: request))) as? [String: Any]
        Self.sent = (url.path, body ?? [:])
        client?.urlProtocol(self, didReceive: answer, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(Self.response.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private static func bodyData(of request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 {
            data.append(buffer, count: count)
        }
        return data
    }
}

@Suite("Playlist create, rename and delete", .serialized)
struct PlaylistEditingTests {

    private func makeAPI(token: String? = "fake-token") -> InnerTubeAPI {
        PlaylistEditStub.sent = nil
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PlaylistEditStub.self]
        return InnerTubeAPI(authToken: token, session: URLSession(configuration: config))
    }

    @Test("Creating sends a private playlist with its videos and returns the new ID")
    func create() async throws {
        PlaylistEditStub.response = (200, #"{"playlistId": "PLnew"}"#)
        let playlist = try await makeAPI().createPlaylist(title: "Trips", videoIds: ["v1"])

        #expect(playlist.id == "PLnew")
        #expect(playlist.title == "Trips")
        #expect(playlist.videoCount == 1)
        let sent = try #require(PlaylistEditStub.sent)
        #expect(sent.path.hasSuffix("/playlist/create"))
        #expect(sent.body["title"] as? String == "Trips")
        #expect(sent.body["privacyStatus"] as? String == "PRIVATE")
        #expect(sent.body["videoIds"] as? [String] == ["v1"])
    }

    @Test("Creating fails when YouTube does not return an ID")
    func createUnconfirmed() async {
        PlaylistEditStub.response = (200, "{}")
        await #expect(throws: APIError.self) { try await makeAPI().createPlaylist(title: "Trips") }
    }

    @Test("Renaming sends the new name for that playlist")
    func rename() async throws {
        PlaylistEditStub.response = (200, #"{"status": "STATUS_SUCCEEDED"}"#)
        try await makeAPI().renamePlaylist(playlistId: "PL1", title: "New name")

        let sent = try #require(PlaylistEditStub.sent)
        #expect(sent.path.hasSuffix("/browse/edit_playlist"))
        #expect(sent.body["playlistId"] as? String == "PL1")
        let action = try #require((sent.body["actions"] as? [[String: Any]])?.first)
        #expect(action["action"] as? String == "ACTION_SET_PLAYLIST_NAME")
        #expect(action["playlistName"] as? String == "New name")
    }

    @Test("A refused rename is an error, whether by status or by HTTP code")
    func renameRefused() async {
        PlaylistEditStub.response = (200, #"{"status": "STATUS_FAILED"}"#)
        await #expect(throws: APIError.self) { try await makeAPI().renamePlaylist(playlistId: "PL1", title: "X") }
        PlaylistEditStub.response = (403, "{}")
        await #expect(throws: APIError.self) { try await makeAPI().renamePlaylist(playlistId: "PL1", title: "X") }
        PlaylistEditStub.response = (200, #"{"error": {"code": 400}}"#)
        await #expect(throws: APIError.self) { try await makeAPI().renamePlaylist(playlistId: "PL1", title: "X") }
        await #expect(throws: APIError.self) { try await makeAPI().deletePlaylist(playlistId: "PL1") }
    }

    @Test("Deleting names only that playlist")
    func delete() async throws {
        PlaylistEditStub.response = (200, "{}")
        try await makeAPI().deletePlaylist(playlistId: "PL1")

        let sent = try #require(PlaylistEditStub.sent)
        #expect(sent.path.hasSuffix("/playlist/delete"))
        #expect(sent.body["playlistId"] as? String == "PL1")
    }

    @Test("Nothing is sent when signed out")
    func signedOut() async {
        let api = makeAPI(token: nil)
        await #expect(throws: APIError.self) { try await api.createPlaylist(title: "Trips") }
        await #expect(throws: APIError.self) { try await api.deletePlaylist(playlistId: "PL1") }
        #expect(PlaylistEditStub.sent == nil)
    }

    @Test("Watch Later and Liked videos can't be edited")
    func systemPlaylists() {
        #expect(PlaylistInfo.canEdit(id: "PLabc"))
        for id in ["WL", "LL", CurrentQueueStore.playlistID] {
            #expect(!PlaylistInfo.canEdit(id: id))
        }
    }

    @Test("A change survives being posted as a notification")
    func notificationRoundTrip() {
        let name = Notification.Name.userPlaylistsDidChange
        let change = PlaylistChange(Notification(name: name, userInfo: ["change": PlaylistChange.deleted(id: "PL1")]))
        guard case .deleted("PL1") = change else {
            Issue.record("Expected the deleted playlist, got \(String(describing: change))")
            return
        }
        #expect(PlaylistChange(Notification(name: name)) == nil)
    }
}

@Suite("Playlists section after a change")
@MainActor
struct PlaylistSectionChangeTests {

    private func loadedVM() async -> BrowseViewModel {
        let mock = MockInnerTubeAPI()
        mock.playlistsResult = [
            PlaylistInfo(id: "WL", title: "Watch Later"), PlaylistInfo(id: "PL1", title: "One", videoCount: 3),
        ]
        let vm = BrowseViewModel(api: mock)
        vm.select(section: BrowseSection(type: .playlists))
        await loaded(vm)
        return vm
    }

    private func loaded(_ vm: BrowseViewModel) async {
        for _ in 0..<100_000 where vm.videoGroups.isEmpty { await Task.yield() }
    }

    private func cards(_ vm: BrowseViewModel) -> [String] {
        vm.videoGroups.flatMap(\.videos).map { "\($0.id) \($0.title)" }
    }

    @Test("Created, renamed and deleted playlists show without a refresh")
    func changes() async {
        let vm = await loadedVM()
        #expect(cards(vm) == ["WL Watch Later", "PL1 One"])

        vm.applyPlaylistChange(.created(PlaylistInfo(id: "PL2", title: "Two", videoCount: 0)))
        #expect(cards(vm) == ["WL Watch Later", "PL2 Two", "PL1 One"])

        vm.applyPlaylistChange(.renamed(id: "PL1", title: "Uno"))
        #expect(cards(vm) == ["WL Watch Later", "PL2 Two", "PL1 Uno"])

        vm.applyPlaylistChange(.deleted(id: "PL2"))
        #expect(cards(vm) == ["WL Watch Later", "PL1 Uno"])
    }

    @Test("The first playlist shows in an empty section")
    func firstPlaylist() async {
        let vm = BrowseViewModel(api: MockInnerTubeAPI())
        vm.select(section: BrowseSection(type: .playlists))
        for _ in 0..<100_000 where vm.isLoading { await Task.yield() }
        vm.applyPlaylistChange(.renamed(id: "PL1", title: "Uno"))
        #expect(cards(vm).isEmpty)

        vm.applyPlaylistChange(.created(PlaylistInfo(id: "PL1", title: "One", videoCount: 0)))
        #expect(cards(vm) == ["PL1 One"])
        #expect(!vm.isAuthRequired)
    }

    @Test("Another account or channel is another posting identity")
    func postingIdentity() {
        let identity = PostingIdentity(account: 1, pageId: nil)
        #expect(identity == PostingIdentity(account: 1, pageId: nil))
        #expect(identity != PostingIdentity(account: 2, pageId: nil))
        #expect(identity != PostingIdentity(account: 1, pageId: "brand"))
    }
}
