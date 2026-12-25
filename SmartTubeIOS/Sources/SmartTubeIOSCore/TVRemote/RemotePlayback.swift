import Foundation

// MARK: - Remote playback
//
// The vocabulary shared by every way of playing a video on another screen. A session
// speaks its own wire protocol and exposes these types to RemotePlaybackController.

public enum RemoteCommand: Sendable, Equatable {
    case load(videoId: String, position: TimeInterval)
    case play
    case pause
    case seek(TimeInterval)
    /// 0 to 100.
    case setVolume(Int)
    case stop
}

public struct RemoteStatus: Sendable, Equatable {
    public enum State: Sendable, Equatable {
        case idle, playing, paused, buffering
    }

    /// nil when the screen didn't say which video this is about.
    public var videoId: String?
    public var state: State
    public var position: TimeInterval
    /// nil when unknown, for example on a live stream.
    public var duration: TimeInterval?

    public init(videoId: String? = nil, state: State, position: TimeInterval, duration: TimeInterval?) {
        self.videoId = videoId
        self.state = state
        self.position = position
        self.duration = duration
    }
}

public enum RemoteEvent: Sendable, Equatable {
    case status(RemoteStatus)
    case nothingPlaying
    case volume(Int)
    /// The screen can't play the video it was sent. The connection is still good.
    case loadFailed(videoId: String)
    /// The connection is gone for good. No event follows it.
    case disconnected
}

public protocol RemotePlaybackSession: AnyObject, Sendable {
    /// Finishes when the session ends.
    var events: AsyncStream<RemoteEvent> { get }
    func connect() async throws
    /// Commands run in the order they are sent. One that can't be delivered is dropped.
    /// Returns whether it was delivered.
    @discardableResult
    func send(_ command: RemoteCommand) async -> Bool
    func disconnect() async
}

extension Error {
    /// A description that is safe for public logs. A `URLError` describes itself with the
    /// request's address, which can hold a pairing code or a token.
    public var logDescription: String {
        if let error = self as? URLError { "URLError \(error.code.rawValue)" } else { String(describing: self) }
    }
}
