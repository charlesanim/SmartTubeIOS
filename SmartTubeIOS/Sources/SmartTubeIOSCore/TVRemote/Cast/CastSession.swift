import Foundation
import os

private let castLog = Logger(subsystem: appSubsystem, category: "Cast")

// MARK: - CastStream

/// A video as the TV should get it.
public struct CastStream: Sendable, Equatable {
    public let title: String
    public let artworkURL: URL?
    public let isLive: Bool
    /// The HLS master playlist at YouTube.
    public let playlistURL: URL
    /// YouTube expects the same one that asked for the playlist.
    public let userAgent: String

    public init(title: String, artworkURL: URL?, isLive: Bool, playlistURL: URL, userAgent: String) {
        self.title = title
        self.artworkURL = artworkURL
        self.isLive = isLive
        self.playlistURL = playlistURL
        self.userAgent = userAgent
    }
}

/// Finds the stream of a video.
public protocol CastStreamSource: Sendable {
    /// Ways to get a stream, best first. The next one is for when the stream turns out not to be playable.
    func streams(for videoId: String) -> [@Sendable () async throws -> CastStream]
}

/// Hands a stream on to the TV. YouTube's addresses only work from this phone.
public protocol CastMediaServer: Sendable {
    /// Returns the address of the stream for a device that reaches this phone at `host`.
    func serve(_ stream: CastStream, host: String) async throws -> URL
    /// The TV has nothing to play until the next stream is served.
    func rest() async
    func stop() async
}

// MARK: - CastSession

