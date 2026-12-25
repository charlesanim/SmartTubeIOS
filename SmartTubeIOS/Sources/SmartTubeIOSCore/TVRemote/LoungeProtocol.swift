import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - YouTube Lounge protocol
//
// The unofficial protocol behind "Link with TV code" in YouTube's TV app, SmartTube and
// other YouTube clients for TVs. Requests are form-encoded; the event channel answers with
// `<byte length>\n<JSON array>` chunks of `[index, ["event", payload]]` messages.

/// A TV linked with a code. `screenId` identifies its app for good; tokens derive from it.
public struct PairedTV: Codable, Sendable, Identifiable, Equatable {
    public var id: String { screenId }
    public let screenId: String
    public let name: String

    public init(screenId: String, name: String) {
        self.screenId = screenId
        self.name = name
    }
}

public enum LoungeError: Error, Equatable {
    case http(Int)
    case malformedResponse
    /// The TV rejected the code, or no longer knows this phone.
    case notPaired
}

// MARK: - Messages

struct LoungeMessage: Equatable {
    let index: Int
    let name: String
    /// The payload of an ordinary event. The protocol sends every value as a string.
    var fields: [String: String] = [:]
    /// The bare string argument of the session messages "c" and "S".
    var argument: String?

    init(index: Int, name: String, fields: [String: String] = [:], argument: String? = nil) {
        self.index = index
        self.name = name
        self.fields = fields
        self.argument = argument
    }

    init?(json: Any) {
        guard let message = json as? [Any], message.count > 1,
            let index = (message[0] as? NSNumber)?.intValue,
            let body = message[1] as? [Any], let name = body.first as? String
        else { return nil }
        self.init(index: index, name: name)
        guard body.count > 1 else { return }
        argument = body[1] as? String
        fields = (body[1] as? [String: Any] ?? [:]).compactMapValues { value in
            value as? String ?? (value as? NSNumber)?.stringValue
        }
    }

    /// What this message says about playback, or nil if it's about something else.
    var event: RemoteEvent? {
        switch name {
        case "nowPlaying":
            // Sent empty when nothing is playing.
            guard let videoId = fields["videoId"], !videoId.isEmpty else { return .nothingPlaying }
            return status(videoId: videoId)
        case "onStateChange":
            return status(videoId: nil)
        case "onVolumeChanged":
            return fields["volume"].flatMap(Int.init).map(RemoteEvent.volume)
        default:
            return nil
        }
    }

    private func status(videoId: String?) -> RemoteEvent? {
        guard let position = seconds("currentTime") else { return nil }
        let state: RemoteStatus.State =
            switch fields["state"] {
            case "1": .playing
            case "2": .paused
            case "3": .buffering
            default: .idle
            }
        let duration = seconds("duration").flatMap { $0 > 0 ? $0 : nil }
        return .status(RemoteStatus(videoId: videoId, state: state, position: position, duration: duration))
    }

    private func seconds(_ key: String) -> TimeInterval? {
        fields[key].flatMap(TimeInterval.init).flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
    }
}

/// Splits the event channel's bytes into messages as they arrive.
struct LoungeStreamParser {
    /// Longer than any real chunk; protects against a corrupt length.
    private static let maxChunkLength = 4 * 1024 * 1024

    private var line: [UInt8] = []
    private var chunk = Data()
    private var remaining = 0

    /// Feeds one byte. Returns messages when it completes a chunk.
    mutating func append(_ byte: UInt8) -> [LoungeMessage] {
        if remaining > 0 {
            chunk.append(byte)
            remaining -= 1
            guard remaining == 0 else { return [] }
            defer { chunk.removeAll() }
            let messages = (try? JSONSerialization.jsonObject(with: chunk)) as? [Any]
            return (messages ?? []).compactMap(LoungeMessage.init(json:))
        }
        guard byte == UInt8(ascii: "\n") else {
            line.append(byte)
            return []
        }
        // Anything but a number before a chunk is noise.
        let length = Int((String(bytes: line, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespaces))
        line.removeAll()
        if let length, (1...Self.maxChunkLength).contains(length) { remaining = length }
        return []
    }

    static func messages(in data: Data) -> [LoungeMessage] {
        var parser = LoungeStreamParser()
        return data.flatMap { parser.append($0) }
    }
}

// MARK: - Requests

enum LoungeRequest {

    static let commandTimeout: TimeInterval = 30
    /// The TV sends a keep-alive about every 30 s, so a full minute of silence is a dead connection.
    static let streamTimeout: TimeInterval = 60

    private static let base = "https://www.youtube.com/api/lounge/"

    /// Strips the spaces and dashes people copy along with a TV code.
    static func normalized(code: String) -> String { code.filter(\.isNumber) }

    static func screen(code: String) -> URLRequest {
        request("pairing/get_screen", query: [("pairing_code", normalized(code: code))])
    }

    static func token(screenId: String) -> URLRequest {
        request("pairing/get_lounge_token_batch", form: [("screen_ids", screenId)])
    }

    /// Opens a session. Everything travels in the query; the body stays empty.
    static func bind(token: String, device: LoungeDevice, requestId: Int) -> URLRequest {
        var request = request(
            "bc/bind", query: identity(token, device) + [("CVER", "1"), ("RID", String(requestId))])
        request.httpMethod = "POST"
        return request
    }

    /// Listens for events after `lastIndex`. The server keeps the response open.
    static func events(token: String, device: LoungeDevice, session: LoungeSessionID, lastIndex: Int) -> URLRequest {
        var request = request(
            "bc/bind",
            query: identity(token, device) + [
                ("RID", "rpc"), ("SID", session.sid), ("CI", "0"), ("AID", String(lastIndex)),
                ("gsessionid", session.gsessionid), ("TYPE", "xmlhttp"),
            ])
        request.timeoutInterval = streamTimeout
        return request
    }

