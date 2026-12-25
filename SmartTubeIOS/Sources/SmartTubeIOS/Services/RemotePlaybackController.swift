import Foundation
import SmartTubeIOSCore
import os

private let remoteLog = Logger(subsystem: appSubsystem, category: "RemotePlayback")

// MARK: - RemotePlaybackController

/// The app's single connection to another screen: what it plays, and the controls for it.
/// While connected, PlayerRouter sends videos here instead of opening a player on the phone.
@MainActor
@Observable
public final class RemotePlaybackController {

    public enum Phase: Equatable, Sendable {
        case disconnected
        case connecting(to: String)
        case connected(to: String)
    }

    public private(set) var phase: Phase = .disconnected
    /// The video sent from this phone; nil once the screen has moved on to another one.
    public private(set) var video: Video?
    public private(set) var status: RemoteStatus?
    public private(set) var volume: Int?
    /// Why the last connection attempt failed or the connection ended, in words for the user.
    public var message: String?

    /// The video that the screen couldn't play. `playFailedVideoInYouTubeApp` may still manage to.
    public private(set) var failedVideo: Video?

    public private(set) var pairedTVs: [PairedTV]

    /// When `status` arrived. The screen only reports changes, so the position in between is derived.
    private var statusDate = Date.distantPast
    /// Whether the screen has yet to report on the video that was loaded last.
    private var awaitsLoadedVideo = false
    /// What the screen was playing when the last video was loaded. Its reports may be late.
    private var replacedVideoId: String?
    private var loadDate = Date.distantPast
    /// How long reports about the replaced video are taken for late ones.
    private static let lateReportInterval: TimeInterval = 10
    private var loadCount = 0
    /// The load, by its number, that is on its way to the screen. The same video can be loaded twice.
    private var pendingLoad: Int?
    private var session: (any RemotePlaybackSession)?
    /// The last disconnect, and from which screen. Reconnecting to that one waits for it, or the
    /// old session's stop would end the new one's video.
    private var teardown: (screen: String, task: Task<Void, Never>)?
    private var eventTask: Task<Void, Never>?
    /// Goes up when an attempt to connect starts or a connection ends, which makes older attempts void.
    private var attempt = 0
    /// Prepares the session of the current attempt, which can take a while.
    private var preparation: Task<any RemotePlaybackSession, any Error>?
    /// Where the last loaded video started, or how far it got if it failed.
    private var startPosition: TimeInterval = 0
    /// Connects to the YouTube app on the same screen, where there is that choice.
    private var youTubeAppConnection: (@MainActor () async -> Bool)?

    /// Finds the streams for direct casting.
    let castSource: (any CastStreamSource)?
    private let tvStore: PairedTVStore
    private let pairing: LoungePairing

    public init(
        castSource: (any CastStreamSource)? = nil, tvStore: PairedTVStore = PairedTVStore(),
        pairing: LoungePairing = LoungePairing()
    ) {
        self.castSource = castSource
        self.tvStore = tvStore
        self.pairing = pairing
        pairedTVs = tvStore.load()
    }

    public var isConnected: Bool {
        if case .connected = phase { true } else { false }
    }

    /// The connected or connecting screen's name.
    public var screenName: String? {
        switch phase {
        case .disconnected: nil
        case .connecting(let name), .connected(let name): name
        }
    }

    /// Whether the screen has received `video` and is starting or playing it.
    public var hasTakenOver: Bool { video != nil && pendingLoad == nil }

    public var isPlaying: Bool { status?.state == .playing || status?.state == .buffering }

    public func position(at date: Date = Date()) -> TimeInterval {
        guard let status else { return 0 }
        guard status.state == .playing else { return status.position }
        let position = status.position + max(0, date.timeIntervalSince(statusDate))
        return min(position, status.duration ?? position)
    }

    // MARK: - Linked TVs

