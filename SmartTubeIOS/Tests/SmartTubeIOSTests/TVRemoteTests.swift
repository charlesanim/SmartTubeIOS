// swiftlint:disable file_length
import Foundation
import Testing

@testable import SmartTubeIOS
@testable import SmartTubeIOSCore

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - Protocol

private func frame(_ json: String) -> Data { Data("\(json.utf8.count)\n\(json)".utf8) }

@Suite("Lounge protocol")
struct LoungeProtocolTests {

    @Test("Splits chunks by byte length, across arbitrary boundaries and noise")
    func parsesChunks() {
        let data =
            Data("junk\n".utf8) + frame(#"[[0,["c","sid-1","",8]],[1,["S","gs-1"]]]"#) + Data("\n".utf8)
            + frame(#"[[2,["nowPlaying",{"videoId":"é","currentTime":"1.5"}]],[3,["noop"]]]"#)
        let messages = LoungeStreamParser.messages(in: data)
        #expect(messages.map(\.name) == ["c", "S", "nowPlaying", "noop"])
        #expect(messages.map(\.index) == [0, 1, 2, 3])
        #expect(messages[0].argument == "sid-1")
        #expect(messages[2].fields == ["videoId": "é", "currentTime": "1.5"])
    }

    @Test("Skips malformed messages and chunks")
    func skipsMalformed() {
        let data = frame("{oops") + frame(#"[["x"],[5],[6,["play"]]]"#)
        #expect(LoungeStreamParser.messages(in: data).map(\.index) == [6])
    }

    @Test("Turns messages into events")
    func events() {
        func event(_ name: String, _ fields: [String: String]) -> RemoteEvent? {
            LoungeMessage(index: 0, name: name, fields: fields).event
        }
        #expect(
            event("nowPlaying", ["videoId": "v", "currentTime": "95.5", "duration": "200", "state": "1"])
                == .status(RemoteStatus(videoId: "v", state: .playing, position: 95.5, duration: 200)))
        #expect(event("nowPlaying", [:]) == .nothingPlaying)
        #expect(
            event("onStateChange", ["currentTime": "3", "duration": "0", "state": "2"])
                == .status(RemoteStatus(state: .paused, position: 3, duration: nil)))
        #expect(event("onStateChange", ["currentTime": "nan", "state": "2"]) == nil)
        #expect(event("onVolumeChanged", ["volume": "85", "muted": "false"]) == .volume(85))
        #expect(event("onSomethingNew", ["a": "b"]) == nil)
    }

    @Test("Encodes commands the way TVs expect")
    func encodesCommand() {
        let request = LoungeRequest.command(
            .load(videoId: "abc", position: 61.7), token: "t/+", session: LoungeSessionID(sid: "s", gsessionid: "g"),
            requestId: 4, offset: 2)
        #expect(
            request.httpBody.flatMap { String(bytes: $0, encoding: .utf8) }
                == "count=1&ofs=2&req0__sc=setPlaylist&req0_videoId=abc&req0_currentTime=61"
                + "&req0_currentIndex=0&req0_videoIds=abc")
        #expect(
            request.url?.absoluteString
                == "https://www.youtube.com/api/lounge/bc/bind?CVER=1&RID=4&SID=s&VER=8&gsessionid=g"
                + "&loungeIdToken=t%2F%2B")
    }

    @Test("Errors in public logs don't contain addresses, which hold tokens")
    func logDescription() {
        let url = URL(string: "https://a/?loungeIdToken=x")
        let error = URLError(.timedOut, userInfo: [NSURLErrorFailingURLErrorKey: url as Any])
        #expect(error.logDescription == "URLError -1001")
        #expect(LoungeError.http(404).logDescription == "http(404)")
    }

    @Test("Accepts codes with spaces and dashes")
    func normalizesCode() {
        #expect(LoungeRequest.normalized(code: " 123 456-789\u{a0}012 ") == "123456789012")
    }
}

// MARK: - Session

