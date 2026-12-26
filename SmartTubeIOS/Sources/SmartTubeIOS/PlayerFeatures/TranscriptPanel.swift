#if !os(tvOS)
import SmartTubeIOSCore
import SwiftUI

// MARK: - TranscriptPanel

/// What is said in the video, line by line. It follows playback, can be searched, and tapping a
/// line jumps there.
struct TranscriptPanel: View {
    let vm: PlaybackViewModel
    let videoId: String
    let onClose: () -> Void

    @State private var query = ""
    /// Off once the viewer scrolls away from the line being spoken.
    @State private var isFollowing = true

    var body: some View {
        VStack(spacing: 0) {
            header
            searchField
            Divider()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(.regularMaterial)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityID.Transcript.panel)
        // Also when autoplay moves on to another video, whose tracks arrive later.
        .task(id: ContentKey(videoId: videoId, trackIds: vm.availableCaptions.map(\.id))) {
            guard vm.transcript.state == .idle else { return }
            if let track = vm.availableCaptions.preferredForTranscript(selected: vm.selectedCaption) {
                vm.transcript.load(track)
            }
        }
        .onChange(of: videoId) {
            query = ""
            isFollowing = true
        }
    }

    private struct ContentKey: Hashable {
        let videoId: String
        let trackIds: [String]
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 12) {
            Text("Transcript", bundle: .module)
                .fontWeight(.semibold)
            Spacer()
            if vm.availableCaptions.count > 1 { languageMenu }
            Button(action: onClose) {
                Image(systemName: AppSymbol.xmark)
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Close", bundle: .module))
            .accessibilityIdentifier(AccessibilityID.Transcript.closeButton)
        }
        .padding(.leading, 16)
    }

    private var languageMenu: some View {
        Menu {
            ForEach(vm.availableCaptions) { track in
                Button {
                    vm.transcript.load(track)
                } label: {
                    if track.id == vm.transcript.track?.id {
                        Label(track.name, systemImage: AppSymbol.checkmark)
                    } else {
                        Text(track.name)
                    }
                }
            }
        } label: {
            Text(vm.transcript.track?.name ?? "")
                .font(.footnote)
                .lineLimit(1)
        }
        .accessibilityIdentifier(AccessibilityID.Transcript.languageMenu)
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: AppSymbol.search)
                .foregroundStyle(.secondary)
            TextField(text: $query) { Text("Search transcript", bundle: .module) }
                .autocorrectionDisabled()
                .submitLabel(.search)
                .accessibilityIdentifier(AccessibilityID.Transcript.searchField)
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: AppSymbol.xmarkCircle)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Clear", bundle: .module))
            }
        }
        .font(.callout)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
    }

    // MARK: - Lines

    @ViewBuilder private var content: some View {
        switch vm.transcript.state {
        case .loaded(let transcript):
            let lines = transcript.lines(matching: query)
            if lines.isEmpty {
                message(transcript.lines.isEmpty ? "This video has no transcript." : "No results")
            } else {
                // Without the time while searching, so that playback doesn't repeat the search.
                lineList(lines, spokenLine: query.isEmpty ? transcript.line(at: vm.currentTime)?.id : nil)
            }
        case .failed:
            VStack(spacing: 12) {
                message("Couldn't load the transcript.")
                Button {
                    if let track = vm.transcript.track { vm.transcript.load(track) }
                } label: {
                    Text("Try Again", bundle: .module)
                }
            }
        case .loading:
            ProgressView()
        case .idle:
            if vm.isLoading { ProgressView() } else { message("This video has no transcript.") }
        }
    }

    private func message(_ text: LocalizedStringKey) -> some View {
        Text(text, bundle: .module)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .padding()
    }

    private func lineList(_ lines: [Transcript.Line], spokenLine: Int?) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(lines) { line in
                        TranscriptLineRow(line: line, query: query, isSpoken: line.id == spokenLine) {
                            isFollowing = true
                            vm.seek(to: line.startTime)
                        }
                    }
                }
                .padding(.vertical, 8)
            }
            .simultaneousGesture(DragGesture().onChanged { _ in isFollowing = false })
            .overlay(alignment: .bottom) {
                if !isFollowing, query.isEmpty { followButton }
            }
            .onAppear { follow(spokenLine, with: proxy, animated: false) }
            .onChange(of: spokenLine) { follow(spokenLine, with: proxy) }
            .onChange(of: isFollowing) { follow(spokenLine, with: proxy) }
            .onChange(of: query.isEmpty) { follow(spokenLine, with: proxy, animated: false) }
        }
    }

    /// Search results stay where they are.
    private func follow(_ line: Int?, with proxy: ScrollViewProxy, animated: Bool = true) {
        guard isFollowing, query.isEmpty, let line else { return }
        withAnimation(animated ? .easeInOut(duration: 0.25) : nil) { proxy.scrollTo(line, anchor: .center) }
    }

    private var followButton: some View {
        Button {
            isFollowing = true
        } label: {
            Text("Sync to video", bundle: .module)
                .font(.footnote.weight(.semibold))
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.thickMaterial, in: Capsule())
        }
        .buttonStyle(.plain)
        .padding(.bottom, 12)
        .accessibilityIdentifier(AccessibilityID.Transcript.followButton)
    }
}

// MARK: - TranscriptLineRow

private struct TranscriptLineRow: View {
    let line: Transcript.Line
    let query: String
    let isSpoken: Bool
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(formatDuration(line.startTime))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 44, alignment: .trailing)
                Text(highlightedText)
                    .font(.callout)
                    .fontWeight(isSpoken ? .semibold : .regular)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.primary.opacity(isSpoken ? 0.1 : 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSpoken ? .isSelected : [])
        .accessibilityIdentifier(AccessibilityID.Transcript.line)
    }

    private var highlightedText: AttributedString {
        var text = AttributedString(line.text)
        let query = query.trimmingCharacters(in: .whitespaces)
        if !query.isEmpty, let match = text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) {
            text[match].backgroundColor = .yellow.opacity(0.4)
        }
        return text
    }
}
#endif
