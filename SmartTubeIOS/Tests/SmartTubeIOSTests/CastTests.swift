// swiftlint:disable file_length
import Foundation
import Testing

@testable import SmartTubeIOSCore

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private typealias Namespace = CastMessage.Namespace

/// Sleeps until cancelled, so that timeouts never fire.
private let never: @Sendable (Duration) async throws -> Void = { _ in
    let (stream, continuation) = AsyncStream<Never>.makeStream()
    for await _ in stream {}
    continuation.finish()
    try Task.checkCancellation()
}

// MARK: - Messages

@Suite("Cast messages")
struct CastMessageTests {

    @Test("Uses the wire format of the Cast protocol")
    func encodes() {
        let message = CastMessage(source: "s", destination: "d", namespace: "n", text: "é")
        #expect(
            Array(message.framed()) == [
                0, 0, 0, 17, 8, 0, 18, 1, 115, 26, 1, 100, 34, 1, 110, 40, 0, 50, 2, 0xC3, 0xA9,
            ])
    }

    @Test("Reads back what it writes, including lengths over one byte, and skips unknown fields")
    func roundTrips() {
        let message = CastMessage(
            to: "x", Namespace.media, ["type": "LOAD", "text": String(repeating: "a", count: 300)])
        var frame = message.framed()
        #expect(CastMessage.length(from: frame.prefix(4)) == frame.count - 4)
        // Field 9: varint 300. Field 10: 4 fixed bytes.
        frame.append(contentsOf: [9 << 3, 0xAC, 2, 10 << 3 | 5, 1, 2, 3, 4])
        #expect(CastMessage(body: frame.dropFirst(4)) == message)
    }

    @Test("Rejects malformed input")
    func rejects() {
        let body = CastMessage(Namespace.media, [:]).framed().dropFirst(4)
        #expect(CastMessage(body: body.dropLast()) == nil)
        #expect(CastMessage(body: Data([18, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x7F])) == nil)
        #expect(CastMessage(body: Data()) == nil)
        #expect(CastMessage.length(from: Data([0, 0, 0, 0])) == nil)
        #expect(CastMessage.length(from: Data([0, 2, 0, 0])) == nil)
        #expect(CastMessage.length(from: Data([0, 0, 1])) == nil)
    }
}

// MARK: - Relay

@Suite("Cast relay")
struct CastRelayTests {

    private static let variantPlaylist = """
        #EXTM3U
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",NAME="x",URI="https://manifest.googlevideo.com/audio.m3u8"
        #EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="vtt",NAME="en",URI="https://manifest.googlevideo.com/en.m3u8"
        #EXT-X-STREAM-INF:BANDWIDTH=1,CODECS="avc1.4D401E,mp4a.40.2",RESOLUTION=640x360,AUDIO="a",SUBTITLES="vtt"
        https://manifest.googlevideo.com/360.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=2,CODECS="vp09.00.40.08,mp4a.40.2",RESOLUTION=1920x1080
        https://manifest.googlevideo.com/vp9.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=3,CODECS="avc1.640033,mp4a.40.2",RESOLUTION=2560x1440
        https://manifest.googlevideo.com/1440.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=4,CODECS="avc1.4D401E,mp4a.40.2",RESOLUTION=640x360,YT-EXT-AUDIO-CONTENT-ID="de.3"
        https://manifest.googlevideo.com/dubbed.m3u8
        """