    /// `offset` is how many commands this session has sent before.
    static func command(
        _ command: RemoteCommand, token: String, session: LoungeSessionID, requestId: Int, offset: Int
    ) -> URLRequest {
        let (name, arguments) = encoded(command)
        return request(
            "bc/bind",
            query: [
                ("CVER", "1"), ("RID", String(requestId)), ("SID", session.sid), ("VER", "8"),
                ("gsessionid", session.gsessionid), ("loungeIdToken", token),
            ],
            // Two underscores before "sc", one before arguments. The TV silently ignores anything else.
            form: [("count", "1"), ("ofs", String(offset)), ("req0__sc", name)]
                + arguments.map { ("req0_\($0.0)", $0.1) })
    }

    private static func encoded(_ command: RemoteCommand) -> (String, [(String, String)]) {
        switch command {
        case .load(let videoId, let position, _):
            (
                "setPlaylist",
                [
                    ("videoId", videoId), ("currentTime", String(Int(max(0, position)))),
                    ("currentIndex", "0"), ("videoIds", videoId),
                ]
            )
        case .play: ("play", [])
        case .pause: ("pause", [])
        case .seek(let position): ("seekTo", [("newTime", String(Int(max(0, position))))])
        case .setVolume(let volume): ("setVolume", [("volume", String(min(max(volume, 0), 100)))])
        case .stop: ("stopVideo", [])
        }
    }

    private static func identity(_ token: String, _ device: LoungeDevice) -> [(String, String)] {
        [
            ("device", "REMOTE_CONTROL"), ("id", device.id), ("name", device.name), ("app", "youtube-desktop"),
            ("loungeIdToken", token), ("VER", "8"),
        ]
    }

    private static func request(
        _ path: String, query: [(String, String)] = [], form: [(String, String)]? = nil
    ) -> URLRequest {
        let suffix = query.isEmpty ? "" : "?" + encode(query)
        guard let url = URL(string: base + path + suffix) else {
            preconditionFailure("Lounge URLs are percent-encoded, so they always parse")
        }
        var request = URLRequest(url: url, timeoutInterval: commandTimeout)
        request.setValue("https://www.youtube.com", forHTTPHeaderField: "Origin")
        request.setValue(InnerTubeClients.Web.userAgent, forHTTPHeaderField: "User-Agent")
        if let form {
            request.httpMethod = "POST"
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data(encode(form).utf8)
        }
        return request
    }

    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    private static func encode(_ pairs: [(String, String)]) -> String {
        pairs.map { "\($0.0)=\($0.1.addingPercentEncoding(withAllowedCharacters: unreserved) ?? "")" }
            .joined(separator: "&")
    }
}

/// How this phone introduces itself to the TV.
public struct LoungeDevice: Sendable, Equatable {
    /// Random and stable for this install.
    public let id: String
    /// Shown on the TV while connected.
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

struct LoungeSessionID: Equatable {
    let sid: String
    let gsessionid: String
}

// MARK: - Transport

/// Seam for the network, so tests can play the TV.
protocol LoungeTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (data: Data, status: Int)
    /// Returns once the headers are in; the bytes follow for as long as the server keeps going.
    func stream(_ request: URLRequest) async throws -> (bytes: AsyncThrowingStream<UInt8, any Error>, status: Int)
}

struct URLSessionLoungeTransport: LoungeTransport {
    private let session = URLSession(configuration: .ephemeral)

    func send(_ request: URLRequest) async throws -> (data: Data, status: Int) {
        let (data, response) = try await session.data(for: request)
        return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    func stream(_ request: URLRequest) async throws -> (bytes: AsyncThrowingStream<UInt8, any Error>, status: Int) {
        let (bytes, response) = try await session.bytes(for: request)
        let stream = AsyncThrowingStream<UInt8, any Error> { continuation in
            let task = Task {
                do {
                    for try await byte in bytes { continuation.yield(byte) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
        return (stream, (response as? HTTPURLResponse)?.statusCode ?? 0)
    }
}

// MARK: - Pairing

/// Links a TV by its code, and trades a linked TV's ID for the short-lived token a session needs.
public struct LoungePairing: Sendable {
    let transport: any LoungeTransport

    public init() { transport = URLSessionLoungeTransport() }
    init(transport: any LoungeTransport) { self.transport = transport }

    public func pair(code: String) async throws -> PairedTV {
        let json = try await json(for: LoungeRequest.screen(code: code))
        guard let screen = json["screen"] as? [String: Any], let id = screen["screenId"] as? String, !id.isEmpty
        else { throw LoungeError.notPaired }
        return PairedTV(screenId: id, name: screen["name"] as? String ?? "TV")
    }

    func token(for screenId: String) async throws -> String {
        let json = try await json(for: LoungeRequest.token(screenId: screenId))
        guard let screen = (json["screens"] as? [[String: Any]])?.first,
            let token = screen["loungeToken"] as? String, !token.isEmpty
        else { throw LoungeError.notPaired }
        return token
    }

    private func json(for request: URLRequest) async throws -> [String: Any] {
        let (data, status) = try await transport.send(request)
        // The server answers a wrong or expired code with a client error.
        if (400..<500).contains(status) { throw LoungeError.notPaired }
        guard (200..<300).contains(status) else { throw LoungeError.http(status) }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LoungeError.malformedResponse
        }
        return json
    }
}
