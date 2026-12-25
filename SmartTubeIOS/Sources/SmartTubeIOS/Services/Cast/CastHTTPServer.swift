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

    private let relay = CastRelay()
    private let queue = DispatchQueue(label: "\(appSubsystem).cast.server")
    private var listener: NWListener?
    private var keepAwake: BackgroundKeepAlive?

    func serve(_ stream: CastStream, host: String) async throws -> URL {
        let port = try await startedPort()
        if keepAwake == nil { keepAwake = await BackgroundKeepAlive() }
        return try await relay.open(stream, host: "\(host):\(port)")
    }

    func stop() async {
        listener?.cancel()
        listener = nil
        await keepAwake?.stop()
        keepAwake = nil
    }

    private func startedPort() async throws -> UInt16 {
        if let port = listener?.port?.rawValue { return port }
        let new = try NWListener(using: .tcp)
        let (states, continuation) = AsyncStream<NWListener.State>.makeStream()
        new.stateUpdateHandler = { continuation.yield($0) }
        let relay = relay
        let queue = queue
        new.newConnectionHandler = { connection in
            connection.start(queue: queue)
            Task {
                do {
                    try await Self.answer(connection, relay: relay)
                } catch {
                    // Players drop requests all the time, for example when seeking.
                    serverLog.debug("request ended: \(String(describing: error), privacy: .public)")
                }
                connection.cancel()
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

    /// Answers one request. The TV opens a new connection for the next one.
    private static func answer(_ connection: NWConnection, relay: CastRelay) async throws {
        let end = Data("\r\n\r\n".utf8)
        var received = Data()
        while true {
            if let range = received.range(of: end) {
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
        interruptions?.cancel()
        player?.stop()
        // What PlaybackViewModel set when the app started.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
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
