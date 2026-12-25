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
    func stream(for videoId: String) async throws -> CastStream
}

/// Hands a stream on to the TV. YouTube's addresses only work from this phone.
public protocol CastMediaServer: Sendable {
    /// Returns the address of the stream for a device that reaches this phone at `host`.
    func serve(_ stream: CastStream, host: String) async throws -> URL
    func stop() async
}

// MARK: - CastSession

/// Plays videos without ads on a Cast device, in the plain media player that every device has.
/// The video travels through this phone, so playback ends when the app does.
public actor CastSession: RemotePlaybackSession {
    static let mediaPlayerAppID = "CC1AD845"
    static let launchTimeout: Duration = .seconds(15)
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
    /// Identifies the loaded video on the device. Commands must carry it.
    private var mediaSessionID: Int?
    /// The LOAD that hasn't been answered yet. Until then, statuses may be about the previous video.
    private var pendingLoadID: Int?
    private var missedHeartbeats = 0
    private var isEnded = false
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
                continuation.resume(throwing: CastError.connectionLost)
            } else if app != nil {
                continuation.resume()
            } else {
                launch = continuation
            }
        }
        tasks.append(Task { await self.keepAlive() })
    }

    public func send(_ command: RemoteCommand) async {
        guard !isEnded else { return }
        do {
            switch command {
            case .load(let videoId, let position): await load(videoId, position: position)
            case .play: try await postMedia(["type": "PLAY"])
            case .pause: try await postMedia(["type": "PAUSE"])
            case .seek(let position): try await postMedia(["type": "SEEK", "currentTime": position])
            case .setVolume(let volume):
                try await post(
                    CastMessage.Namespace.receiver, ["type": "SET_VOLUME", "volume": ["level": Double(volume) / 100]])
            case .stop:
                guard let app else { return }
                try await post(CastMessage.Namespace.receiver, ["type": "STOP", "sessionId": app.sessionID])
            }
        } catch {
            castLog.error("command dropped: \(String(describing: error), privacy: .public)")
        }
    }

    public func disconnect() async { await fail(CastError.connectionLost) }

    // MARK: - Commands

    private func load(_ videoId: String, position: TimeInterval) async {
        self.videoId = videoId
        mediaSessionID = nil
        do {
            let stream = try await source.stream(for: videoId)
            guard !isEnded, let app, let host = await channel.localHost() else { throw CastError.connectionLost }
            let url = try await server.serve(stream, host: host)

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
            if !stream.isLive { request["currentTime"] = position }
            pendingLoadID = requestID + 1
            try await post(CastMessage.Namespace.media, request, to: app.transportID)
        } catch {
            castLog.error("load failed: \(String(describing: error), privacy: .public)")
            reportLoadFailure()
        }
    }

    private func postMedia(_ payload: [String: Any]) async throws {
        guard let app, let mediaSessionID else { return }
        try await post(
            CastMessage.Namespace.media, payload.merging(["mediaSessionId": mediaSessionID]) { $1 }, to: app.transportID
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
                try await postMedia(["type": "GET_STATUS"])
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
            handleMedia(message)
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

    private func handleMedia(_ message: CastMessage) {
        let payload = message.payload
        let requestID = (payload["requestId"] as? NSNumber)?.intValue
        if ["LOAD_FAILED", "LOAD_CANCELLED", "INVALID_REQUEST"].contains(message.type) {
            // Loading another video cancels the one before. That isn't a failure.
            if let pendingLoadID, requestID == pendingLoadID { reportLoadFailure() }
            return
        }
        guard message.type == "MEDIA_STATUS",
            let status = (payload["status"] as? [[String: Any]])?.first,
            let id = (status["mediaSessionId"] as? NSNumber)?.intValue
        else { return }
        if let pendingLoadID, requestID == pendingLoadID {
            mediaSessionID = id
            self.pendingLoadID = nil
        }
        guard id == mediaSessionID else { return }

        let state: RemoteStatus.State
        switch status["playerState"] as? String {
        case "PLAYING": state = .playing
        case "PAUSED": state = .paused
        case "BUFFERING", "LOADING": state = .buffering
        default:
            if status["idleReason"] as? String == "ERROR" { return reportLoadFailure() }
            state = .idle
        }
        let duration = ((status["media"] as? [String: Any])?["duration"] as? NSNumber)?.doubleValue
        continuation.yield(
            .status(
                RemoteStatus(
                    videoId: videoId, state: state,
                    position: (status["currentTime"] as? NSNumber)?.doubleValue ?? 0,
                    duration: duration.flatMap { $0 > 0 ? $0 : nil })))
    }

    private func reportLoadFailure() {
        guard !isEnded else { return }
        pendingLoadID = nil
        mediaSessionID = nil
        continuation.yield(.loadFailed)
    }

    // MARK: - End

    private func fail(_ error: any Error) async {
        guard !isEnded else { return }
        isEnded = true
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
