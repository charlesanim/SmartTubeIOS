#if !os(tvOS)
import SmartTubeIOSCore
import SwiftUI

// MARK: - PublicPostComposer

/// Sheet for writing a comment, a reply or a chat message. It is a sheet, not part of the panel
/// behind it, so that the keyboard never covers the text. The text stays until YouTube has it.
struct PublicPostComposer: View {
    let title: LocalizedStringKey
    let videoId: String
    let maxLength: Int
    /// Throws `PublicPostError`.
    let post: (String) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @FocusState private var isFocused: Bool
    @State private var text: String
    @State private var isPosting = false
    @State private var error: PublicPostError?
    /// Who was signed in when the composer opened.
    @State private var identity = PostingIdentity.current

    init(
        title: LocalizedStringKey, videoId: String, initialText: String = "", maxLength: Int,
        post: @escaping (String) async throws -> Void
    ) {
        self.title = title
        self.videoId = videoId
        self.maxLength = maxLength
        self.post = post
        _text = State(initialValue: initialText)
    }

    private var trimmedText: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isTooLong: Bool { trimmedText.count > maxLength }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button("Cancel", role: .cancel) { dismiss() }
                    .disabled(isPosting)
                    .accessibilityIdentifier(AccessibilityID.Composer.cancelButton)
                Spacer()
                if isPosting {
                    ProgressView()
                } else {
                    Button("Post", action: submit)
                        .fontWeight(.semibold)
                        .disabled(trimmedText.isEmpty || isTooLong)
                        .accessibilityIdentifier(AccessibilityID.Composer.postButton)
                }
            }
            .overlay { Text(title).fontWeight(.semibold) }

            TextField("Everyone on YouTube can see this", text: $text, axis: .vertical)
                .lineLimit(2...6)
                .focused($isFocused)
                .disabled(isPosting)
                .accessibilityIdentifier(AccessibilityID.Composer.textField)

            if isTooLong {
                Text("\(trimmedText.count) of \(maxLength) characters")
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
            if let error { failure(error) }
            Spacer(minLength: 0)
        }
        .padding()
        .presentationDetents([.height(240), .medium])
        .interactiveDismissDisabled(isPosting || !trimmedText.isEmpty)
        .onAppear { isFocused = true }
    }

    @ViewBuilder private func failure(_ error: PublicPostError) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(error.message)
                .foregroundStyle(.red)
                .accessibilityIdentifier(AccessibilityID.Composer.errorMessage)
            if error != .offline, error != .accountChanged,
                let url = URL(string: "https://www.youtube.com/watch?v=\(videoId)")
            {
                Link("Open in YouTube", destination: url)
            }
        }
        .font(.footnote)
    }

    private func submit() {
        guard identity == .current else {
            error = .accountChanged
            return
        }
        isPosting = true
        error = nil
        Task {
            do {
                try await post(trimmedText)
                dismiss()
            } catch {
                self.error = PublicPostError(error)
            }
            isPosting = false
        }
    }
}

// MARK: - PublicPostError

extension PublicPostError {
    var message: String {
        switch self {
        case .signedOut:
            String(localized: "Sign in to post.", bundle: .module)
        case .accountChanged:
            String(
                localized: "Not posted: you switched accounts. Copy your text, close this and start again.",
                bundle: .module)
        case .offline:
            String(localized: "Not posted: there is no connection to YouTube.", bundle: .module)
        case .refused(let reason?, _):
            String(localized: "Not posted. YouTube says: \(reason)", bundle: .module)
        case .refused(nil, let status?):
            String(localized: "Not posted: YouTube refused it (error \(status)).", bundle: .module)
        case .refused(nil, nil):
            String(localized: "Not posted: YouTube refused it.", bundle: .module)
        case .unconfirmed(let detail):
            String(
                localized: "YouTube didn't confirm this (\(detail)). Check whether it was posted before you try again.",
                bundle: .module)
        }
    }
}

// MARK: - PublicPostButton

/// Looks like an empty text field and opens the composer.
struct PublicPostButton: View {
    let title: LocalizedStringKey
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color.secondary.opacity(0.15), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}
#endif
