#if os(iOS)
import SmartTubeIOSCore
import SwiftUI

// MARK: - TVHandoff

/// The video on the phone's player, ready to continue on a TV.
struct TVHandoff {
    /// Asked for when the TV is ready, since the phone may have moved on to the next video.
    let video: @MainActor () -> Video
    let position: @MainActor () -> TimeInterval
    /// Silences the phone at once; the player itself closes when the sheet is gone.
    let pausePhone: @MainActor () -> Void
}

// MARK: - TVRemoteView

/// Sheet to pick or link a TV and, once connected, control what it plays.
struct TVRemoteView: View {
    var handoff: TVHandoff?
    /// Called with the ID of the handoff's video when it is sent to the TV.
    var onHandOver: @MainActor (String) -> Void = { _ in }

    @Environment(PlayerStateStore.self) private var playerState
    @Environment(\.dismiss) private var dismiss
    /// Connecting or linking. Ends with the sheet, or it would take over the phone's video later.
    @State private var work: Task<Void, Never>?
    @State private var isLinking = false
    /// Belongs to the sheet: the rows of a form come and go while it is open.
    @State private var browser = CastBrowser()

    private var remote: RemotePlaybackController { playerState.remote }

    var body: some View {
        NavigationStack {
            Form {
                if let message = remote.message {
                    Label(message, systemImage: AppSymbol.warning)
                        .accessibilityIdentifier(AccessibilityID.TVRemote.message)
                }
                if remote.failedVideo != nil {
                    Button("Play in the TV's YouTube App (shows ads)") {
                        Task { await remote.playFailedVideoInYouTubeApp() }
                    }
                    .accessibilityIdentifier(AccessibilityID.TVRemote.fallbackButton)
                }
                switch remote.phase {
                case .disconnected:
                    CastPickerSection(
                        browser: browser, isLinking: isLinking,
                        onPick: { device in connect { await remote.connect(to: device) } },
                        onPickYouTubeApp: { device in connect { await remote.connectToYouTubeApp(on: device) } })
                    TVPickerSections(
                        isLinking: isLinking, onLink: link,
                        onPick: { tv in connect { await remote.connect(to: tv) } })
                case .connecting(let name):
                    HStack {
                        Text("Connecting to \(name)…")
                        Spacer()
                        ProgressView()
                    }
                    Button("Cancel", role: .cancel) { remote.disconnect() }
                case .connected(let name):
                    if let handoff, case let video = handoff.video(), !video.isShort, remote.video?.id != video.id {
                        Button("Play “\(video.title)” on \(name)") { work = Task { await send(handoff) } }
                            .accessibilityIdentifier(AccessibilityID.TVRemote.handOffButton)
                    }
                    TVControlsSections(remote: remote, screenName: name)
                }
            }
            .navigationTitle(remote.isConnected ? remote.screenName ?? "" : "Play on TV")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier(AccessibilityID.TVRemote.doneButton)
                }
            }
        }
        .onChange(of: remote.phase == .disconnected, initial: true) { _, isPicking in
            if isPicking { browser.start() } else { browser.stop() }
        }
        .onDisappear {
            browser.stop()
            if case .connecting = remote.phase { remote.disconnect() }
            work?.cancel()
        }
    }

    private func connect(_ attempt: @escaping @MainActor () async -> Bool) {
        work = Task { await connectAndSend(attempt) }
    }

    private func link(code: String) {
        isLinking = true
        remote.message = nil
        work = Task {
            let tv = await remote.pair(code: code)
            isLinking = false
            guard let tv, !Task.isCancelled else { return }
            await connectAndSend { await remote.connect(to: tv) }
        }
    }

    private func connectAndSend(_ attempt: @MainActor () async -> Bool) async {
        guard await attempt(), !Task.isCancelled, let handoff else { return }
        await send(handoff)
    }

    /// If the TV doesn't get the video, the sheet stays open and the phone's player stays paused behind it.
    private func send(_ handoff: TVHandoff) async {
        let (video, position) = (handoff.video(), handoff.position())
        // The phone may have moved on to a Short in the meantime, and those stay there.
        guard !video.isShort else { return }
        handoff.pausePhone()
        onHandOver(video.id)
        if await remote.handOver(video, position: position) { dismiss() }
    }
}

// MARK: - CastPickerSection

/// The Chromecasts and TVs with Google Cast on this Wi-Fi.
private struct CastPickerSection: View {
    let browser: CastBrowser
    let isLinking: Bool
    let onPick: (CastDevice) -> Void
    let onPickYouTubeApp: (CastDevice) -> Void

