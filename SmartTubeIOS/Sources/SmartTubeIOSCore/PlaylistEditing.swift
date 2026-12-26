import Foundation
import os

private let tubeLog = Logger(subsystem: appSubsystem, category: "InnerTube")

// MARK: - PlaylistChange

/// A playlist that the user created, renamed or deleted. Posted as `.userPlaylistsDidChange` so that
/// open playlist lists update at once: YouTube's own list can take a while to catch up.
public enum PlaylistChange: Sendable {
    case created(PlaylistInfo)
    case renamed(id: String, title: String)
    case deleted(id: String)

    private static let userInfoKey = "change"

    @MainActor
    public func post() {
        NotificationCenter.default.post(
            name: .userPlaylistsDidChange, object: nil, userInfo: [Self.userInfoKey: self])
    }

    public init?(_ notification: Notification) {
        guard let change = notification.userInfo?[Self.userInfoKey] as? PlaylistChange else { return nil }
        self = change
    }
}

public extension Notification.Name {
    /// Carries a `PlaylistChange`.
    static let userPlaylistsDidChange = Notification.Name("com.smarttube.userPlaylistsDidChange")
}

extension PlaylistInfo {
    /// Whether a playlist from the user's library can be renamed or deleted. System lists such as
    /// Watch Later ("WL") and Liked videos ("LL") can't. A playlist saved from another channel looks
    /// the same as the user's own here, and YouTube refuses the change.
    public static func canEdit(id: String) -> Bool { id.hasPrefix("PL") }
}

// MARK: - Playlist create / rename / delete

extension InnerTubeAPI {

    /// Creates a private playlist, optionally with videos in it. Requires authentication.
    public func createPlaylist(title: String, videoIds: [String] = []) async throws -> PlaylistInfo {
        guard authToken != nil else { throw APIError.notAuthenticated }
        var body = makeBody(client: tvClientContext)
        body["title"] = title
        body["privacyStatus"] = "PRIVATE"
        if !videoIds.isEmpty { body["videoIds"] = videoIds }
        let response = try await postTV(endpoint: "playlist/create", body: body)
        guard let id = response["playlistId"] as? String, !id.isEmpty else {
            throw APIError.unavailable("YouTube did not confirm the new playlist")
        }
        tubeLog.notice("createPlaylist → \(id, privacy: .public)")
        return PlaylistInfo(id: id, title: title, videoCount: videoIds.count)
    }

    /// Renames a playlist that the user owns. Requires authentication.
    public func renamePlaylist(playlistId: String, title: String) async throws {
        guard authToken != nil else { throw APIError.notAuthenticated }
        var body = makeBody(client: tvClientContext)
        body["playlistId"] = playlistId
        body["actions"] = [["action": "ACTION_SET_PLAYLIST_NAME", "playlistName": title]]
        try await postPlaylistChange(endpoint: "browse/edit_playlist", body: body)
        tubeLog.notice("renamePlaylist playlistId=\(playlistId, privacy: .public)")
    }

    /// Permanently deletes a playlist that the user owns. Requires authentication.
    public func deletePlaylist(playlistId: String) async throws {
        guard authToken != nil else { throw APIError.notAuthenticated }
        var body = makeBody(client: tvClientContext)
        body["playlistId"] = playlistId
        try await postPlaylistChange(endpoint: "playlist/delete", body: body)
        tubeLog.notice("deletePlaylist playlistId=\(playlistId, privacy: .public)")
    }

    private static let playlistChangeRefused = APIError.unavailable(
        "YouTube refused the change. You can only rename or delete playlists you created.")

    private func postPlaylistChange(endpoint: String, body: [String: Any]) async throws {
        do {
            let response = try await postTV(endpoint: endpoint, body: body)
            // A refused change can still answer HTTP 200.
            if response["error"] != nil || response["status"] as? String == "STATUS_FAILED" {
                throw Self.playlistChangeRefused
            }
        } catch APIError.httpError(let code) where [400, 403, 404].contains(code) {
            throw Self.playlistChangeRefused
        }
    }
}
