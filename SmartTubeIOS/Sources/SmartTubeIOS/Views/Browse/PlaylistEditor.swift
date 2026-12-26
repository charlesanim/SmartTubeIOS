import SmartTubeIOSCore
import SwiftUI

// MARK: - PlaylistEdit

/// A playlist change that the user has started and still has to name or confirm.
enum PlaylistEdit: Equatable {
    /// Creates a playlist that holds these videos.
    case create(videoIds: [String])
    case rename(id: String, title: String)
    case delete(id: String, title: String)
}

// MARK: - PlaylistEditor

/// Asks for the name or the confirmation that a `PlaylistEdit` needs, sends the change to YouTube,
/// and tells the open playlist lists about it.
private struct PlaylistEditor: ViewModifier {
    @Binding var edit: PlaylistEdit?
    /// True while the change is on its way to YouTube.
    @Binding var isSubmitting: Bool
    let onCompleted: (PlaylistChange) -> Void

    @Environment(\.innerTubeAPI) private var api
    @State private var name = ""
    /// Who was signed in when the edit started.
    @State private var identity: PostingIdentity?
    @State private var errorMessage: String?

    func body(content: Content) -> some View {
        content
            .onChange(of: edit) { _, edit in
                if edit != nil { identity = .current }
                switch edit {
                case .create: name = ""
                case .rename(_, let title): name = title
                case .delete, nil: break
                }
            }
            .alert(namingTitle, isPresented: isShowing(naming: true), presenting: edit) { edit in
                TextField(String(localized: "Name", bundle: .module), text: $name)
                    .accessibilityIdentifier(AccessibilityID.Playlist.nameField)
                Button(String(localized: "Cancel", bundle: .module), role: .cancel) {}
                Button(String(localized: "Save", bundle: .module)) { submit(edit) }
                    .disabled(trimmedName.isEmpty)
            }
            .alert(
                String(localized: "Delete Playlist?", bundle: .module), isPresented: isShowing(naming: false),
                presenting: edit
            ) { edit in
                Button(String(localized: "Delete", bundle: .module), role: .destructive) { submit(edit) }
                Button(String(localized: "Cancel", bundle: .module), role: .cancel) {}
            } message: { edit in
                if case .delete(_, let title) = edit {
                    Text(
                        "\"\(title)\" will be deleted from your YouTube account. This can't be undone.", bundle: .module
                    )
                }
            }
            .alert(
                String(localized: "Could Not Update Playlist", bundle: .module),
                isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }),
                presenting: errorMessage
            ) { _ in
                Button(String(localized: "OK", bundle: .module)) {}
            } message: { message in
                Text(message)
            }
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var namingTitle: String {
        if case .rename = edit { return String(localized: "Rename Playlist", bundle: .module) }
        return String(localized: "New Playlist", bundle: .module)
    }

    private func isShowing(naming: Bool) -> Binding<Bool> {
        Binding(
            get: {
                switch edit {
                case .create, .rename: return naming
                case .delete: return !naming
                case nil: return false
                }
            },
            set: { if !$0 { edit = nil } })
    }

    private func submit(_ edit: PlaylistEdit) {
        let title = trimmedName
        let identity = identity
        guard identity == .current else {
            errorMessage = String(localized: "You switched accounts, so nothing was changed.", bundle: .module)
            return
        }
        isSubmitting = true
        Task {
            defer { isSubmitting = false }
            do {
                let change: PlaylistChange
                switch edit {
                case .create(let videoIds):
                    guard !title.isEmpty else { return }
                    change = .created(try await api.createPlaylist(title: title, videoIds: videoIds))
                case .rename(let id, let oldTitle):
                    guard !title.isEmpty, title != oldTitle else { return }
                    try await api.renamePlaylist(playlistId: id, title: title)
                    change = .renamed(id: id, title: title)
                case .delete(let id, _):
                    try await api.deletePlaylist(playlistId: id)
                    change = .deleted(id: id)
                }
                // The open lists belong to another account now.
                if identity == .current { change.post() }
                onCompleted(change)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

extension View {
    /// Runs the playlist change in `edit` whenever one is set.
    func playlistEditor(
        _ edit: Binding<PlaylistEdit?>, isSubmitting: Binding<Bool> = .constant(false),
        onCompleted: @escaping (PlaylistChange) -> Void = { _ in }
    ) -> some View {
        modifier(PlaylistEditor(edit: edit, isSubmitting: isSubmitting, onCompleted: onCompleted))
    }
}

// MARK: - PlaylistEditButtons

/// The Rename and Delete buttons, for a menu.
struct PlaylistEditButtons: View {
    let playlistId: String
    let title: String
    @Binding var edit: PlaylistEdit?

    var body: some View {
        Button {
            edit = .rename(id: playlistId, title: title)
        } label: {
            Label(String(localized: "Rename Playlist", bundle: .module), systemImage: AppSymbol.rename)
        }
        .accessibilityIdentifier(AccessibilityID.Playlist.renameButton)
        Button(role: .destructive) {
            edit = .delete(id: playlistId, title: title)
        } label: {
            Label(String(localized: "Delete Playlist", bundle: .module), systemImage: AppSymbol.delete)
        }
        .accessibilityIdentifier(AccessibilityID.Playlist.deleteButton)
    }
}

// MARK: - NewPlaylistRow

/// The row above the user's playlists that creates another one.
struct NewPlaylistRow: View {
    @State private var edit: PlaylistEdit?

    var body: some View {
        VStack(spacing: 0) {
            Button {
                edit = .create(videoIds: [])
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: AppSymbol.newPlaylist)
                        .font(.title2)
                        .frame(width: 44, height: 44)
                        .foregroundStyle(Color.accentColor)
                    Text("New Playlist", bundle: .module)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                    Spacer()
                }
                .padding(.horizontal)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(AccessibilityID.Playlist.newButton)
            Divider().padding(.horizontal)
        }
        .playlistEditor($edit)
    }
}
