import Foundation
import SmartTubeIOSCore
import os

private let remoteLog = Logger(subsystem: appSubsystem, category: "RemotePlayback")

// MARK: - RemoteWatchRecorder

/// Keeps the watch history of videos that only the phone knows about. The YouTube app on a TV keeps its own.
@MainActor
protocol RemoteWatchRecorder: AnyObject {
    /// Where the user left off.
    func savedPosition(of videoId: String) async -> TimeInterval
    /// Call whenever the screen reports that `video` plays. `load` tells two showings of it apart.
    func record(_ video: Video, load: Int, position: TimeInterval, duration: TimeInterval?)
    func recordSeek(to target: TimeInterval, from position: TimeInterval, duration: TimeInterval?)
    /// Saves how far the video got.
    func finish(position: TimeInterval, duration: TimeInterval?)
}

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
    /// The videos that the last loaded one replaced before the screen reported on it. Their reports may be late.
    private var replacedVideoIds: Set<String> = []
    private var loadDate = Date.distantPast
    /// How long reports about the replaced video are taken for late ones.
    private static let lateReportInterval: TimeInterval = 10
    private var loadCount = 0
    /// The load, by its number, that is on its way to the screen. The same video can be loaded twice.
    private var pendingLoad: Int?
    /// Waits for the video that was delivered last to start.
    private var startCheck: Task<Void, Never>?
    /// Finds the stream of the last loaded video and sends it.
    private var loadSend: Task<Void, Never>?
    /// Looks up where to resume a video before it is loaded.
    private var resumption: Task<Void, Never>?
    private var session: (any RemotePlaybackSession)?
    /// The last disconnect from each screen, by its name. Reconnecting to a screen waits for it, or
    /// the old session's stop would end the new one's video.
    private var teardowns: [String: Task<Void, Never>] = [:]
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
    private let recorder: (any RemoteWatchRecorder)?
    private let tvStore: PairedTVStore
    private let pairing: LoungePairing

    init(
        castSource: (any CastStreamSource)? = nil, recorder: (any RemoteWatchRecorder)? = nil,
        tvStore: PairedTVStore = PairedTVStore(),
        pairing: LoungePairing = LoungePairing()
    ) {
        self.castSource = castSource
        self.recorder = recorder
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

    /// Whether the video travels through this phone, rather than playing in the YouTube app on the screen.
    private var isDirect: Bool { youTubeAppConnection != nil }

    /// Whether `video` has started on the screen, as far as the screen tells.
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
        await teardowns[name]?.value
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
        teardowns[screen] = task
        lastSend = task
    }

    private func reset() {
        finishRecording()
        resumption?.cancel()
        attempt += 1
        preparation?.cancel()
        preparation = nil
        loadSend = nil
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
            if awaitsLoadedVideo, let id = new.videoId, replacedVideoIds.contains(id), id != video?.id,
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
            // A device that is done with a video may report the beginning as its position.
            if new.state == .idle { finishRecording(with: isSameVideo && new.position > 0 ? new : nil) }
            if let id = new.videoId, id != video?.id { video = nil }
            set(new)
            if isDirect, let video, new.state == .playing || new.state == .paused {
                recorder?.record(video, load: loadCount, position: new.position, duration: new.duration)
            }
        case .volume(let new):
            volume = new
        case .loadFailed(let id):
            handleLoadFailure(id)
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

    /// Plays `video` from where the user left off. The YouTube app on a screen starts it from the beginning.
    public func resume(_ video: Video) {
        resumption?.cancel()
        guard isDirect, let recorder else { return load(video) }
        resumption = Task {
            let position = await recorder.savedPosition(of: video.id)
            guard !Task.isCancelled else { return }
            load(video, position: position)
        }
    }

    public func load(_ video: Video, position: TimeInterval = 0) {
        resumption?.cancel()
        finishRecording()
        if !awaitsLoadedVideo { replacedVideoIds = [] }
        if let id = status?.videoId { replacedVideoIds.insert(id) }
        self.video = video
        startPosition = position
        failedVideo = nil
        message = nil
        awaitsLoadedVideo = true
        loadDate = Date()
        loadCount += 1
        pendingLoad = loadCount
        // The previous video's stream is no longer wanted, and finding it can take a while.
        // A TV's own YouTube app gets its commands at once, and may have this one already.
        if isDirect { loadSend?.cancel() }
        set(RemoteStatus(videoId: video.id, state: .buffering, position: position, duration: video.duration))
        send(.load(videoId: video.id, position: position, id: loadCount))
        loadSend = lastSend
    }

    /// Sends the video that failed to the YouTube app on the same screen.
    public func playFailedVideoInYouTubeApp() async {
        guard let failedVideo, let youTubeAppConnection else { return }
        let position = startPosition
        if await youTubeAppConnection() {
            load(failedVideo, position: position)
        } else if phase == .disconnected, message != nil {
            // It failed rather than being cancelled, so the user can try again.
            self.failedVideo = failedVideo
            self.youTubeAppConnection = youTubeAppConnection
            startPosition = position
        }
    }

    /// Loads a video and waits until it has started on the screen. Returns whether that worked.
    public func handOver(_ video: Video, position: TimeInterval) async -> Bool {
        load(video, position: position)
        await lastSend?.value
        await startCheck?.value
        return hasTakenOver && self.video?.id == video.id
    }

    private func finishLoad(_ load: Int, hasStarted: Bool) {
        guard load == pendingLoad else { return }
        pendingLoad = nil
        if !hasStarted { handleLoadFailure(load) }
    }

    private func handleLoadFailure(_ load: Int) {
        // The user may have loaded another video, or this one again, in the meantime.
        guard load == loadCount, video != nil else { return }
        // Playback can also fail halfway.
        startPosition = position()
        finishRecording()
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

    private func finishRecording(with end: RemoteStatus? = nil) {
        guard isDirect, video != nil else { return }
        recorder?.finish(position: end?.position ?? position(), duration: (end ?? status)?.duration)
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
        let old = self.position()
        new.position = max(0, min(position, new.duration ?? position))
        set(new)
        send(.seek(new.position))
        if isDirect { recorder?.recordSeek(to: new.position, from: old, duration: new.duration) }
    }

    public func skip(by seconds: TimeInterval) { seek(to: position() + seconds) }

    public func setVolume(_ new: Int) {
        volume = new
        send(.setVolume(new))
    }

    private func send(_ command: RemoteCommand) {
        guard let session else { return }
        let previous = lastSend
        lastSend = Task {
            // Cancelling the last command cancels all that are still waiting.
            await withTaskCancellationHandler {
                await previous?.value
            } onCancel: {
                previous?.cancel()
            }
            guard !Task.isCancelled else { return }
            let isDelivered = await session.send(command)
            guard case .load(_, _, let load) = command, self.session === session else { return }
            guard isDelivered else { return finishLoad(load, hasStarted: false) }
            // Not part of the queue: the user can pause or replace a video that is still starting.
            startCheck = Task { finishLoad(load, hasStarted: await session.waitForStart()) }
        }
    }

    /// Keeps commands in the order the user gave them. Also awaited by tests.
    @ObservationIgnored private(set) var lastSend: Task<Void, Never>?
}