    /// Links the TV that shows `code`. Returns it, or nil after setting `message`.
    public func pair(code: String) async -> PairedTV? {
        do {
            let tv = try await pairing.pair(code: code)
            pairedTVs.removeAll { $0.id == tv.id }
            pairedTVs.append(tv)
            tvStore.save(pairedTVs)
            return tv
        } catch LoungeError.notPaired {
            message = "The TV didn't accept this code. Check it, or get a new one on the TV."
        } catch {
            guard !Task.isCancelled else { return nil }
            remoteLog.error("pairing failed: \(error.logDescription, privacy: .public)")
            message = "Couldn't link the TV. Check your internet connection."
        }
        return nil
    }

    public func forget(_ tv: PairedTV) {
        pairedTVs.removeAll { $0.id == tv.id }
        tvStore.save(pairedTVs)
    }

    /// Connects to a linked TV. Returns whether it worked.
    public func connect(to tv: PairedTV) async -> Bool {
        let device = loungeDevice
        return await connect(to: tv.name) { LoungeSession(tv: tv, device: device) }
    }

    /// How this phone introduces itself to TVs.
    var loungeDevice: LoungeDevice { LoungeDevice(id: tvStore.deviceId(), name: "SmartTube") }

    // MARK: - Connection

    /// Replaces the current connection with the one from `makeSession`. Returns whether it worked.
    func connect(
        to name: String, youTubeApp: (@MainActor () async -> Bool)? = nil,
        makeSession: @escaping @Sendable () async throws -> any RemotePlaybackSession
    ) async -> Bool {
        let previous = session
        reset()
        message = nil
        phase = .connecting(to: name)
        youTubeAppConnection = youTubeApp
        let current = attempt
        await previous?.disconnect()
        if let teardown, teardown.screen == name { await teardown.task.value }
        guard attempt == current else { return false }
        var new: (any RemotePlaybackSession)?
        do {
            let preparation = Task { try await makeSession() }
            self.preparation = preparation
            let session = try await preparation.value
            new = session
            // The user may have cancelled or picked another screen in the meantime.
            guard attempt == current else { return false }
            self.session = session
            eventTask = Task { [weak self] in
                for await event in session.events {
                    // An event can still arrive after `reset`, and isn't about the next connection.
                    guard !Task.isCancelled else { return }
                    self?.handle(event)
                }
            }
            try await session.connect()
        } catch {
            remoteLog.error("connect failed: \(error.logDescription, privacy: .public)")
            // Comes before the disconnect, whose event would replace the message.
            if attempt == current {
                reset()
                message =
                    error as? LoungeError == .notPaired
                    ? "\(name) is no longer linked. Link it again with a new code." : "Couldn't connect to \(name)."
            }
            await new?.disconnect()
            return false
        }
        guard attempt == current else {
            await new?.disconnect()
            return false
        }
        phase = .connected(to: name)
        return true
    }

    /// Stops the video on the screen, then disconnects.
    public func disconnect() {
        let (session, screen, previous) = (session, screenName, lastSend)
        reset()
        message = nil
        guard let session, let screen else { return }
        // A video that is still on its way is no longer wanted.
        previous?.cancel()
        // Stop goes last, or that video could start after it.
        let task = Task {
            await previous?.value
            await session.send(.stop)
            await session.disconnect()
        }
        teardown = (screen, task)
        lastSend = task
    }

    private func reset() {
        attempt += 1
        preparation?.cancel()
        preparation = nil
        // Commands for the next screen don't wait for what the previous one was still doing.
        lastSend = nil
        youTubeAppConnection = nil
        failedVideo = nil
        awaitsLoadedVideo = false
        pendingLoad = nil
        eventTask?.cancel()
        eventTask = nil
        session = nil
        phase = .disconnected
        video = nil
        status = nil
        volume = nil
    }

