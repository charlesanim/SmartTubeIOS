import SmartTubeIOSCore
import SwiftUI

// MARK: - PlaylistPickerSheet (#8 — move/copy videos between playlists)
//
// Presented from VideoCardView's "Copy to Playlist" / "Move to Playlist" context menu
// actions. Lists the user's playlists (fetched live — there's no local cache of them),
// lets them pick a destination, and performs the add (copy) or add+remove (move).

struct PlaylistPickerSheet: View {
    enum Mode: Identifiable {
        case copy
        case move

        var id: Self { self }
    }

    let mode: Mode
    let video: Video
    /// The playlist this card is currently being browsed from, if any. Excluded from the
    /// destination list (copying/moving a video into the playlist it's already in is a no-op),
    /// and required (along with `video.setVideoId`) for `.move` to know what to remove from.
    let sourcePlaylistId: String?
    let api: InnerTubeAPI
    let onFinished: (Result<PlaylistInfo, Error>) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var playlists: [PlaylistInfo] = []
    @State private var isLoading = true
    @State private var loadErrorMessage: String?

    var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    ProgressView()
                } else if let loadErrorMessage {
                    ContentUnavailableView(
                        String(localized: "Could Not Load Playlists", bundle: .module),
                        systemImage: "exclamationmark.triangle",
                        description: Text(loadErrorMessage)
                    )
                } else if playlists.isEmpty {
                    ContentUnavailableView(
                        String(localized: "No Playlists", bundle: .module),
                        systemImage: "list.bullet.rectangle"
                    )
                } else {
                    List {
                        Button {
                            accountAtCreation = WatchLaterMembershipStore.shared.account
                            playlistEdit = .create(videoIds: [video.id])
                        } label: {
                            Label(
                                String(localized: "New Playlist", bundle: .module), systemImage: AppSymbol.newPlaylist)
                        }
                        .disabled(isSubmitting)
                        .accessibilityIdentifier(AccessibilityID.Playlist.newButton)
                        ForEach(playlists) { playlist in
                            Button {
                                select(playlist)
                            } label: {
                                HStack {
                                    Text(playlist.title)
                                    Spacer()
                                    if let count = playlist.videoCount {
                                        Text("\(count)")
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .disabled(isSubmitting)
                        }
                    }
                }
            }
            .playlistEditor($playlistEdit) { change in
                if case .created(let playlist) = change { finishCreating(playlist) }
            }
            .navigationTitle(
                mode == .copy
                    ? String(localized: "Copy to Playlist", bundle: .module)
                    : String(localized: "Move to Playlist", bundle: .module)
            )
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel", bundle: .module)) { dismiss() }
                }
            }
        }
        .task { await load() }
    }

    @State private var isSubmitting = false
    @State private var playlistEdit: PlaylistEdit?
    @State private var accountAtCreation: Int?

    private func load() async {
        do {
            var fetched = try await api.fetchUserPlaylists()
            if let sourcePlaylistId {
                fetched.removeAll { $0.id == sourcePlaylistId }
            }
            playlists = fetched
        } catch {
            loadErrorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func select(_ playlist: PlaylistInfo) {
        isSubmitting = true
        let watchLater = WatchLaterMembershipStore.shared
        let account = watchLater.account
        Task {
            do {
                try await api.addToPlaylist(playlistId: playlist.id, videoId: video.id)
                // Another account became active: what follows would act on its playlists.
                guard watchLater.account == account else { return dismiss() }
                if playlist.id == "WL" { watchLater.markSaved(video, setVideoId: nil, account: account) }
                try await removeFromSourceIfMoving()
                onFinished(.success(playlist))
            } catch {
                onFinished(.failure(error))
            }
            dismiss()
        }
    }

    /// The new playlist already has the video in it.
    private func finishCreating(_ playlist: PlaylistInfo) {
        // Another account became active: what follows would act on its playlists.
        guard WatchLaterMembershipStore.shared.account == accountAtCreation else { return dismiss() }
        isSubmitting = true
        Task {
            do {
                try await removeFromSourceIfMoving()
                onFinished(.success(playlist))
            } catch {
                onFinished(.failure(error))
            }
            dismiss()
        }
    }

    private func removeFromSourceIfMoving() async throws {
        guard mode == .move, let sourcePlaylistId, let setVideoId = video.setVideoId else { return }
        let account = WatchLaterMembershipStore.shared.account
        try await api.removeFromPlaylist(playlistId: sourcePlaylistId, setVideoId: setVideoId)
        if sourcePlaylistId == "WL" { WatchLaterMembershipStore.shared.markRemoved(video.id, account: account) }
    }
}
