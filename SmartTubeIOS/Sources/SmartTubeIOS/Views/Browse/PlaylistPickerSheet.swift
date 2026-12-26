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
        /// Plain "Save to Playlist" (the Shorts ⋯ menu): an add, worded for a video
        /// that isn't being browsed from a playlist.
        case save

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
                } else {
                    List {
                        Button {
                            identityAtCreation = .current
                            playlistEdit = .create(videoIds: [video.id])
                        } label: {
                            Label(
                                String(localized: "New Playlist", bundle: .module), systemImage: AppSymbol.newPlaylist)
                        }
                        .disabled(isSubmitting || isCreating)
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
                            .disabled(isSubmitting || isCreating)
                        }
                    }
                }
            }
            .playlistEditor($playlistEdit, isSubmitting: $isCreating) { change in
                if case .created(let playlist) = change { finishCreating(playlist) }
            }
            .navigationTitle(title)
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
    @State private var isCreating = false
    @State private var playlistEdit: PlaylistEdit?
    @State private var identityAtCreation: PostingIdentity?

    private var title: String {
        switch mode {
        case .copy: String(localized: "Copy to Playlist", bundle: .module)
        case .move: String(localized: "Move to Playlist", bundle: .module)
        case .save: String(localized: "Save to Playlist", bundle: .module)
        }
    }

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
        let identity = PostingIdentity.current
        Task {
            do {
                try await api.addToPlaylist(playlistId: playlist.id, videoId: video.id)
                // Another account or channel became active: what follows would act on its playlists.
                guard identity == .current else { return dismiss() }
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
        // Another account or channel became active: what follows would act on its playlists.
        guard identityAtCreation == .current else { return dismiss() }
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