/// Plays videos without ads on a Cast device, in the plain media player that every device has.
/// The video travels through this phone, so playback ends when the app does.
public actor CastSession: RemotePlaybackSession {
    static let mediaPlayerAppID = "CC1AD845"
    static let launchTimeout: Duration = .seconds(15)
    /// How long the device may take to start a video. It fetches the first segments through this phone.
    static let loadTimeout: Duration = .seconds(30)
    static let heartbeatInterval: Duration = .seconds(5)
    /// The connection counts as lost after this many heartbeats without any message.
    static let maxMissedHeartbeats = 3

    nonisolated public let events: AsyncStream<RemoteEvent>
    private let continuation: AsyncStream<RemoteEvent>.Continuation

    private let channel: any CastChannel
    private let source: any CastStreamSource
    private let server: any CastMediaServer
    private let sleep: @Sendable (Duration) async throws -> Void

    private var app: CastReceiverStatus.App?
    private var launch: CheckedContinuation<Void, any Error>?
    private var requestID = 0
    private var videoId: String?
    private var loadID = 0
    private var startPosition: TimeInterval = 0
    /// The ways to get a stream of the current video that haven't been tried yet, best first.
    private var untriedStreams: ArraySlice<@Sendable () async throws -> CastStream> = []
    /// Finds the next stream after the device couldn't play one.
    private var retry: Task<Void, Never>?
    /// Identifies the loaded video on the device. Commands must carry it.
    private var mediaSessionID: Int?
    /// The LOAD that hasn't been answered yet. Until then, statuses may be about the previous video.
    private var pendingLoadID: Int?
    /// Whether the video hasn't begun to play yet. The device answers a LOAD before that.
    private var isStarting = false
    private var startTimer: Task<Void, Never>?
    private var startWaiters: [CheckedContinuation<Bool, Never>] = []
    /// What to do once the pending LOAD has been answered.
    private var waitingCommands: [[String: Any]] = []
    /// Unanswered LOADs that another video replaced. If one still starts, it is stopped.
    private var replacedLoadIDs: Set<Int> = []
    private var missedHeartbeats = 0
    private var isEnded = false
    private var endError: any Error = CastError.connectionLost
    private var tasks: [Task<Void, Never>] = []

    public init(channel: any CastChannel, source: any CastStreamSource, server: any CastMediaServer) {
        self.init(channel: channel, source: source, server: server, sleep: { try await Task.sleep(for: $0) })
    }

    init(
        channel: any CastChannel, source: any CastStreamSource, server: any CastMediaServer,
        sleep: @escaping @Sendable (Duration) async throws -> Void
    ) {
        self.channel = channel
        self.source = source
        self.server = server
        self.sleep = sleep
        (events, continuation) = AsyncStream.makeStream()
    }

    // MARK: - RemotePlaybackSession

    public func connect() async throws {
        let timeout = Task {
            do { try await sleep(Self.launchTimeout) } catch { return }
            await fail(CastError.timedOut)
        }
        defer { timeout.cancel() }

        let messages = try await channel.open()
        guard !isEnded else { throw CastError.timedOut }
        tasks.append(
            Task {
                for await message in messages { await self.handle(message) }
                await self.fail(CastError.connectionLost)
            })
        try await channel.send(CastMessage(CastMessage.Namespace.connection, ["type": "CONNECT"]))
        try await post(CastMessage.Namespace.receiver, ["type": "LAUNCH", "appId": Self.mediaPlayerAppID])
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            if isEnded {
                continuation.resume(throwing: endError)
            } else if app != nil {
                continuation.resume()
            } else {
                launch = continuation
            }
        }
        tasks.append(Task { await self.keepAlive() })
    }

    @discardableResult
    public func send(_ command: RemoteCommand) async -> Bool {
        guard !isEnded else { return false }
        do {
            switch command {
            case .load(let videoId, let position, let id): return await load(videoId, position: position, id: id)
            case .play: try await control(["type": "PLAY"])
            case .pause: try await control(["type": "PAUSE"])
            case .seek(let position): try await control(["type": "SEEK", "currentTime": position])
            case .setVolume(let volume):
                try await post(
                    CastMessage.Namespace.receiver,
                    ["type": "SET_VOLUME", "volume": ["level": Double(volume) / 100, "muted": false] as [String: Any]])
            case .stop:
                guard let app else { return true }
                try await post(CastMessage.Namespace.receiver, ["type": "STOP", "sessionId": app.sessionID])
            }
            return true
        } catch {
            castLog.error("command dropped: \(error.logDescription, privacy: .public)")
            return false
        }
    }

    public func waitForStart() async -> Bool {
        guard isStarting else { return mediaSessionID != nil && !isEnded }
        return await withCheckedContinuation { startWaiters.append($0) }
    }

    public func disconnect() async { await fail(CastError.connectionLost) }

    // MARK: - Commands

    private func load(_ videoId: String, position: TimeInterval, id: Int) async -> Bool {
        await stopCurrentVideo()
        self.videoId = videoId
        loadID = id
        startPosition = position
        untriedStreams = source.streams(for: videoId)[...]
        do {
            try await loadNextStream()
            return true
        } catch {
            castLog.error("load failed: \(error.logDescription, privacy: .public)")
            await reportLoadFailure()
            return false
        }
    }

    private func loadNextStream() async throws {
        guard let host = await channel.localHost() else { throw CastError.connectionLost }
        let (stream, url) = try await nextServedStream(host: host)
        try Task.checkCancellation()
        guard !isEnded, let app else { throw CastError.connectionLost }

        var metadata: [String: Any] = ["metadataType": 0, "title": stream.title]
        if let artwork = stream.artworkURL { metadata["images"] = [["url": artwork.absoluteString]] }
        var request: [String: Any] = [
            "type": "LOAD", "autoplay": true,
            "media": [
                "contentId": url.absoluteString, "contentType": "application/x-mpegURL",
                "streamType": stream.isLive ? "LIVE" : "BUFFERED", "metadata": metadata,
            ] as [String: Any],
        ]
        // Without a position, a live stream starts at the current moment.
        if !stream.isLive { request["currentTime"] = startPosition }
        pendingLoadID = requestID + 1
        retry = nil
        isStarting = true
        startTimer?.cancel()
        startTimer = Task { [loadID] in await failUnlessStarted(load: loadID) }
        try await post(CastMessage.Namespace.media, request, to: app.transportID)
    }

    /// The device may not get to a stream's segments even though its playlist was fine.
    private func handlePlaybackError() async {
        guard isStarting, !untriedStreams.isEmpty else { return await reportLoadFailure() }
        castLog.notice("the device can't play this stream, trying the next one")
        pendingLoadID = nil
        mediaSessionID = nil
        // Not part of handling messages, which must go on in the meantime.
        retry = Task {
            do {
                try await loadNextStream()
            } catch {
                // Cancelled when another video took over.
                guard !Task.isCancelled else { return }
                castLog.error("load failed: \(error.logDescription, privacy: .public)")
                await reportLoadFailure()
            }
        }
    }

    /// The next stream of the video that the server can hand on.
    private func nextServedStream(host: String) async throws -> (CastStream, URL) {
        var lastError: any Error = CastError.noPlayableStream
        while !isEnded {
            try Task.checkCancellation()
            guard let find = untriedStreams.popFirst() else { throw lastError }
            do {
                let stream = try await find()
                try Task.checkCancellation()
                return (stream, try await server.serve(stream, host: host))
            } catch {
                castLog.notice("stream not usable: \(error.logDescription, privacy: .public)")
                lastError = error
            }
        }
        throw CastError.connectionLost
    }

    /// Without an answer, or while the device buffers forever, the controls would wait forever.
    private func failUnlessStarted(load id: Int) async {
        do { try await sleep(Self.loadTimeout) } catch { return }
        guard !Task.isCancelled, isStarting, loadID == id else { return }
        castLog.error("load timed out")
        // Stopping the video would cancel this task along with the timer.
        startTimer = nil
        await stopCurrentVideo()
        // Another video may have been loaded in the meantime.
        guard loadID == id else { return }
        await reportLoadFailure()
    }

    private func endStart(isPlaying: Bool) {
        isStarting = false
        startTimer?.cancel()
        startWaiters.forEach { $0.resume(returning: isPlaying) }
        startWaiters = []
    }

    private func cancelRetry() {
        retry?.cancel()
        retry = nil
        untriedStreams = []
    }

    /// Finding the next stream takes a moment and can fail, and until it has loaded, the previous
    /// video would play on without anyone in control of it.
    private func stopCurrentVideo() async {
        if let pendingLoadID { replacedLoadIDs.insert(pendingLoadID) }
        pendingLoadID = nil
        cancelRetry()
        endStart(isPlaying: false)
        waitingCommands = []
        // Another video can load while this waits, and gets a session of its own.
        let old = mediaSessionID
        mediaSessionID = nil
        do {
            try await postMedia(["type": "STOP"], session: old)
        } catch {
            castLog.error("stop failed: \(error.logDescription, privacy: .public)")
        }
    }

    /// Sends a command about the current video, or keeps it until that video has loaded.
    private func control(_ payload: [String: Any]) async throws {
        if pendingLoadID != nil || retry != nil {
            waitingCommands.append(payload)
        } else {
            try await postMedia(payload, session: mediaSessionID)
        }
    }

    private func postMedia(_ payload: [String: Any], session: Int?) async throws {
        guard let app, let session else { return }
        try await post(
            CastMessage.Namespace.media, payload.merging(["mediaSessionId": session]) { $1 }, to: app.transportID
        )
    }

    private func post(
        _ namespace: String, _ payload: [String: Any], to destination: String = CastMessage.receiverID
    ) async throws {
        requestID += 1
        let message = CastMessage(to: destination, namespace, payload.merging(["requestId": requestID]) { $1 })
        try await channel.send(message)
    }

    /// Also asks for the position, which the device doesn't report by itself.
    private func keepAlive() async {
        while !isEnded {
            do {
                try await sleep(Self.heartbeatInterval)
                missedHeartbeats += 1
                guard missedHeartbeats <= Self.maxMissedHeartbeats else { throw CastError.timedOut }
                try await channel.send(CastMessage(CastMessage.Namespace.heartbeat, ["type": "PING"]))
                try await postMedia(["type": "GET_STATUS"], session: mediaSessionID)
            } catch {
                return await fail(error)
            }
        }
    }

    // MARK: - Messages

    private func handle(_ message: CastMessage) async {
        guard !isEnded else { return }
        missedHeartbeats = 0
        if let pong = message.pong {
            try? await channel.send(pong)
        } else if message.type == "LAUNCH_ERROR" {
            await fail(CastError.launchFailed)
        } else if message.type == "CLOSE", let app, message.source == app.transportID {
            await fail(CastError.connectionLost)
        } else if let status = CastReceiverStatus(message, appID: Self.mediaPlayerAppID) {
            await handle(status)
        } else if message.namespace == CastMessage.Namespace.media {
            await handleMedia(message)
        }
    }

    private func handle(_ status: CastReceiverStatus) async {
        if let volume = status.volume { continuation.yield(.volume(volume)) }
        if let new = status.app, new != app {
            app = new
            do {
                try await channel.send(
                    CastMessage(to: new.transportID, CastMessage.Namespace.connection, ["type": "CONNECT"]))
                launch?.resume()
                launch = nil
            } catch {
                await fail(error)
            }
        } else if app != nil, status.app == nil {
            // Someone started another app or stopped this one.
            await fail(CastError.connectionLost)
        }
    }

    private func handleMedia(_ message: CastMessage) async {
        let payload = message.payload
        let requestID = (payload["requestId"] as? NSNumber)?.intValue
        if ["LOAD_FAILED", "LOAD_CANCELLED", "INVALID_REQUEST"].contains(message.type) {
            // Loading another video cancels the one before. That isn't a failure.
            if let requestID { replacedLoadIDs.remove(requestID) }
            guard let pendingLoadID, requestID == pendingLoadID else { return }
            // A cancelled one means that someone else wants the device.
            if message.type == "LOAD_CANCELLED" { await reportLoadFailure() } else { await handlePlaybackError() }
            return
        }
        guard message.type == "MEDIA_STATUS",
            let status = (payload["status"] as? [[String: Any]])?.first,
            let id = (status["mediaSessionId"] as? NSNumber)?.intValue
        else { return }
        if let requestID, replacedLoadIDs.remove(requestID) != nil, let app {
            try? await post(CastMessage.Namespace.media, ["type": "STOP", "mediaSessionId": id], to: app.transportID)
            return
        }
        if let pendingLoadID, requestID == pendingLoadID {
            mediaSessionID = id
            self.pendingLoadID = nil
        }
        guard id == mediaSessionID else { return }

        let idleReason = status["idleReason"] as? String ?? ""
        let state: RemoteStatus.State
        switch status["playerState"] as? String {
        case "PLAYING": state = .playing
        case "PAUSED": state = .paused
        case "BUFFERING", "LOADING": state = .buffering
        default:
            if idleReason == "ERROR" { return await handlePlaybackError() }
            state = .idle
        }
        let hasEnded = state == .idle && !idleReason.isEmpty
        // Someone stopped it before it played.
        if hasEnded, isStarting, idleReason != "FINISHED" { return await reportLoadFailure() }
        if state == .playing || state == .paused || hasEnded { endStart(isPlaying: true) }
        let duration = ((status["media"] as? [String: Any])?["duration"] as? NSNumber)?.doubleValue
        continuation.yield(
            .status(
                RemoteStatus(
                    videoId: videoId, state: state,
                    position: (status["currentTime"] as? NSNumber)?.doubleValue ?? 0,
                    duration: duration.flatMap { $0 > 0 ? $0 : nil })))

        if hasEnded {
            mediaSessionID = nil
            waitingCommands = []
            continuation.yield(.nothingPlaying)
            return await server.rest()
        }
        let commands = waitingCommands
        waitingCommands = []
        for command in commands { try? await postMedia(command, session: id) }
    }

    private func reportLoadFailure() async {
        guard !isEnded else { return }
        pendingLoadID = nil
        mediaSessionID = nil
        cancelRetry()
        waitingCommands = []
        continuation.yield(.loadFailed(id: loadID))
        endStart(isPlaying: false)
        await server.rest()
    }

    // MARK: - End

    private func fail(_ error: any Error) async {
        guard !isEnded else { return }
        isEnded = true
        endError = error
        cancelRetry()
        endStart(isPlaying: false)
        launch?.resume(throwing: error)
        launch = nil
        continuation.yield(.disconnected)
        continuation.finish()
        await channel.close()
        await server.stop()
        tasks.forEach { $0.cancel() }
        tasks = []
    }
}