    var body: some View {
        Section {
            ForEach(browser.devices) { device in
                HStack {
                    Button {
                        onPick(device)
                    } label: {
                        Label(device.name, systemImage: AppSymbol.tvMediabox)
                    }
                    .accessibilityIdentifier(AccessibilityID.TVRemote.cast(named: device.name))
                    Spacer()
                    Menu {
                        Button("Play Without Ads") { onPick(device) }
                        Button("Play in the TV's YouTube App (shows ads)") { onPickYouTubeApp(device) }
                    } label: {
                        Image(systemName: AppSymbol.moreCircle)
                    }
                    .accessibilityLabel("Options for \(device.name)")
                }
                // Without a style of their own, all buttons in a form row fire together.
                .buttonStyle(.borderless)
                .disabled(isLinking)
            }
            if browser.isDenied {
                Text(
                    "Allow SmartTube to use the local network in iPhone Settings → Privacy & Security → Local Network."
                )
            } else if browser.devices.isEmpty {
                HStack {
                    Text("Looking for Chromecasts…").foregroundStyle(.secondary)
                    Spacer()
                    ProgressView()
                }
            }
        } header: {
            Text("On this Wi-Fi")
        } footer: {
            Text(
                "Videos play without ads and travel through this phone, so keep it on this Wi-Fi and don't close the app."
            )
        }
    }
}

// MARK: - TVPickerSections

/// The linked TVs, and the form to link another one with the code it shows.
private struct TVPickerSections: View {
    let isLinking: Bool
    let onLink: (String) -> Void
    let onPick: (PairedTV) -> Void

    @Environment(PlayerStateStore.self) private var playerState
    @State private var code = ""

    var body: some View {
        let remote = playerState.remote
        if !remote.pairedTVs.isEmpty {
            Section("Your TVs") {
                ForEach(remote.pairedTVs) { tv in
                    Button {
                        onPick(tv)
                    } label: {
                        Label(tv.name, systemImage: AppSymbol.tv)
                    }
                    .disabled(isLinking)
                    .accessibilityIdentifier(AccessibilityID.TVRemote.tv(named: tv.name))
                }
                .onDelete { offsets in
                    offsets.map { remote.pairedTVs[$0] }.forEach(remote.forget)
                }
            }
        }
        Section {
            TextField("TV code", text: $code)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .accessibilityIdentifier(AccessibilityID.TVRemote.codeField)
            Button {
                onLink(code)
            } label: {
                HStack {
                    Text("Link TV")
                    if isLinking {
                        Spacer()
                        ProgressView()
                    }
                }
            }
            .disabled(isLinking || !code.contains(where: \.isNumber))
            .accessibilityIdentifier(AccessibilityID.TVRemote.linkButton)
        } header: {
            Text("Link a TV")
        } footer: {
            Text(
                "On the TV, open YouTube, then Settings → Link with TV code. In SmartTube it's Settings → Remote control. "
                    + "The YouTube app on the TV shows its usual ads; SmartTube doesn't."
            )
        }
    }
}

// MARK: - TVControlsSections

private struct TVControlsSections: View {
    let remote: RemotePlaybackController
    let screenName: String

    /// Where the user is dragging a slider to; nil when they aren't.
    @State private var draggedPosition: Double?
    @State private var draggedVolume: Double?

    private static let skipInterval: TimeInterval = 10