    private func handle(_ event: RemoteEvent) {
        switch event {
        case .status(var new):
            if awaitsLoadedVideo, let id = new.videoId, id == replacedVideoId, id != video?.id,
                Date().timeIntervalSince(loadDate) < Self.lateReportInterval
            {
                return
            }
            if new.videoId != nil { awaitsLoadedVideo = false }
            // Some updates leave the video or the duration out.
            let isSameVideo = new.videoId == nil || new.videoId == status?.videoId
            if isSameVideo {
                new.videoId = status?.videoId
                new.duration = new.duration ?? status?.duration
            }
            if let id = new.videoId, id != video?.id { video = nil }
            set(new)
        case .volume(let new):
            volume = new
        case .loadFailed(let videoId):
            handleLoadFailure(videoId)
        case .nothingPlaying:
            // Also sent for the previous video while the one just loaded is on its way.
            guard !awaitsLoadedVideo else { return }
            video = nil
            status = nil
        case .disconnected:
            switch phase {
            case .disconnected: return
            case .connecting(let name):
                reset()
                message = "Couldn't connect to \(name)."
            case .connected(let name):
                reset()
                message = "Disconnected from \(name)."
            }
        }
    }

    private func set(_ new: RemoteStatus) {
        status = new
        statusDate = Date()
    }

    // MARK: - Controls
    //
    // Each one updates the state right away; the screen confirms or corrects it later.

    public func load(_ video: Video, position: TimeInterval = 0) {
        if !awaitsLoadedVideo { replacedVideoId = status?.videoId }
        self.video = video
        startPosition = position
        failedVideo = nil
        message = nil
        awaitsLoadedVideo = true
        loadDate = Date()
        loadCount += 1
        pendingLoad = loadCount
        set(RemoteStatus(videoId: video.id, state: .buffering, position: position, duration: video.duration))
        send(.load(videoId: video.id, position: position))
    }

    /// Sends the video that failed to the YouTube app on the same screen.
    public func playFailedVideoInYouTubeApp() async {
        guard let failedVideo, let youTubeAppConnection else { return }
        let position = startPosition
        if await youTubeAppConnection() { load(failedVideo, position: position) }
    }

    /// Loads a video and waits until the screen has received it. Returns whether that worked.
    public func handOver(_ video: Video, position: TimeInterval) async -> Bool {
        load(video, position: position)
        await lastSend?.value
        return hasTakenOver && self.video?.id == video.id
    }

    private func finishLoad(_ load: Int, of videoId: String, isDelivered: Bool) {
        guard load == pendingLoad else { return }
        pendingLoad = nil
        if !isDelivered { handleLoadFailure(videoId) }
    }

    private func handleLoadFailure(_ videoId: String) {
        // The user may have picked another video in the meantime.
        guard videoId == video?.id else { return }
        // Playback can also fail halfway.
        startPosition = position()
        awaitsLoadedVideo = false
        pendingLoad = nil
        let (title, screen) = (video?.title ?? "", screenName ?? "")
        if youTubeAppConnection == nil {
            message = "Couldn't send “\(title)” to \(screen)."
        } else {
            message = "Can't play “\(title)” without ads on \(screen)."
            failedVideo = video
        }
        video = nil
        status = nil
    }

    public func togglePlayback() {
        guard var new = status else { return }
        new.position = position()
        new.state = isPlaying ? .paused : .playing
        send(isPlaying ? .pause : .play)
        set(new)
    }

    public func seek(to position: TimeInterval) {
        guard var new = status else { return }
        new.position = max(0, min(position, new.duration ?? position))
        set(new)
        send(.seek(new.position))
    }

    public func skip(by seconds: TimeInterval) { seek(to: position() + seconds) }

    public func setVolume(_ new: Int) {
        volume = new
        send(.setVolume(new))
    }

    private func send(_ command: RemoteCommand) {
        guard let session else { return }
        let previous = lastSend
        let load = loadCount
        lastSend = Task {
            // Cancelling the last command cancels all that are still waiting.
            await withTaskCancellationHandler {
                await previous?.value
            } onCancel: {
                previous?.cancel()
            }
            guard !Task.isCancelled else { return }
            let isDelivered = await session.send(command)
            if case .load(let videoId, _) = command, self.session === session {
                finishLoad(load, of: videoId, isDelivered: isDelivered)
            }
        }
    }

    /// Keeps commands in the order the user gave them. Also awaited by tests.
    @ObservationIgnored private(set) var lastSend: Task<Void, Never>?
}