    private static func stream(_ url: String = "https://manifest.googlevideo.com/master.m3u8") throws -> CastStream {
        CastStream(
            title: "T", artworkURL: nil, isLive: false, playlistURL: try #require(URL(string: url)), userAgent: "UA")
    }

    /// A relay in front of a server that has `files` by last path component and echoes the range asked for.
    private static func relay(_ files: [String: String]) -> CastRelay {
        CastRelay(secret: "key") { request in
            let url = try #require(request.url)
            #expect(request.value(forHTTPHeaderField: "User-Agent") == "UA")
            let range = request.value(forHTTPHeaderField: "Range")
            let file = files[url.lastPathComponent]
            let response = HTTPURLResponse(
                url: url, statusCode: file == nil ? 403 : range == nil ? 200 : 206, httpVersion: nil,
                headerFields: ["Content-Type": "video/mp2t", "Content-Range": range ?? ""])
            return (Data((file ?? "").utf8), try #require(response))
        }
    }

    private func text(_ response: CastRelay.Response) -> String { String(bytes: response.body, encoding: .utf8) ?? "" }

    @Test("Keeps only what every Cast device plays, and routes it through the phone")
    func rewritesVariants() throws {
        let base = try #require(URL(string: "https://manifest.googlevideo.com/master.m3u8"))
        let playlist = CastPlaylist.rewritten(Self.variantPlaylist, baseURL: base) { "\($1)!\($0.lastPathComponent)" }
        #expect(
            playlist == """
                #EXTM3U
                #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",NAME="x",URI="playlist!audio.m3u8"
                #EXT-X-STREAM-INF:BANDWIDTH=1,CODECS="avc1.4D401E,mp4a.40.2",RESOLUTION=640x360,AUDIO="a"
                playlist!360.m3u8

                """)
        #expect(CastPlaylist.rewritten("<html>", baseURL: base) { "\($0)\($1)" } == nil)
        let onlyVP9 = "#EXTM3U\n#EXT-X-STREAM-INF:CODECS=\"vp09\"\nx.m3u8"
        #expect(CastPlaylist.rewritten(onlyVP9, baseURL: base) { "\($0)\($1)" } == nil)
    }

    @Test("Reads playlists with Windows line endings, and attributes in any order")
    func toleratesVariations() throws {
        let base = try #require(URL(string: "https://manifest.googlevideo.com/master.m3u8"))
        let variants = [
            "#EXTM3U",
            #"#EXT-X-STREAM-INF:SUBTITLES="vtt",CODECS="avc1.4D401E""#, "original",
            #"#EXT-X-STREAM-INF:CODECS="avc1.4D401E",YT-EXT-AUDIO-CONTENT-ID="de.3""#, "dubbed",
        ].joined(separator: "\r\n")
        let playlist = CastPlaylist.rewritten(variants, baseURL: base) { url, _ in url.lastPathComponent }
        #expect(playlist == "#EXTM3U\n#EXT-X-STREAM-INF:CODECS=\"avc1.4D401E\"\noriginal\n")

        let bare = "#EXTM3U\nhttps://a/sq/7/len/5005/x\nhttps://a/sq/8/len/3000/x"
        let windows = bare.replacingOccurrences(of: "\n", with: "\r\n")
        #expect(addHLSSegmentDurations(to: windows) == addHLSSegmentDurations(to: bare))
    }

    @Test("Recognizes the original audio by its name too, unless it is dubbed")
    func readsAudioNames() throws {
        let base = try #require(URL(string: "https://manifest.googlevideo.com/master.m3u8"))
        let playlist = """
            #EXTM3U
            #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",NAME="German",DEFAULT=YES,URI="de"
            #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",NAME="French (original) dubbed-auto",DEFAULT=NO,URI="fr"
            #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",NAME="English - original",DEFAULT=NO,URI="en"
            #EXT-X-STREAM-INF:CODECS="avc1.4D401E",AUDIO="a"
            v
            """
        let result = try #require(CastPlaylist.rewritten(playlist, baseURL: base) { url, _ in url.lastPathComponent })
        let audio = result.split(separator: "\n").filter { $0.contains("TYPE=AUDIO") }
        #expect(audio.map { extractQuotedHLSAttribute("URI", from: String($0)) } == ["en"])
    }

    @Test("Only fetches from YouTube's video servers, also after a redirect")
    func restrictsHosts() throws {
        func isAllowed(_ url: String) throws -> Bool { CastRelay.isYouTube(try #require(URL(string: url))) }
        #expect(try isAllowed("https://rr1.googlevideo.com/x"))
        #expect(try !isAllowed("http://rr1.googlevideo.com/x"))
        #expect(try !isAllowed("https://googlevideo.com.example.com/x"))
        #expect(try !isAllowed("https://192.168.1.1/x"))
    }

    @Test("Leaves out what the first Chromecasts can't decode")
    func limitsLevelAndFrameRate() throws {
        func plays(_ attributes: String) -> Bool {
            let playlist = "#EXTM3U\n#EXT-X-STREAM-INF:\(attributes)\nhttps://a.googlevideo.com/x"
            guard let base = URL(string: "https://a.googlevideo.com/") else { return false }
            return CastPlaylist.rewritten(playlist, baseURL: base) { url, _ in url.path } != nil
        }
        #expect(plays(#"CODECS="mp4a.40.2,avc1.640028",RESOLUTION=1920x1080,FRAME-RATE=30"#))
        #expect(plays(#"CODECS="avc1.4D4020,mp4a.40.2",RESOLUTION=1280x720,FRAME-RATE=60"#))
        #expect(!plays(#"CODECS="avc1.64002A,mp4a.40.2",RESOLUTION=1920x1080,FRAME-RATE=30"#))
        #expect(!plays(#"CODECS="avc1.640028,mp4a.40.2",RESOLUTION=1920x1080,FRAME-RATE=60"#))
    }

    @Test("Keeps the original audio of every group and makes it the default")
    func keepsOriginalAudio() throws {
        func rendition(_ group: String, _ name: String, _ tags: String, isDefault: Bool) -> String {
            "#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"\(group)\",NAME=\"\(name)\",DEFAULT=\(isDefault ? "YES" : "NO"),"
                + "YT-EXT-XTAGS=\"\(Data(tags.utf8).base64EncodedString())\",URI=\"\(name)\""
        }
        let lines = [
            "#EXTM3U",
            rendition("a", "de", "acont dubbed-auto", isDefault: true),
            rendition("a", "en", "acont original", isDefault: false),
            rendition("b", "en2", "", isDefault: true),
            rendition("b", "fr2", "", isDefault: false),
            #"#EXT-X-STREAM-INF:CODECS="avc1.4D401E",AUDIO="a""#, "v",
        ]
        let base = try #require(URL(string: "https://a.googlevideo.com/"))
        let playlist = try #require(
            CastPlaylist.rewritten(lines.joined(separator: "\n"), baseURL: base) { url, _ in url.lastPathComponent })
        let audio = playlist.split(separator: "\n").map(String.init).filter { $0.contains("TYPE=AUDIO") }
        #expect(audio.map { extractQuotedHLSAttribute("NAME", from: $0) } == ["en", "en2"])
        #expect(audio.allSatisfy { $0.contains("DEFAULT=YES") })
    }

    @Test("Leaves out variants that only have dubbed audio")
    func dropsDubbedVariants() throws {
        let dubbed = #"#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",NAME="de dubbed-auto",DEFAULT=YES,URI="de""#
        let original = #"#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="b",NAME="en",DEFAULT=YES,URI="en""#
        func variant(_ group: String) -> [String] {
            [#"#EXT-X-STREAM-INF:CODECS="avc1.4D401E",AUDIO="\#(group)""#, "video-\(group)"]
        }
        let base = try #require(URL(string: "https://a.googlevideo.com/"))
        func rewritten(_ lines: [String]) -> String? {
            CastPlaylist.rewritten((["#EXTM3U"] + lines).joined(separator: "\n"), baseURL: base) { url, _ in
                url.lastPathComponent
            }
        }
        #expect(rewritten([dubbed] + variant("a")) == nil)
        let playlist = try #require(rewritten([dubbed, original] + variant("a") + variant("b")))
        #expect(!playlist.contains("dubbed"))
        #expect(!playlist.contains("video-a"))
        #expect(playlist.contains("video-b"))
    }

    @Test("Adds the durations that YouTube leaves out, and keeps live playlists open")
    func addsDurations() {
        let bare = "#EXTM3U\nhttps://a/sq/7/len/5005/x\nhttps://a/sq/8/len/3000/x"
        let segments = "#EXTINF:5.005000,\nhttps://a/sq/7/len/5005/x\n#EXTINF:3.000000,\nhttps://a/sq/8/len/3000/x"
        let head = "#EXTM3U\n#EXT-X-TARGETDURATION:6\n#EXT-X-VERSION:3\n#EXT-X-MEDIA-SEQUENCE:"
        #expect(addHLSSegmentDurations(to: bare) == "\(head)0\n\(segments)\n#EXT-X-ENDLIST")
        #expect(addHLSSegmentDurations(to: bare, isLive: true) == "\(head)7\n\(segments)")

        let complete = "#EXTM3U\n#EXTINF:5,\nx"
        #expect(addHLSSegmentDurations(to: complete) == complete)
        #expect(addHLSSegmentDurations(to: Self.variantPlaylist) == Self.variantPlaylist)
    }

    @Test("The TV can follow the addresses down to a segment")
    func servesChain() async throws {
        let relay = Self.relay([
            "master.m3u8": Self.variantPlaylist,
            "360.m3u8": "#EXTM3U\n#EXT-X-MAP:URI=\"init.mp4\"\n#EXTINF:5,\nseg.ts\n",
            "seg.ts": "data",
        ])
        let url = try await relay.open(Self.stream(), host: "10.0.0.2:80")
        #expect(url.host == "10.0.0.2")

        let variants = await relay.respond(toHead: "GET \(url.path) HTTP/1.1\r\nHost: x")
        #expect(variants.headers["Access-Control-Allow-Origin"] == "*")
        let variant = try #require(text(variants).split(separator: "\n").last.flatMap { URL(string: String($0)) })
        let media = await relay.respond(toHead: "GET \(variant.path) HTTP/1.1")
        let segment = try #require(text(media).split(separator: "\n").last.flatMap { URL(string: String($0)) })

        let part = await relay.respond(toHead: "GET \(segment.path) HTTP/1.1\r\nRANGE: bytes=0-3\r\nHost: x")
        #expect(part.status == 206)
        #expect(part.headers["Content-Range"] == "bytes=0-3")
        #expect(part.headers["Content-Length"] == "4")
        #expect(text(part) == "data")
        #expect(await relay.respond(toHead: "HEAD \(segment.path) HTTP/1.1").body.isEmpty)
        #expect(await relay.respond(toHead: "OPTIONS \(segment.path) HTTP/1.1").status == 204)
    }

    @Test("Refuses streams without a playable variant and addresses it didn't make")
    func refuses() async throws {
        let relay = Self.relay(["bad.m3u8": "#EXTM3U\n#EXT-X-STREAM-INF:CODECS=\"av01\"\nx.m3u8", "x": "secret"])
        await #expect(throws: CastError.noPlayableStream) {
            try await relay.open(Self.stream("https://manifest.googlevideo.com/bad.m3u8"), host: "h")
        }
        func status(_ target: String, secret: String = "key") async -> Int {
            let encoded = Data(target.utf8).base64EncodedString()
            return await relay.respond(toHead: "GET /\(secret)/s/\(encoded) HTTP/1.1").status
        }
        #expect(await status("https://r1.googlevideo.com/x") == 200)
        #expect(await status("https://r1.googlevideo.com/x", secret: "guess") == 404)
        #expect(await status("https://example.com/x") == 404)
        #expect(await status("https://evilgooglevideo.com/x") == 404)
        #expect(await status("http://r1.googlevideo.com/x") == 404)
        #expect(await relay.respond(toHead: "nonsense").status == 400)
        #expect(await relay.respond(toHead: "POST / HTTP/1.1").status == 405)
    }
}

// MARK: - Session

/// A Cast device that starts the asked-for app and leaves the rest to the test.
private actor FakeDevice: CastChannel {
    private struct Waiter {
        let entry: String
        let count: Int
        let continuation: CheckedContinuation<Void, Never>
    }

    private(set) var log: [String] = []
    private var continuation: AsyncStream<CastMessage>.Continuation?
    private let launches: Bool
    private var waiters: [Waiter] = []

    init(launches: Bool = true) { self.launches = launches }

    func open() -> AsyncStream<CastMessage> {
        let (stream, continuation) = AsyncStream<CastMessage>.makeStream()
        self.continuation = continuation
        return stream
    }

    func localHost() -> String? { "10.0.0.2" }

    func close() {
        log.append("close")
        continuation?.finish()
    }

    func send(_ message: CastMessage) {
        let payload = message.payload
        let entry = "\(message.destination) \(message.type)"
        log.append(entry)
        waiters.removeAll { waiter in
            guard waiter.entry == entry, count(of: entry) >= waiter.count else { return false }
            waiter.continuation.resume()
            return true
        }
        switch message.type {
        case "GET_STATUS" where message.namespace == Namespace.receiver:
            receive(Namespace.receiver, ["type": "RECEIVER_STATUS", "status": [:] as [String: Any]])
        case "LAUNCH":
            guard launches, let id = payload["appId"] as? String else {
                return receive(Namespace.receiver, ["type": "LAUNCH_ERROR"])
            }
            receive(
                Namespace.receiver,
                [
                    "type": "RECEIVER_STATUS",
                    "status": [
                        "applications": [["appId": id, "sessionId": "s", "transportId": "app"]],
                        "volume": ["level": 0.4],
                    ] as [String: Any],
                ])
        case "getMdxSessionStatus":
            receive(Namespace.youTube, ["type": "mdxSessionStatus", "data": ["screenId": "screen"]])
        default: break
        }
    }

    func receive(_ namespace: String, _ payload: [String: Any]) {
        var message = CastMessage(to: CastMessage.senderID, namespace, payload)
        message.source = "app"
        continuation?.yield(message)
    }

    func receiveMedia(
        _ type: String, request: Int = 0, session: Int = 1, state: String = "PLAYING", at time: Double = 0,
        idleReason: String = "ERROR"
    ) {
        receive(
            Namespace.media,
            [
                "type": type, "requestId": request,
                "status": [
                    [
                        "mediaSessionId": session, "playerState": state, "currentTime": time,
                        "idleReason": state == "IDLE" ? idleReason : "", "media": ["duration": 100],
                    ] as [String: Any]
                ],
            ])
    }

    func waitFor(_ entry: String, count: Int = 1) async {
        guard self.count(of: entry) < count else { return }
        await withCheckedContinuation { waiters.append(Waiter(entry: entry, count: count, continuation: $0)) }
    }

    private func count(of entry: String) -> Int { log.filter { $0 == entry }.count }
}

/// A device that accepts the connection and never says anything.
private actor SilentDevice: CastChannel {
    private let messages = AsyncStream<CastMessage>.makeStream()

    func open() -> AsyncStream<CastMessage> { messages.stream }
    func send(_ message: CastMessage) {}
    func close() { messages.continuation.finish() }
    func localHost() -> String? { nil }
}

private struct FakeSource: CastStreamSource, CastMediaServer {
    func streams(for videoId: String) -> [@Sendable () async throws -> CastStream] {
        // The server refuses the first one of "second".
        let titles = videoId == "second" ? ["refused", videoId] : videoId == "two" ? ["one", videoId] : [videoId]
        return titles.map { title in { try stream(title) } }
    }

    private func stream(_ videoId: String) throws -> CastStream {
        guard videoId != "bad", let url = URL(string: "https://manifest.googlevideo.com/\(videoId)") else {
            throw CastError.noPlayableStream
        }
        return CastStream(title: videoId, artworkURL: nil, isLive: false, playlistURL: url, userAgent: "UA")
    }

    func serve(_ stream: CastStream, host: String) throws -> URL {
        guard stream.title != "refused" else { throw CastError.noPlayableStream }
        return try #require(URL(string: "http://\(host)/\(stream.title)"))
    }

    func rest() {}
    func stop() {}
}

@Suite("Cast session")
struct CastSessionTests {

    private func makeSession(_ device: FakeDevice) -> CastSession {
        CastSession(channel: device, source: FakeSource(), server: FakeSource(), sleep: never)
    }

    @Test("Starts the player, loads a video, and controls it")
    func plays() async throws {
        let device = FakeDevice()
        let session = makeSession(device)
        try await session.connect()
        var events = session.events.makeAsyncIterator()
        #expect(await events.next() == .volume(40))

        await session.send(.pause)  // Nothing to pause yet.
        await session.send(.load(videoId: "v", position: 5))
        // The first request was LAUNCH, so LOAD is the second. Status 9 is about something older.
        await device.receiveMedia("MEDIA_STATUS", session: 9, at: 77)
        await device.receiveMedia("MEDIA_STATUS", request: 2, at: 5)
        #expect(
            await events.next() == .status(RemoteStatus(videoId: "v", state: .playing, position: 5, duration: 100)))
        await session.send(.pause)
        await session.send(.stop)
        #expect(
            await device.log == [
                "receiver-0 CONNECT", "receiver-0 LAUNCH", "app CONNECT", "app LOAD", "app PAUSE", "receiver-0 STOP",
            ])

        await session.disconnect()
        #expect(await events.next() == .disconnected)
        #expect(await events.next() == nil)
    }

