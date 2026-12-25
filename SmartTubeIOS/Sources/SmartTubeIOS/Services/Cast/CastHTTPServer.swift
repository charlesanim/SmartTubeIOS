// MARK: - CastAudio

/// A player on the phone.
@MainActor
protocol LocalPlayer: AnyObject {
    var isPlaying: Bool { get }
}

/// Casting shares the audio session with the players on the phone. While it needs the session,
/// they must not deactivate it, or iOS suspends the app and the TV's video with it.
@MainActor
enum CastAudio {
    private struct Player { weak var player: (any LocalPlayer)? }
    private static var players: [Player] = []

    /// Call when a player starts to use the audio session.
    static func register(_ player: any LocalPlayer) {
        players.removeAll { $0.player == nil || $0.player === player }
        players.append(Player(player: player))
    }

    static var isPlayingLocally: Bool { players.contains { $0.player?.isPlaying == true } }

    /// How many casts there are. One can start while the previous one is still ending.
    static var casts = 0
    static var needsSession: Bool { casts > 0 }
}

#if os(iOS)
import AVFoundation
import Foundation
import Network
import SmartTubeIOSCore
import os

private let serverLog = Logger(subsystem: appSubsystem, category: "CastHTTPServer")

// MARK: - CastHTTPServer

/// The small web server on this phone that a Cast device gets its video from.
actor CastHTTPServer: CastMediaServer {
    /// Requests consist of one long address and a few short headers.
    private static let maxHeadLength = 32 * 1024
    /// Limits for connections that don't ask for anything, which anyone on the network can open.
    private static let headTimeout: Duration = .seconds(10)
    private static let maxConnections = 32

    private let relay = CastRelay()
    private let queue = DispatchQueue(label: "\(appSubsystem).cast.server")
    private var listener: NWListener?
    private var keepAwake: BackgroundKeepAlive?
    private var requests: [UUID: Task<Void, Never>] = [:]
    private var isStopped = false

    func serve(_ stream: CastStream, host: String) async throws -> URL {
        let port = try await startedPort()
        // First makes sure that there is something to play, and so a reason to stay awake.
        let url = try await relay.open(stream, host: "\(host):\(port)")
        if keepAwake == nil {
            let new = await BackgroundKeepAlive()
            // stop() may have run in the meantime, and found nothing to stop.
            guard !isStopped else {
                await new.stop()
                throw CastError.connectionLost
            }
            keepAwake = new
        }
        return url
    }

    func rest() async {
        let old = keepAwake
        // First, so that a stream served in the meantime gets a new one.
        keepAwake = nil
        await old?.stop()
    }

    func stop() async {
        isStopped = true
        requests.values.forEach { $0.cancel() }
        requests = [:]
        listener?.cancel()
        listener = nil
        await rest()
    }

    private func startedPort() async throws -> UInt16 {
        guard !isStopped else { throw CastError.connectionLost }
        if let port = listener?.port?.rawValue { return port }
        let new = try NWListener(using: .tcp)
        let (states, continuation) = AsyncStream<NWListener.State>.makeStream()
        new.stateUpdateHandler = { continuation.yield($0) }
        new.newConnectionHandler = { [weak self] connection in
            Task { [weak self] in
                guard let self else { return connection.cancel() }
                await self.accept(connection)
            }
        }
        listener = new
        new.start(queue: queue)
        for await state in states {
            if case .ready = state, let port = new.port?.rawValue { return port }
            if case .failed(let error) = state { throw error }
            if case .cancelled = state { break }
        }
        throw CastError.connectionLost
    }

    private func accept(_ connection: NWConnection) {
        guard !isStopped, requests.count < Self.maxConnections else { return connection.cancel() }
        connection.start(queue: queue)
        let id = UUID()
        requests[id] = Task {
            // Cancelling the connection is what ends a pending receive or send.
            await withTaskCancellationHandler {
                do {
                    try await Self.answer(connection, relay: relay)
                } catch {
                    // Players drop requests all the time, for example when seeking.
                    serverLog.debug("request ended: \(error.logDescription, privacy: .public)")
                }
            } onCancel: {
                connection.cancel()
            }
            connection.cancel()
            requests[id] = nil
        }
    }

    /// Answers one request. The TV opens a new connection for the next one.
    private static func answer(_ connection: NWConnection, relay: CastRelay) async throws {
        let end = Data("\r\n\r\n".utf8)
        var received = Data()
        let timeout = Task {
            try await Task.sleep(for: headTimeout)
            connection.cancel()
        }
        defer { timeout.cancel() }
        while true {
            if let range = received.range(of: end) {
                timeout.cancel()
                let head = String(bytes: received[..<range.lowerBound], encoding: .utf8) ?? ""
                let response = await relay.respond(toHead: head)
                return try await connection.send(response.head + response.body, isLast: true)
            }
            guard received.count < maxHeadLength,
                let more = try await connection.receive(atLeast: 1, atMost: maxHeadLength)
            else { return }
            received.append(more)
        }
    }
}

// MARK: - BackgroundKeepAlive

/// Plays silence so that iOS doesn't suspend the app, and with it the TV's video, when the phone locks.
@MainActor
private final class BackgroundKeepAlive {
    private var player: AVAudioPlayer?
    private var interruptions: Task<Void, Never>?

    init() {
        CastAudio.casts += 1
        do {
            // Mixing keeps other apps' sound from stopping this, and the other way around.
            try AVAudioSession.sharedInstance().setCategory(.playback, options: .mixWithOthers)
            player = try AVAudioPlayer(data: Self.silence)
            player?.numberOfLoops = -1
        } catch {
            serverLog.error("no background audio: \(error.localizedDescription, privacy: .public)")
        }
        play()
        interruptions = Task { [weak self] in
            // A phone call stops all audio.
            for await _ in NotificationCenter.default.notifications(named: AVAudioSession.interruptionNotification)
                .map({ $0.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt })
                .filter({ $0 == AVAudioSession.InterruptionType.ended.rawValue })
            {
                self?.play()
            }
        }
    }

    private func play() {
        do {
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            serverLog.error("no background audio: \(error.localizedDescription, privacy: .public)")
        }
        player?.play()
    }

    func stop() {
        CastAudio.casts -= 1
        interruptions?.cancel()
        player?.stop()
        // Another cast may have started already.
        guard !CastAudio.needsSession else { return }
        let session = AVAudioSession.sharedInstance()
        do {
            // First, because without mixing an active session would silence other apps.
            if !CastAudio.isPlayingLocally {
                try session.setActive(false, options: .notifyOthersOnDeactivation)
            }
            // What PlaybackViewModel set when the app started.
            try session.setCategory(.playback, mode: .moviePlayback)
        } catch {
            serverLog.error("audio session not restored: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// One second of silence as a WAV file: mono, 8 bits, 8000 samples.
    private static let silence: Data = {
        let samples = 8000
        func bytes(_ value: Int, _ count: Int) -> [UInt8] { (0..<count).map { UInt8(value >> ($0 * 8) & 0xFF) } }
        var data = Data("RIFF".utf8) + bytes(36 + samples, 4) + Data("WAVEfmt ".utf8)
        data += bytes(16, 4) + bytes(1, 2) + bytes(1, 2) + bytes(samples, 4) + bytes(samples, 4)
        data += bytes(1, 2) + bytes(8, 2) + Data("data".utf8) + bytes(samples, 4)
        data += Data(repeating: 0x80, count: samples)
        return data
    }()
}
#endif
