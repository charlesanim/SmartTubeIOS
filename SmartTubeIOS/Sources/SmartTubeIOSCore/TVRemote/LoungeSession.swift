import Foundation
import os

private let loungeLog = Logger(subsystem: appSubsystem, category: "Lounge")

// MARK: - LoungeSession

/// Remote-controls the YouTube-compatible app on a linked TV.
///
/// Three counters, easy to mix up: `requestId` grows with every POST, `commandOffset` with
/// every command and restarts with each bind, `lastIndex` is the last message received.
///
/// Recovery: 400 and 404 mean the TV's server forgot the session, so it is bound again.
/// 401, 403 and 410 mean the token is stale, so a new one is fetched first. Anything else is
/// retried with a growing delay.
public actor LoungeSession: RemotePlaybackSession {

    static let maxRetries = 10

    nonisolated public let events: AsyncStream<RemoteEvent>
    private let continuation: AsyncStream<RemoteEvent>.Continuation

    private let tv: PairedTV
    private let device: LoungeDevice
    private let pairing: LoungePairing
    private let sleep: @Sendable (Duration) async throws -> Void

    private var token = ""
    private var session: LoungeSessionID?
    private var requestId = 0
    private var commandOffset = 0
    private var lastIndex = -1
    /// Goes up with every bind, so a failure of an older session doesn't replace a newer one.
    private var generation = 0
    private var isEnded = false

    private var listener: Task<Void, Never>?
    /// The last queued piece of work; see `inOrder`.
    private var queue: Task<Void, Never>?

    public init(tv: PairedTV, device: LoungeDevice) {
        self.init(
            tv: tv, device: device, transport: URLSessionLoungeTransport(), sleep: { try await Task.sleep(for: $0) })
    }

    init(
        tv: PairedTV, device: LoungeDevice, transport: any LoungeTransport,
        sleep: @escaping @Sendable (Duration) async throws -> Void
    ) {
        self.tv = tv
        self.device = device
        self.pairing = LoungePairing(transport: transport)
        self.sleep = sleep
        (events, continuation) = AsyncStream.makeStream()
    }

    // MARK: - RemotePlaybackSession

    public func connect() async throws {
        token = try await pairing.token(for: tv.screenId)
        try await bind()
    }

    @discardableResult
    public func send(_ command: RemoteCommand) async -> Bool {
        await inOrder { await self.deliver(command) }
    }

    public func disconnect() {
        end()
    }

    // MARK: - Commands

    private func deliver(_ command: RemoteCommand) async -> Bool {
        guard !isEnded else { return false }
        do {
            do {
                try await post(command)
            } catch LoungeError.http(let status) where Self.isSessionError(status) {
                guard await recover(from: status, generation: generation) else { return false }
                try await post(command)
            }
            return true
        } catch {
            loungeLog.error("command dropped: \(error.logDescription, privacy: .public)")
            return false
        }
    }

    private func post(_ command: RemoteCommand) async throws {
        guard let session else { throw LoungeError.malformedResponse }
        requestId += 1
        let request = LoungeRequest.command(
            command, token: token, session: session, requestId: requestId, offset: commandOffset)
        // Counts even if no answer arrives: the server may have run the command, and would
        // skip the next one as a repeat if it had the same offset.
        commandOffset += 1
        let status = try await pairing.transport.send(request).status
        guard (200..<300).contains(status) else { throw LoungeError.http(status) }
    }

    /// Runs `work` after everything queued before it. Actors interleave at every `await`,
    /// which would let two commands swap places or a bind reset counters mid-command.
    private func inOrder<Result: Sendable>(_ work: @escaping @Sendable () async -> Result) async -> Result {
        let previous = queue
        let task = Task {
            await previous?.value
            return await work()
        }
        queue = Task { _ = await task.value }
        return await task.value
    }

    // MARK: - Session

    private func bind() async throws {
        // Disconnected while the token was on its way.
        guard !isEnded else { throw CancellationError() }
        listener?.cancel()
        requestId += 1
        let (data, status) = try await pairing.transport.send(
            LoungeRequest.bind(token: token, device: device, requestId: requestId))
        guard (200..<300).contains(status) else { throw LoungeError.http(status) }
        guard !isEnded else { throw CancellationError() }

        let messages = LoungeStreamParser.messages(in: data)
        guard let sid = messages.first(where: { $0.name == "c" })?.argument,
            let gsessionid = messages.first(where: { $0.name == "S" })?.argument
        else { throw LoungeError.malformedResponse }

        session = LoungeSessionID(sid: sid, gsessionid: gsessionid)
        commandOffset = 0
        lastIndex = -1
        generation += 1
        messages.forEach(handle)
        guard !isEnded else { return }
        let current = generation
        listener = Task { await self.listen(generation: current) }
    }

    /// Follows the event channel until this generation is replaced or the session ends.
    private func listen(generation: Int) async {
        var retries = 0
        while !Task.isCancelled, !isEnded, generation == self.generation, let session {
            let request = LoungeRequest.events(token: token, device: device, session: session, lastIndex: lastIndex)
            do {
                let before = lastIndex
                let (bytes, status) = try await pairing.transport.stream(request)
                guard (200..<300).contains(status) else { throw LoungeError.http(status) }
                var parser = LoungeStreamParser()
                for try await byte in bytes {
                    let messages = parser.append(byte)
                    guard !Task.isCancelled, generation == self.generation else { return }
                    messages.forEach(handle)
                    // The channel works, even if the connection breaks off later.
                    if lastIndex > before { retries = 0 }
                }
                // The server closes the channel from time to time, and expects a new request at once.
                if lastIndex > before { continue }
            } catch LoungeError.http(let status) where Self.isSessionError(status) {
                await inOrder { _ = await self.recover(from: status, generation: generation) }
                return
            } catch {
                loungeLog.notice("event channel: \(error.logDescription, privacy: .public)")
            }
            // A replaced channel must not end the session. Cancelling can also look like a regular end.
            guard !Task.isCancelled, generation == self.generation else { return }
            retries += 1
            guard retries <= Self.maxRetries else { return end() }
            do { try await sleep(Self.retryDelay(retries)) } catch { return }
        }
    }

    /// Opens a new session after `status`. Returns false if that failed, which ends this one.
    private func recover(from status: Int, generation: Int) async -> Bool {
        // Someone else already did it while this waited in line.
        guard generation == self.generation else { return !isEnded }
        let staleToken = [401, 403, 410].contains(status)
        for refreshesToken in staleToken ? [true] : [false, true] {
            guard !isEnded else { return false }
            do {
                if refreshesToken { token = try await pairing.token(for: tv.screenId) }
                try await bind()
                return true
            } catch {
                loungeLog.error("rebind failed: \(error.logDescription, privacy: .public)")
            }
        }
        end()
        return false
    }

    private func handle(_ message: LoungeMessage) {
        // Reconnecting replays messages that were already handled.
        guard !isEnded, message.index > lastIndex else { return }
        lastIndex = message.index
        if message.name == "loungeScreenDisconnected" {
            end()
        } else if let event = message.event {
            continuation.yield(event)
        }
    }

    private func end() {
        guard !isEnded else { return }
        isEnded = true
        listener?.cancel()
        continuation.yield(.disconnected)
        continuation.finish()
    }

    private static func isSessionError(_ status: Int) -> Bool { [400, 401, 403, 404, 410].contains(status) }

    /// 0.5 s, 2 s, 4.5 s and so on, up to 30 s.
    static func retryDelay(_ retry: Int) -> Duration { min(.milliseconds(500 * retry * retry), .seconds(30)) }
}