    @Test("Reports videos that can't be found or played, and stays connected")
    func reportsLoadFailures() async throws {
        let device = FakeDevice()
        let session = makeSession(device)
        try await session.connect()
        var events = session.events.makeAsyncIterator()
        _ = await events.next()

        await session.send(.load(videoId: "bad", position: 0, id: 1))
        #expect(await events.next() == .loadFailed(id: 1))
        await session.send(.load(videoId: "v", position: 0, id: 2))
        await device.receive(Namespace.media, ["type": "LOAD_FAILED", "requestId": 2])
        #expect(await events.next() == .loadFailed(id: 2))
        #expect(await !session.waitForStart())
        await session.send(.load(videoId: "w", position: 0, id: 3))
        await device.receiveMedia("MEDIA_STATUS", request: 3, session: 2, state: "IDLE")
        #expect(await events.next() == .loadFailed(id: 3))
        await session.disconnect()
    }

    @Test("Tries the next stream when the first one isn't playable")
    func triesNextStream() async throws {
        let device = FakeDevice()
        let session = makeSession(device)
        try await session.connect()
        #expect(await session.send(.load(videoId: "second", position: 0)))
        #expect(await device.log.last == "app LOAD")
        #expect(await !session.send(.load(videoId: "bad", position: 0)))
        await session.disconnect()
    }