/// Plays the TV's server: answers requests from a script and records them.
private actor FakeTV: LoungeTransport {
    private(set) var log: [String] = []
    private var binds = 0
    private var tokens = 0
    /// Statuses for the next commands; 200 once empty.
    private var commandStatuses: [Int] = []
    /// Statuses for the next event channels; 200 once empty.
    private var streamStatuses: [Int] = []
    private var streams: [AsyncThrowingStream<UInt8, any Error>.Continuation] = []
    private var streamWaiters: [CheckedContinuation<Void, Never>] = []

    init(commandStatuses: [Int] = [], streamStatuses: [Int] = []) {
        self.commandStatuses = commandStatuses
        self.streamStatuses = streamStatuses
    }

    func send(_ request: URLRequest) async throws -> (data: Data, status: Int) {
        let url = request.url?.absoluteString ?? ""
        if url.contains("get_lounge_token_batch") {
            tokens += 1
            log.append("token")
            return (Data(#"{"screens":[{"loungeToken":"t\#(tokens)","expiration":1}]}"#.utf8), 200)
        }
        if url.contains("get_screen") {
            return url.hasSuffix("pairing_code=123")
                ? (Data(#"{"screen":{"screenId":"id","name":"Den","loungeToken":"x"}}"#.utf8), 200) : (Data(), 404)
        }
        if let body = request.httpBody {
            let status = commandStatuses.isEmpty ? 200 : commandStatuses.removeFirst()
            let text = String(bytes: body, encoding: .utf8) ?? ""
            let name = text.components(separatedBy: "req0__sc=").last?.components(separatedBy: "&").first ?? ""
            let offset = text.components(separatedBy: "ofs=").last?.components(separatedBy: "&").first ?? ""
            let sid = url.components(separatedBy: "SID=").last?.components(separatedBy: "&").first ?? ""
            log.append("\(name) ofs=\(offset) \(sid) -> \(status)")
            // 0 stands for an answer that got lost.
            if status == 0 { throw URLError(.timedOut) }
            return (Data(), status)
        }
        binds += 1
        // Takes long enough for everything else to go on.
        for _ in 0..<100 { await Task.yield() }
        log.append("bind")
        return (frame(#"[[0,["c","sid\#(binds)","",8]],[1,["S","g"]],[2,["onVolumeChanged",{"volume":"40"}]]]"#), 200)
    }

    func stream(_ request: URLRequest) -> (bytes: AsyncThrowingStream<UInt8, any Error>, status: Int) {
        let status = streamStatuses.isEmpty ? 200 : streamStatuses.removeFirst()
        let aid = request.url?.absoluteString.components(separatedBy: "AID=").last?.components(separatedBy: "&").first
        log.append("listen AID=\(aid ?? "") -> \(status)")
        let (bytes, continuation) = AsyncThrowingStream<UInt8, any Error>.makeStream()
        if status == 200 {
            streams.append(continuation)
            streamWaiters.forEach { $0.resume() }
            streamWaiters = []
        } else {
            continuation.finish()
        }
        return (bytes, status)
    }

    /// Waits for the `count`th open event channel, then sends `json` over it.
    func push(_ json: String, onStream count: Int = 1, thenClose: Bool = false, thenFail: Bool = false) async {
        while streams.count < count { await withCheckedContinuation { streamWaiters.append($0) } }
        frame(json).forEach { streams[count - 1].yield($0) }
        if thenClose { streams[count - 1].finish() }
        if thenFail { streams[count - 1].finish(throwing: URLError(.networkConnectionLost)) }
    }
}

@Suite("LoungeSession")
struct LoungeSessionTests {

    private func makeSession(_ tv: FakeTV) -> LoungeSession {
        LoungeSession(
            tv: PairedTV(screenId: "id", name: "Den"), device: LoungeDevice(id: "d", name: "n"),
            transport: tv, sleep: { _ in })
    }

    @Test("Connecting reports the TV's state; commands are counted within the session")
    func connectAndCommand() async throws {
        let tv = FakeTV()
        let session = makeSession(tv)
        try await session.connect()
        var events = session.events.makeAsyncIterator()
        #expect(await events.next() == .volume(40))

        await tv.push(#"[[3,["nowPlaying",{"videoId":"v","currentTime":"1","state":"1"}]]]"#)
        #expect(
            await events.next()
                == .status(RemoteStatus(videoId: "v", state: .playing, position: 1, duration: nil)))

        await session.send(.pause)
        await session.send(.play)
        let commands = await tv.log.filter { $0.contains("ofs=") }
        #expect(commands == ["pause ofs=0 sid1 -> 200", "play ofs=1 sid1 -> 200"])
        await session.disconnect()
        #expect(await events.next() == .disconnected)
        #expect(await events.next() == nil)
    }

    @Test("A forgotten session is bound again and the command repeated")
    func rebindsOnUnknownSession() async throws {
        let tv = FakeTV(commandStatuses: [200, 400])
        let session = makeSession(tv)
        try await session.connect()
        await session.send(.play)
        await session.send(.pause)
        let log = await tv.log.filter { !$0.hasPrefix("listen") }
        #expect(
            log == [
                "token", "bind", "play ofs=0 sid1 -> 200", "pause ofs=1 sid1 -> 400", "bind", "pause ofs=0 sid2 -> 200",
            ])
        await session.disconnect()
    }

    @Test("A command whose answer got lost keeps its number, so the next one isn't taken for a repeat")
    func countsUnansweredCommands() async throws {
        let tv = FakeTV(commandStatuses: [0])
        let session = makeSession(tv)
        try await session.connect()
        #expect(await !session.send(.play))
        #expect(await session.send(.pause))
        let commands = await tv.log.filter { $0.contains("ofs=") }
        #expect(commands == ["play ofs=0 sid1 -> 0", "pause ofs=1 sid1 -> 200"])
        await session.disconnect()
    }

    @Test("Disconnecting before the token arrives doesn't open a session on the server")
    func disconnectsBeforeBinding() async {
        let tv = FakeTV()
        let session = makeSession(tv)
        await session.disconnect()
        await #expect(throws: CancellationError.self) { try await session.connect() }
        #expect(await tv.log == ["token"])
    }

    @Test("A stale token is replaced first")
    func refreshesToken() async throws {
        let tv = FakeTV(commandStatuses: [401])
        let session = makeSession(tv)
        try await session.connect()
        await session.send(.play)
        let log = await tv.log.filter { !$0.hasPrefix("listen") }
        #expect(log == ["token", "bind", "play ofs=0 sid1 -> 401", "token", "bind", "play ofs=0 sid2 -> 200"])
        await session.disconnect()
    }

    @Test("Listening resumes after the last message, without repeating replayed ones")
    func resumesListening() async throws {
        let tv = FakeTV()
        let session = makeSession(tv)
        try await session.connect()
        var events = session.events.makeAsyncIterator()
        _ = await events.next()

        await tv.push(#"[[3,["onVolumeChanged",{"volume":"41"}]]]"#, thenClose: true)
        #expect(await events.next() == .volume(41))
        await tv.push(
            #"[[3,["onVolumeChanged",{"volume":"41"}]],[4,["onVolumeChanged",{"volume":"42"}]]]"#, onStream: 2)
        #expect(await events.next() == .volume(42))
        #expect(await tv.log.filter { $0.hasPrefix("listen") } == ["listen AID=2 -> 200", "listen AID=3 -> 200"])
        await session.disconnect()
    }

    @Test("A failing event channel is retried, then given up on")
    func givesUp() async throws {
        let tv = FakeTV(streamStatuses: Array(repeating: 502, count: 50))
        let session = makeSession(tv)
        try await session.connect()
        let events = await session.events.reduce(into: []) { $0.append($1) }
        #expect(events == [.volume(40), .disconnected])
        #expect(await tv.log.filter { $0.hasPrefix("listen") }.count == LoungeSession.maxRetries + 1)
    }

    @Test("An event channel on its last retry doesn't end the session that replaces its own")
    func replacedChannelDoesNotEndSession() async throws {
        let failures = Array(repeating: 502, count: LoungeSession.maxRetries)
        let tv = FakeTV(commandStatuses: [400], streamStatuses: failures)
        let session = makeSession(tv)
        try await session.connect()
        var events = session.events.makeAsyncIterator()
        _ = await events.next()
        await tv.push("[]")  // Waits until the last retry has a channel.
        #expect(await session.send(.play))
        #expect(await events.next() == .volume(40))
        #expect(await session.send(.pause))
        await session.disconnect()
    }

    @Test("Interruptions between updates don't add up to a lost connection")
    func survivesInterruptions() async throws {
        let tv = FakeTV()
        let session = makeSession(tv)
        try await session.connect()
        var events = session.events.makeAsyncIterator()
        _ = await events.next()
        for count in 1...(LoungeSession.maxRetries + 5) {
            let message = #"[[\#(count + 2),["onVolumeChanged",{"volume":"\#(count)"}]]]"#
            await tv.push(message, onStream: count, thenFail: true)
            #expect(await events.next() == .volume(count))
        }
        await session.disconnect()
    }

    @Test("The TV can end the session")
    func tvDisconnects() async throws {
        let tv = FakeTV()
        let session = makeSession(tv)
        try await session.connect()
        await tv.push(#"[[3,["loungeScreenDisconnected",{}]],[4,["onVolumeChanged",{"volume":"9"}]]]"#)
        let events = await session.events.reduce(into: []) { $0.append($1) }
        #expect(events == [.volume(40), .disconnected])
    }

    @Test("Pairing reads the TV's name and reports a wrong code")
    func pairing() async throws {
        let pairing = LoungePairing(transport: FakeTV())
        #expect(try await pairing.pair(code: "1 2-3") == PairedTV(screenId: "id", name: "Den"))
        await #expect(throws: LoungeError.notPaired) { try await pairing.pair(code: "999") }
    }
}

// MARK: - Controller

private actor FakeSession: RemotePlaybackSession {
    nonisolated let events: AsyncStream<RemoteEvent>
    nonisolated let continuation: AsyncStream<RemoteEvent>.Continuation
    private let fails: Bool
    private let endsWhileConnecting: Bool
    private let losesCommands: Bool
    private let deliveredCommands: Int
    private let isSlow: Bool
    /// Decides whether videos start; they do right away without it.
    private let starts: AsyncStream<Bool>?
    private(set) var commands: [RemoteCommand] = []
    private(set) var isDisconnected = false

    init(
        fails: Bool = false, endsWhileConnecting: Bool = false, losesCommands: Bool = false,
        deliveredCommands: Int = 0, isSlow: Bool = false, starts: AsyncStream<Bool>? = nil
    ) {
        self.starts = starts
        self.isSlow = isSlow
        self.fails = fails
        self.losesCommands = losesCommands
        self.deliveredCommands = deliveredCommands
        self.endsWhileConnecting = endsWhileConnecting
        (events, continuation) = AsyncStream.makeStream()
    }

    func connect() async throws {
        if fails { throw LoungeError.notPaired }
        guard endsWhileConnecting else { return }
        continuation.yield(.disconnected)
        // Lets the controller handle the event first.
        for _ in 0..<100 { await Task.yield() }
    }
    func send(_ command: RemoteCommand) async -> Bool {
        commands.append(command)
        if isSlow { for _ in 0..<100 { await Task.yield() } }
        return !losesCommands || commands.count <= deliveredCommands
    }
    func waitForStart() async -> Bool {
        guard let starts else { return true }
        for await start in starts { return start }
        return false
    }
    func disconnect() {
        isDisconnected = true
        continuation.yield(.disconnected)
        continuation.finish()
    }
}

@MainActor
private final class FakeRecorder: RemoteWatchRecorder {
    private(set) var log: [String] = []

    func savedPosition(of videoId: String) -> TimeInterval { 42 }
    func record(_ video: Video, load: Int, position: TimeInterval, duration: TimeInterval?) {
        log.append("\(video.id) \(load) \(Int(position))")
    }
    func recordSeek(to target: TimeInterval, from position: TimeInterval, duration: TimeInterval?) {
        log.append("seek \(Int(target))")
    }
    func finish(position: TimeInterval, duration: TimeInterval?) {
        log.append("finish \(Int(position))/\(Int(duration ?? 0))")
    }
}

@MainActor
@Suite("RemotePlaybackController", .serialized)
struct RemotePlaybackControllerTests {

    private let store = PairedTVStore(keychainService: "test-tv-\(UUID().uuidString)")
    private let video = Video(id: "v", title: "T", channelTitle: "C", duration: 100)

    private func makeController(recorder: FakeRecorder? = nil) -> RemotePlaybackController {
        RemotePlaybackController(recorder: recorder, tvStore: store, pairing: LoungePairing(transport: FakeTV()))
    }

    /// Lets the controller's event task catch up with what the session yielded.
    private func waitUntil(_ condition: () -> Bool) async {
        for _ in 0..<1000 where !condition() { await Task.yield() }
        #expect(condition())
    }

    @Test("Plays, pauses, seeks within the video, and stops the TV when disconnecting")
    func controls() async {
        let controller = makeController()
        let session = FakeSession()
        #expect(await controller.connect(to: "Den") { session })
        #expect(controller.phase == .connected(to: "Den"))

        controller.load(video, position: 5)
        session.continuation.yield(.status(RemoteStatus(videoId: "v", state: .playing, position: 6, duration: nil)))
        await waitUntil { controller.status?.position == 6 }
        #expect(controller.status?.duration == 100)

        controller.togglePlayback()
        #expect(!controller.isPlaying)
        controller.seek(to: 500)
        #expect(controller.position() == 100)
        await controller.lastSend?.value
        #expect(await session.commands == [.load(videoId: "v", position: 5, id: 1), .pause, .seek(100)])

        controller.disconnect()
        #expect(controller.phase == .disconnected)
        #expect(controller.status == nil)
        await controller.lastSend?.value
        #expect(await session.commands.last == .stop)
    }

    @Test("Stopping right after loading a video drops the video")
    func stopsLast() async {
        let controller = makeController()
        let session = FakeSession()
        _ = await controller.connect(to: "Den") { session }
        controller.load(video)
        controller.disconnect()
        await controller.lastSend?.value
        #expect(await session.commands == [.stop])
        #expect(await session.isDisconnected)
    }

    @Test("Reconnecting to a screen waits until the old session has stopped it")
    func reconnectsAfterStop() async {
        let controller = makeController()
        let old = FakeSession(isSlow: true)
        _ = await controller.connect(to: "Den") { old }
        controller.load(video)
        for _ in 0..<1000 where await old.commands.isEmpty { await Task.yield() }
        controller.disconnect()
        let isConnected = await controller.connect(to: "Den") {
            #expect(await old.commands.last == .stop)
            #expect(await old.isDisconnected)
            return FakeSession()
        }
        #expect(isConnected)
    }

    @Test("Reconnecting also waits after a visit to another screen")
    func reconnectsAfterOtherScreen() async {
        let controller = makeController()
        let old = FakeSession(isSlow: true)
        _ = await controller.connect(to: "Den") { old }
        controller.load(video)
        for _ in 0..<1000 where await old.commands.isEmpty { await Task.yield() }
        controller.disconnect()
        _ = await controller.connect(to: "Attic") { FakeSession() }
        controller.disconnect()
        _ = await controller.connect(to: "Den") {
            #expect(await old.isDisconnected)
            return FakeSession()
        }
    }

    @Test("Clears the controls when the TV stops playing, but not while a new video is loading")
    func nothingPlaying() async {
        let controller = makeController()
        let session = FakeSession()
        _ = await controller.connect(to: "Den") { session }
        controller.load(video)
        session.continuation.yield(.nothingPlaying)
        session.continuation.yield(.volume(7))
        await waitUntil { controller.volume == 7 }
        #expect(controller.video == video)

        // The TV has it now. Buffering again doesn't mean that another load is on its way.
        session.continuation.yield(.status(RemoteStatus(videoId: "v", state: .buffering, position: 1, duration: nil)))
        session.continuation.yield(.nothingPlaying)
        await waitUntil { controller.status == nil }
        #expect(controller.video == nil)
        #expect(controller.isConnected)
    }

    @Test("A late report about the previous video doesn't replace the one just loaded")
    func ignoresLateReports() async {
        let controller = makeController()
        let session = FakeSession()
        _ = await controller.connect(to: "Den") { session }
        let old = RemoteEvent.status(RemoteStatus(videoId: "old", state: .playing, position: 9, duration: nil))
        session.continuation.yield(old)
        await waitUntil { controller.status?.videoId == "old" }

        controller.load(video)
        session.continuation.yield(old)
        session.continuation.yield(.volume(7))
        await waitUntil { controller.volume == 7 }
        #expect(controller.video == video)
        #expect(controller.status?.videoId == "v")

        // The same goes for a video that was replaced before the TV reported it.
        let next = Video(id: "next", title: "N", channelTitle: "C")
        controller.load(next)
        session.continuation.yield(old)
        session.continuation.yield(.status(RemoteStatus(videoId: "v", state: .playing, position: 0, duration: nil)))
        session.continuation.yield(.volume(8))
        await waitUntil { controller.volume == 8 }
        #expect(controller.video == next)
        controller.load(video)

        // Once the TV has reported the new video, going back to the old one counts.
        session.continuation.yield(.status(RemoteStatus(videoId: "v", state: .playing, position: 0, duration: nil)))
        session.continuation.yield(old)
        await waitUntil { controller.status?.videoId == "old" }
        #expect(controller.video == nil)
    }

    @Test("A handover only counts once the TV has the video")
    func handOver() async {
        let controller = makeController()
        _ = await controller.connect(to: "Den") { FakeSession(losesCommands: true) }
        #expect(await !controller.handOver(video, position: 5))
        #expect(!controller.hasTakenOver)
        #expect(controller.message != nil)
        #expect(controller.isConnected)

        _ = await controller.connect(to: "Den") { FakeSession() }
        #expect(await controller.handOver(video, position: 5))
        #expect(controller.hasTakenOver)
    }

    @Test("A handover waits until the video has started, and fails with it")
    func handOverWaitsForStart() async {
        let controller = makeController()
        let (starts, continuation) = AsyncStream<Bool>.makeStream()
        let session = FakeSession(starts: starts)
        _ = await controller.connect(to: "Den") { session }
        let handover = Task { await controller.handOver(video, position: 5) }
        for _ in 0..<1000 where await session.commands.isEmpty { await Task.yield() }
        for _ in 0..<100 { await Task.yield() }
        #expect(!controller.hasTakenOver)
        continuation.yield(false)
        #expect(await !handover.value)
        #expect(controller.message != nil)
    }

    @Test("Records what plays through the phone, and resumes it where the user left off")
    func records() async {
        let recorder = FakeRecorder()
        let controller = makeController(recorder: recorder)
        let session = FakeSession()
        _ = await controller.connect(to: "Den", youTubeApp: { false }, makeSession: { session })
        controller.resume(video)
        await waitUntil { controller.video != nil }
        #expect(controller.position() == 42)
        session.continuation.yield(.status(RemoteStatus(videoId: "v", state: .paused, position: 50, duration: 100)))
        await waitUntil { controller.status?.position == 50 }
        controller.seek(to: 60)
        controller.disconnect()
        #expect(recorder.log == ["v 1 50", "seek 60", "finish 60/100"])

        // The YouTube app on a TV keeps its own history.
        _ = await controller.connect(to: "Den") { FakeSession() }
        controller.resume(video)
        controller.disconnect()
        #expect(recorder.log.count == 3)
    }

    @Test("Records the end that the device reports")
    func recordsEnd() async {
        let recorder = FakeRecorder()
        let controller = makeController(recorder: recorder)
        let session = FakeSession()
        _ = await controller.connect(to: "Den", youTubeApp: { false }, makeSession: { session })
        controller.load(video)
        session.continuation.yield(.status(RemoteStatus(videoId: "v", state: .paused, position: 50, duration: 100)))
        session.continuation.yield(.status(RemoteStatus(videoId: "v", state: .idle, position: 100, duration: 101)))
        await waitUntil { controller.status?.state == .idle }
        #expect(recorder.log == ["v 1 50", "finish 100/101"])
    }

    @Test("Picking another video drops the one that is still being looked up")
    func dropsReplacedLoad() async {
        let controller = makeController()
        let session = FakeSession()
        _ = await controller.connect(to: "Den", youTubeApp: { false }, makeSession: { session })
        controller.load(video)
        controller.load(Video(id: "w", title: "W", channelTitle: "C"))
        await controller.lastSend?.value
        #expect(await session.commands == [.load(videoId: "w", position: 0, id: 2)])
        #expect(controller.video?.id == "w")
    }

    @Test("When the same video is loaded twice, the second load decides")
    func overlappingLoads() async {
        let controller = makeController()
        _ = await controller.connect(to: "Den") { FakeSession(losesCommands: true, deliveredCommands: 1) }
        controller.load(video)
        #expect(await !controller.handOver(video, position: 5))
        #expect(controller.video == nil)
        #expect(controller.message != nil)
    }

    @Test("Commands for another TV don't wait for the previous one's")
    func separatesQueues() async {
        let controller = makeController()
        _ = await controller.connect(to: "Den") { FakeSession() }
        controller.load(video)
        _ = await controller.connect(to: "Attic") { FakeSession() }
        #expect(controller.lastSend == nil)
    }

    @Test("A session that ends while connecting doesn't count as connected")
    func endsWhileConnecting() async {
        let controller = makeController()
        #expect(await !controller.connect(to: "Den") { FakeSession(endsWhileConnecting: true) })
        #expect(controller.phase == .disconnected)
        #expect(controller.message == "Couldn't connect to Den.")
    }

    @Test("The position advances only while playing, and not past the end")
    func derivesPosition() async {
        let controller = makeController()
        let session = FakeSession()
        _ = await controller.connect(to: "Den") { session }
        controller.load(video)
        session.continuation.yield(.status(RemoteStatus(videoId: "v", state: .playing, position: 50, duration: 100)))
        await waitUntil { controller.status?.state == .playing }
        #expect(abs(controller.position(at: Date().addingTimeInterval(10)) - 60) < 1)
        #expect(controller.position(at: Date().addingTimeInterval(1000)) == 100)
        controller.togglePlayback()
        #expect(abs(controller.position(at: Date().addingTimeInterval(1000)) - 50) < 1)
    }

    @Test("Forgets the phone's video once the TV plays another one")
    func tvMovesOn() async {
        let controller = makeController()
        let session = FakeSession()
        _ = await controller.connect(to: "Den") { session }
        controller.load(video)
        session.continuation.yield(.status(RemoteStatus(videoId: "w", state: .playing, position: 0, duration: nil)))
        await waitUntil { controller.video == nil }
        #expect(controller.status?.duration == nil)
    }

    @Test("Explains a failed connection and a lost one")
    func reportsProblems() async {
        let controller = makeController()
        #expect(await !controller.connect(to: "Den") { FakeSession(fails: true) })
        #expect(controller.phase == .disconnected)
        #expect(controller.message == "Den is no longer linked. Link it again with a new code.")

        let session = FakeSession()
        #expect(await controller.connect(to: "Den") { session })
        #expect(controller.message == nil)
        session.continuation.yield(.disconnected)
        await waitUntil { controller.phase == .disconnected }
        #expect(controller.message == "Disconnected from Den.")
    }

    @Test("Offers the TV's YouTube app for a video that failed")
    func offersYouTubeApp() async {
        let controller = makeController()
        let direct = FakeSession()
        let youTube = FakeSession()
        let connected = await controller.connect(
            to: "Den", youTubeApp: { await controller.connect(to: "Den") { youTube } }, makeSession: { direct })
        #expect(connected)
        controller.load(video, position: 7)
        direct.continuation.yield(.loadFailed(id: 1))
        await waitUntil { controller.failedVideo != nil }
        #expect(controller.isConnected)
        #expect(controller.message != nil)

        await controller.playFailedVideoInYouTubeApp()
        await controller.lastSend?.value
        #expect(await youTube.commands == [.load(videoId: "v", position: 7, id: 2)])
        #expect(controller.failedVideo == nil)
        #expect(controller.message == nil)
    }

    @Test("The YouTube app can be tried again after it couldn't be reached")
    func retriesYouTubeApp() async {
        let controller = makeController()
        let direct = FakeSession()
        let youTube = FakeSession()
        var attempts = 0
        _ = await controller.connect(
            to: "Den",
            youTubeApp: {
                attempts += 1
                let fails = attempts == 1
                return await controller.connect(to: "Den") { fails ? FakeSession(fails: true) : youTube }
            }, makeSession: { direct })
        controller.load(video, position: 7)
        direct.continuation.yield(.loadFailed(id: 1))
        await waitUntil { controller.failedVideo != nil }
        await controller.playFailedVideoInYouTubeApp()
        #expect(controller.failedVideo == video)
        #expect(controller.message != nil)
        await controller.playFailedVideoInYouTubeApp()
        await controller.lastSend?.value
        #expect(await youTube.commands == [.load(videoId: "v", position: 7, id: 2)])
    }

    @Test("A failed video resumes where it got to, and one that was replaced doesn't count")
    func failureDetails() async {
        let controller = makeController()
        let direct = FakeSession()
        let youTube = FakeSession()
        _ = await controller.connect(
            to: "Den", youTubeApp: { await controller.connect(to: "Den") { youTube } }, makeSession: { direct })
        controller.load(video)
        controller.load(video, position: 7)
        direct.continuation.yield(.loadFailed(id: 1))
        direct.continuation.yield(.status(RemoteStatus(videoId: "v", state: .paused, position: 50, duration: nil)))
        await waitUntil { controller.status?.position == 50 }
        #expect(controller.video == video)

        direct.continuation.yield(.loadFailed(id: 2))
        await waitUntil { controller.failedVideo != nil }
        await controller.playFailedVideoInYouTubeApp()
        await controller.lastSend?.value
        #expect(await youTube.commands == [.load(videoId: "v", position: 50, id: 3)])
    }

    @Test("Cancelling also cancels a session that is still being prepared")
    func cancelsPreparation() async {
        let controller = makeController()
        let (started, continuation) = AsyncStream<Void>.makeStream()
        let connecting = Task {
            await controller.connect(to: "Den") {
                continuation.yield()
                // Never ends by itself.
                for await _ in AsyncStream<Never>.makeStream().stream {}
                try Task.checkCancellation()
                return FakeSession()
            }
        }
        for await _ in started { break }
        controller.disconnect()
        #expect(await !connecting.value)
        #expect(controller.message == nil)
    }

    @Test("Cancelling an attempt keeps it from connecting later")
    func cancels() async {
        let controller = makeController()
        let session = FakeSession()
        let connected = await controller.connect(to: "Den") {
            await controller.disconnect()
            return session
        }
        #expect(!connected)
        #expect(controller.phase == .disconnected)
        #expect(controller.message == nil)
    }

    @Test("Linked TVs are remembered once each, until forgotten")
    func remembersTVs() async throws {
        let controller = makeController()
        let tv = try #require(await controller.pair(code: "123"))
        _ = await controller.pair(code: "123")
        #expect(makeController().pairedTVs == [tv])
        #expect(store.deviceId() == store.deviceId())

        #expect(await controller.pair(code: "999") == nil)
        #expect(controller.message != nil)
        controller.forget(tv)
        #expect(makeController().pairedTVs.isEmpty)
    }
}
