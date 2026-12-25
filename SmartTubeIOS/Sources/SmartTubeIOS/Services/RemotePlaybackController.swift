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
    private var session: (any RemotePlaybackSession)?
    private var eventTask: Task<Void, Never>?

    private let tvStore: PairedTVStore
    private let pairing: LoungePairing

    public init(tvStore: PairedTVStore = PairedTVStore(), pairing: LoungePairing = LoungePairing()) {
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
        let device = LoungeDevice(id: tvStore.deviceId(), name: "SmartTube")
        return await connect(LoungeSession(tv: tv, device: device), name: tv.name)
    }

    // MARK: - Connection

    /// Replaces the current connection with `session`. Returns whether it worked.
    func connect(_ session: any RemotePlaybackSession, name: String) async -> Bool {
        let previous = self.session
        reset()
        message = nil
        self.session = session
        phase = .connecting(to: name)
        let task = Task { [weak self] in
            for await event in session.events {
                // An event can still arrive after `reset`, and isn't about the next connection.
                guard !Task.isCancelled else { return }
                self?.handle(event)
            }
        }
        eventTask = task
        await previous?.disconnect()
        do {
            try await session.connect()
        } catch {
            remoteLog.error("connect failed: \(error.logDescription, privacy: .public)")
            // The user cancelled or picked another screen: this attempt no longer matters.
            guard eventTask == task else { return false }
            reset()
            message =
                error as? LoungeError == .notPaired
                ? "\(name) is no longer linked. Link it again with a new code." : "Couldn't connect to \(name)."
            return false
        }
        guard eventTask == task else {
            await session.disconnect()
            return false
        }
        phase = .connected(to: name)
        return true
    }

    /// Stops the video on the screen, then disconnects.
    public func disconnect() {
        guard let session else { return }
        let previous = lastSend
        reset()
        // Stop goes last, or a video that is still on its way would start after it.
        lastSend = Task {
            await previous?.value
            await session.send(.stop)
            await session.disconnect()
        }
    }

    private func reset() {
        // Commands for the next TV don't wait for what the previous one was still doing.
        lastSend = nil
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
            if let id = new.videoId, id != video?.id { video = nil }
            set(new)
        case .volume(let new):
            volume = new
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
        if !awaitsLoadedVideo { replacedVideoIds = [] }
        if let id = status?.videoId { replacedVideoIds.insert(id) }
        self.video = video
        message = nil
        awaitsLoadedVideo = true
        loadDate = Date()
        loadCount += 1
        pendingLoad = loadCount
        set(RemoteStatus(videoId: video.id, state: .buffering, position: position, duration: video.duration))
        send(.load(videoId: video.id, position: position))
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
        guard videoId == video?.id else { return }
        awaitsLoadedVideo = false
        message = "Couldn't send “\(video?.title ?? "")” to \(screenName ?? "")."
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
            await previous?.value
            let isDelivered = await session.send(command)
            if case .load(let videoId, _) = command, self.session === session {
                finishLoad(load, of: videoId, isDelivered: isDelivered)
            }
        }
    }

    /// Keeps commands in the order the user gave them. Also awaited by tests.
    @ObservationIgnored private(set) var lastSend: Task<Void, Never>?
}