    @Test("Tries the next stream when the device can't play the first one", arguments: [false, true])
    func triesNextStreamAfterError(whileBuffering: Bool) async throws {
        let device = FakeDevice()
        let session = makeSession(device)
        try await session.connect()
        var events = session.events.makeAsyncIterator()
        _ = await events.next()
        await session.send(.load(videoId: "two", position: 5, id: 1))
        await session.send(.pause)
        let start = Task { await session.waitForStart() }
        if whileBuffering {
            await device.receiveMedia("MEDIA_STATUS", request: 2, state: "IDLE")
        } else {
            await device.receive(Namespace.media, ["type": "LOAD_FAILED", "requestId": 2])
        }
        await device.waitFor("app LOAD", count: 2)
        await device.receiveMedia("MEDIA_STATUS", request: 3, session: 2, at: 5)
        #expect(
            await events.next() == .status(RemoteStatus(videoId: "two", state: .playing, position: 5, duration: 100)))
        #expect(await start.value)
        await device.waitFor("app PAUSE")

        // Later on, an error is final.
        await device.receiveMedia("MEDIA_STATUS", session: 2, state: "IDLE")
        #expect(await events.next() == .loadFailed(id: 1))
        await session.disconnect()
    }

    @Test("A video that someone stops before it plays hasn't started", arguments: ["CANCELLED", "INTERRUPTED"])
    func cancelledStart(reason: String) async throws {
        let device = FakeDevice()
        let session = makeSession(device)
        try await session.connect()
        var events = session.events.makeAsyncIterator()
        _ = await events.next()
        await session.send(.load(videoId: "v", position: 0, id: 1))
        await device.receiveMedia("MEDIA_STATUS", request: 2, state: "IDLE", idleReason: reason)
        #expect(await events.next() == .loadFailed(id: 1))
        #expect(await !session.waitForStart())
        await session.disconnect()
    }

    @Test("Nothing plays once a video has ended")
    func reportsEnd() async throws {
        let device = FakeDevice()
        let session = makeSession(device)
        try await session.connect()
        var events = session.events.makeAsyncIterator()
        _ = await events.next()
        await session.send(.load(videoId: "v", position: 0))
        await device.receiveMedia("MEDIA_STATUS", request: 2, state: "IDLE", at: 100, idleReason: "FINISHED")
        #expect(
            await events.next() == .status(RemoteStatus(videoId: "v", state: .idle, position: 100, duration: 100)))
        #expect(await events.next() == .nothingPlaying)
        await session.send(.play)
        #expect(await !device.log.contains("app PLAY"))
        await session.disconnect()
    }

    @Test("A video that never starts counts as failed, and is stopped if it starts after all")
    func loadTimesOut() async throws {
        let device = FakeDevice()
        let session = CastSession(channel: device, source: FakeSource(), server: FakeSource()) { duration in
            if duration != CastSession.loadTimeout { try await never(duration) }
        }
        try await session.connect()
        var events = session.events.makeAsyncIterator()
        _ = await events.next()
        await session.send(.load(videoId: "v", position: 0, id: 1))
        #expect(await events.next() == .loadFailed(id: 1))
        await device.receiveMedia("MEDIA_STATUS", request: 2)
        await device.waitFor("app STOP")
        await session.disconnect()
    }

    @Test("A video that only buffers hasn't started, and counts as failed in the end")
    func bufferingTimesOut() async throws {
        let device = FakeDevice()
        let (timeout, passTimeout) = AsyncStream<Void>.makeStream()
        let session = CastSession(channel: device, source: FakeSource(), server: FakeSource()) { duration in
            guard duration == CastSession.loadTimeout else { return try await never(duration) }
            for await _ in timeout { break }
        }
        try await session.connect()
        var events = session.events.makeAsyncIterator()
        _ = await events.next()
        await session.send(.load(videoId: "v", position: 0, id: 1))
        let start = Task { await session.waitForStart() }
        await device.receiveMedia("MEDIA_STATUS", request: 2, state: "BUFFERING")
        #expect(
            await events.next() == .status(RemoteStatus(videoId: "v", state: .buffering, position: 0, duration: 100)))
        passTimeout.yield()
        #expect(await events.next() == .loadFailed(id: 1))
        #expect(await !start.value)
        #expect(await device.log.last == "app STOP")
        await session.disconnect()
    }

    @Test("A video has started once it plays")
    func reportsStart() async throws {
        let device = FakeDevice()
        let session = makeSession(device)
        try await session.connect()
        await session.send(.load(videoId: "v", position: 0))
        let start = Task { await session.waitForStart() }
        await device.receiveMedia("MEDIA_STATUS", request: 2, state: "BUFFERING")
        await device.receiveMedia("MEDIA_STATUS")
        #expect(await start.value)
        #expect(await session.waitForStart())
        await session.disconnect()
    }

    @Test("Ignores times that make no sense")
    func ignoresInvalidTimes() {
        func status(_ time: Double) -> RemoteStatus { RemoteStatus(state: .playing, position: time, duration: time) }
        for time in [1e100, -1, .nan, .infinity] {
            #expect(status(time) == RemoteStatus(state: .playing, position: 0, duration: nil))
        }
        #expect(status(5).duration == 5)
    }

    @Test("Ignores a volume that makes no sense")
    func ignoresInvalidVolume() {
        func volume(_ level: Double) -> Int? {
            CastReceiverStatus(
                CastMessage(
                    Namespace.receiver, ["type": "RECEIVER_STATUS", "status": ["volume": ["level": level]]]),
                appID: "")?.volume
        }
        #expect(volume(0.5) == 50)
        #expect(volume(1e100) == nil)
        #expect(volume(-1) == nil)
    }

    @Test("Commands given while a video loads take effect once it has")
    func queuesCommands() async throws {
        let device = FakeDevice()
        let session = makeSession(device)
        try await session.connect()
        await session.send(.load(videoId: "v", position: 0))
        await session.send(.pause)
        await session.send(.seek(30))
        #expect(await device.log.last == "app LOAD")
        await device.receiveMedia("MEDIA_STATUS", request: 2)
        await device.waitFor("app SEEK")
        #expect(await device.log.suffix(2) == ["app PAUSE", "app SEEK"])
        await session.disconnect()
    }

    @Test("Another video stops the current one first, and ignores the answer about one still loading")
    func replacesVideo() async throws {
        let device = FakeDevice()
        let session = makeSession(device)
        try await session.connect()
        var events = session.events.makeAsyncIterator()
        _ = await events.next()

        await session.send(.load(videoId: "v", position: 0))  // Request 2.
        await session.send(.pause)
        await session.send(.load(videoId: "w", position: 0))  // Request 3.
        await device.receiveMedia("MEDIA_STATUS", request: 2, session: 1, at: 1)
        await device.waitFor("app STOP")
        // The STOP was request 4.
        await device.receiveMedia("MEDIA_STATUS", request: 3, session: 2, at: 2)
        #expect(
            await events.next() == .status(RemoteStatus(videoId: "w", state: .playing, position: 2, duration: 100)))
        #expect(await !device.log.contains("app PAUSE"))

        await session.send(.load(videoId: "bad", position: 0, id: 1))
        #expect(await events.next() == .loadFailed(id: 1))
        #expect(await device.log.last == "app STOP")
        await session.disconnect()
    }

    @Test("Ends when another app takes over the device")
    func endsWhenReplaced() async throws {
        let device = FakeDevice()
        let session = makeSession(device)
        try await session.connect()
        await device.receive(Namespace.receiver, ["type": "RECEIVER_STATUS", "status": [:] as [String: Any]])
        let events = await session.events.reduce(into: []) { $0.append($1) }
        #expect(events == [.volume(40), .disconnected])
    }

    @Test("Gives up when the app doesn't start")
    func launchFails() async {
        await #expect(throws: CastError.launchFailed) { try await makeSession(FakeDevice(launches: false)).connect() }
    }

    @Test("Notices a device that went silent")
    func noticesSilence() async throws {
        let device = FakeDevice()
        let session = CastSession(channel: device, source: FakeSource(), server: FakeSource()) { duration in
            // Only heartbeats pass quickly.
            if duration == CastSession.launchTimeout { try await never(duration) }
        }
        try await session.connect()
        let events = await session.events.reduce(into: []) { $0.append($1) }
        #expect(events.last == .disconnected)
        #expect(await device.log.filter { $0 == "receiver-0 PING" }.count == CastSession.maxMissedHeartbeats)
    }

    @Test("Answers heartbeats")
    func answersPing() async throws {
        let device = FakeDevice()
        let session = makeSession(device)
        try await session.connect()
        await device.receive(Namespace.heartbeat, ["type": "PING"])
        await device.waitFor("app PONG")
        await session.disconnect()
    }

    @Test("Starts the YouTube app and reads its screen ID")
    func readsScreenID() async throws {
        let device = FakeDevice()
        #expect(try await CastScreenIDReader.screenID(over: device, sleep: never) == "screen")
        #expect(
            await device.log == [
                "receiver-0 CONNECT", "receiver-0 GET_STATUS", "receiver-0 LAUNCH", "app CONNECT",
                "app getMdxSessionStatus", "close",
            ])
        await #expect(throws: CastError.launchFailed) {
            try await CastScreenIDReader.screenID(over: FakeDevice(launches: false), sleep: never)
        }
        await #expect(throws: CastError.timedOut) {
            try await CastScreenIDReader.screenID(over: SilentDevice()) { duration in
                // Only the timeout passes. An instant retry interval would loop without ever pausing.
                if duration != CastScreenIDReader.timeout { try await never(duration) }
            }
        }
    }
}