    var body: some View {
        Section {
            if remote.status?.videoId != nil {
                if let video = remote.video {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(video.title).font(.headline).lineLimit(2)
                        Text(video.channelTitle).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                TimelineView(.periodic(from: .now, by: 1)) { timeline in
                    scrubber(position: draggedPosition ?? remote.position(at: timeline.date))
                }
                transportButtons
            } else {
                Text("Tap any video to play it on \(screenName).")
                    .foregroundStyle(.secondary)
            }
        }
        if let volume = remote.volume {
            Section("Volume") {
                Slider(
                    value: Binding(get: { draggedVolume ?? Double(volume) }, set: { draggedVolume = $0 }), in: 0...100,
                    onEditingChanged: { isEditing in
                        guard !isEditing, let new = draggedVolume else { return }
                        remote.setVolume(Int(new))
                        draggedVolume = nil
                    }
                )
                .accessibilityLabel("Volume")
                .accessibilityIdentifier(AccessibilityID.TVRemote.volumeSlider)
            }
        }
        Section {
            Button("Stop and Disconnect", role: .destructive) { remote.disconnect() }
                .accessibilityIdentifier(AccessibilityID.TVRemote.disconnectButton)
        }
    }

    @ViewBuilder private func scrubber(position: Double) -> some View {
        if let duration = remote.status?.duration, duration > 0 {
            VStack(spacing: 2) {
                Slider(
                    value: Binding(get: { min(position, duration) }, set: { draggedPosition = $0 }), in: 0...duration,
                    onEditingChanged: { isEditing in
                        guard !isEditing, let new = draggedPosition else { return }
                        remote.seek(to: new)
                        draggedPosition = nil
                    }
                )
                .accessibilityLabel("Position")
                .accessibilityValue(formatDuration(position))
                .accessibilityIdentifier(AccessibilityID.TVRemote.positionSlider)
                HStack {
                    Text(formatDuration(position))
                    Spacer()
                    Text(formatDuration(duration))
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            }
        }
    }

    private var transportButtons: some View {
        HStack {
            Spacer()
            Button {
                remote.skip(by: -Self.skipInterval)
            } label: {
                Image(systemName: AppSymbol.skipBack10)
            }
            .accessibilityLabel("Back 10 seconds")
            Spacer()
            TVPlayPauseButton(remote: remote)
                .font(.largeTitle)
            Spacer()
            Button {
                remote.skip(by: Self.skipInterval)
            } label: {
                Image(systemName: AppSymbol.skipForward10)
            }
            .accessibilityLabel("Forward 10 seconds")
            Spacer()
        }
        .font(.title)
        // Without a style of their own, all buttons in a form row fire together.
        .buttonStyle(.borderless)
    }
}

// MARK: - TVPlayPauseButton

private struct TVPlayPauseButton: View {
    let remote: RemotePlaybackController

    var body: some View {
        Button {
            remote.togglePlayback()
        } label: {
            Image(systemName: remote.isPlaying ? AppSymbol.pause : AppSymbol.play)
        }
        .accessibilityLabel(remote.isPlaying ? "Pause" : "Play")
        .accessibilityIdentifier(AccessibilityID.TVRemote.playPauseButton)
    }
}

// MARK: - TVMiniBar

/// Sits where the mini-player does while a TV is connected. Opens the full controls.
struct TVMiniBar: View {
    let remote: RemotePlaybackController

    @State private var showControls = false

    var body: some View {
        HStack(spacing: 8) {
            Button {
                showControls = true
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: AppSymbol.tv)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(remote.message ?? remote.video?.title ?? "Connected")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.primary)
                        Text(remote.screenName ?? "")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .accessibilityIdentifier(AccessibilityID.TVRemote.miniBarButton)
            if remote.status?.videoId != nil {
                TVPlayPauseButton(remote: remote)
                    .font(.system(size: 18))
                    .padding(12)
            }
        }
        .buttonStyle(.plain)
        .padding(.leading, 16)
        .padding(.trailing, 4)
        .frame(height: 62)
        .background(.regularMaterial)
        .overlay(alignment: .top) { Divider() }
        .sheet(isPresented: $showControls) { TVRemoteView() }
    }
}

// MARK: - TVSettingsSection

struct TVSettingsSection: View {
    @State private var showTVs = false

    var body: some View {
        Section {
            Button("Play on TV") { showTVs = true }
                .accessibilityIdentifier(AccessibilityID.Settings.playOnTVButton)
                .sheet(isPresented: $showTVs) { TVRemoteView() }
        } footer: {
            Text("Play videos on a Chromecast, or on a TV linked with its code, and use this app as the remote.")
        }
    }
}

// MARK: - Presenting from a player

extension View {
    /// Presents the TV sheet over a player. Once the TV has taken over, `closePlayer` runs, but only
    /// after the sheet is gone: UIKit would otherwise dismiss the sheet instead of the player.
    func playOnTVSheet(
        isPresented: Binding<Bool>, remote: RemotePlaybackController, handoff: TVHandoff,
        closePlayer: @escaping @MainActor () -> Void
    ) -> some View {
        modifier(
            PlayOnTVSheet(isPresented: isPresented, remote: remote, handoff: handoff, closePlayer: closePlayer))
    }
}

private struct PlayOnTVSheet: ViewModifier {
    @Binding var isPresented: Bool
    let remote: RemotePlaybackController
    let handoff: TVHandoff
    let closePlayer: @MainActor () -> Void

    /// Unlike `isPresented`, stays false until the sheet has finished closing.
    @State private var isSheetGone = true

    /// The video that this player's sheet has sent to the TV. The TV may also play the phone's video
    /// without that, for example when the user picks it on the phone again.
    @State private var sentVideoId: String?

    private var hasTakenOver: Bool {
        guard let sentVideoId, handoff.video().id == sentVideoId else { return false }
        return remote.hasTakenOver && remote.video?.id == sentVideoId
    }

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $isPresented) {
                isSheetGone = true
            } content: {
                TVRemoteView(handoff: handoff) { sentVideoId = $0 }
            }
            // The user moved on, and coming back to that video isn't another handover.
            .onChange(of: handoff.video().id) { _, id in
                if id != sentVideoId { sentVideoId = nil }
            }
            .onChange(of: isPresented) { _, isPresented in
                if isPresented { isSheetGone = false }
            }
            // The user can close the sheet while the video is still on its way to the TV.
            .onChange(of: isSheetGone && hasTakenOver) { _, isDone in
                if isDone { closePlayer() }
            }
    }
}
#endif
