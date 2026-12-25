import Foundation

// MARK: - CastMessage

/// One message of the Google Cast protocol: JSON text on a named channel between two virtual
/// endpoints. On the wire it is a small protobuf message behind a 4-byte big-endian length.
public struct CastMessage: Sendable, Equatable {
    static let senderID = "sender-0"
    /// The device itself, as opposed to the app running on it.
    static let receiverID = "receiver-0"

    enum Namespace {
        static let connection = "urn:x-cast:com.google.cast.tp.connection"
        static let heartbeat = "urn:x-cast:com.google.cast.tp.heartbeat"
        static let receiver = "urn:x-cast:com.google.cast.receiver"
        static let media = "urn:x-cast:com.google.cast.media"
        static let youTube = "urn:x-cast:com.google.youtube.mdx"
    }

    var source = CastMessage.senderID
    var destination = CastMessage.receiverID
    var namespace: String
    var text: String

    init(source: String = senderID, destination: String = receiverID, namespace: String, text: String) {
        self.source = source
        self.destination = destination
        self.namespace = namespace
        self.text = text
    }

    init(to destination: String = receiverID, _ namespace: String, _ payload: [String: Any]) {
        let data = try? JSONSerialization.data(
            withJSONObject: payload, options: [.sortedKeys, .withoutEscapingSlashes])
        self.init(
            destination: destination, namespace: namespace,
            text: data.flatMap { String(bytes: $0, encoding: .utf8) } ?? "{}")
    }

    var payload: [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:]
    }

    var type: String { payload["type"] as? String ?? "" }

    /// The answer to a heartbeat, or nil if this isn't one that needs it.
    var pong: CastMessage? {
        guard namespace == Namespace.heartbeat, type == "PING" else { return nil }
        return CastMessage(to: source, Namespace.heartbeat, ["type": "PONG"])
    }

    // MARK: - Wire format

    /// The protocol's own limit. Anything longer means the stream is out of step.
    public static let maxLength = 64 * 1024

    /// The message with its length in front.
    public func framed() -> Data {
        var body = Data()
        func append(varint value: Int) {
            var rest = UInt64(value)
            while rest > 0x7F {
                body.append(UInt8(rest & 0x7F) | 0x80)
                rest >>= 7
            }
            body.append(UInt8(rest))
        }
        func append(field: Int, _ string: String) {
            append(varint: field << 3 | 2)
            append(varint: string.utf8.count)
            body.append(contentsOf: string.utf8)
        }
        // Field 1 is the protocol version (0), field 5 the payload type (0 is text).
        body.append(contentsOf: [1 << 3, 0])
        append(field: 2, source)
        append(field: 3, destination)
        append(field: 4, namespace)
        body.append(contentsOf: [5 << 3, 0])
        append(field: 6, text)

        var frame = Data((0..<4).reversed().map { UInt8(truncatingIfNeeded: body.count >> ($0 * 8)) })
        frame.append(body)
        return frame
    }

    /// The length announced by the 4 bytes before a message, or nil if it can't be right.
    public static func length(from header: Data) -> Int? {
        let length = header.reduce(0) { $0 << 8 | Int($1) }
        return header.count == 4 && (1...maxLength).contains(length) ? length : nil
    }

    /// Reads a message without its length. nil if it is malformed.
    public init?(body: Data) {
        var bytes = body[...]
        func varint() -> UInt64? {
            var value: UInt64 = 0
            for shift in stride(from: 0, to: 64, by: 7) {
                guard let byte = bytes.popFirst() else { return nil }
                value |= UInt64(byte & 0x7F) << UInt64(shift)
                if byte & 0x80 == 0 { return value }
            }
            return nil
        }
        var strings: [UInt64: String] = [:]
        while !bytes.isEmpty {
            guard let tag = varint() else { return nil }
            let length: UInt64
            switch tag & 7 {
            case 0:
                guard varint() != nil else { return nil }
                continue
            case 1: length = 8
            case 2:
                guard let announced = varint() else { return nil }
                length = announced
            case 5: length = 4
            default: return nil
            }
            guard length <= UInt64(bytes.count) else { return nil }
            if tag & 7 == 2 { strings[tag >> 3] = String(bytes: bytes.prefix(Int(length)), encoding: .utf8) }
            bytes = bytes.dropFirst(Int(length))
        }
        guard let source = strings[2], let destination = strings[3], let namespace = strings[4] else { return nil }
        self.init(source: source, destination: destination, namespace: namespace, text: strings[6] ?? "")
    }
}

// MARK: - CastChannel

/// The encrypted connection to one Cast device.
public protocol CastChannel: Sendable {
    /// Connects. The stream finishes when the connection ends.
    func open() async throws -> AsyncStream<CastMessage>
    func send(_ message: CastMessage) async throws
    func close() async
    /// This phone's address on the network the device is in, once open.
    func localHost() async -> String?
}

public enum CastError: Error, Equatable {
    case timedOut
    case connectionLost
    /// The device refused to start the app.
    case launchFailed
    case noPlayableStream
}

// MARK: - CastReceiverStatus

/// What a RECEIVER_STATUS message says about the device and one of its apps.
struct CastReceiverStatus {
    struct App: Equatable {
        let sessionID: String
        /// Where to send messages for the app.
        let transportID: String
    }

    let app: App?
    /// 0 to 100.
    let volume: Int?

    init?(_ message: CastMessage, appID: String) {
        guard message.type == "RECEIVER_STATUS", let status = message.payload["status"] as? [String: Any] else {
            return nil
        }
        let apps = status["applications"] as? [[String: Any]] ?? []
        app = apps.first { $0["appId"] as? String == appID }.flatMap { entry in
            guard let transportID = entry["transportId"] as? String else { return nil }
            return App(sessionID: entry["sessionId"] as? String ?? "", transportID: transportID)
        }
        let level = ((status["volume"] as? [String: Any])?["level"] as? NSNumber)?.doubleValue
        // Anyone on the network could have sent this, and converting a huge number would crash.
        volume = level.flatMap { (0...1).contains($0) ? Int(($0 * 100).rounded()) : nil }
    }
}

// MARK: - CastScreenIDReader

/// Opens the YouTube app on a Cast device and asks for the ID that LoungeSession connects to.
public enum CastScreenIDReader {
    static let youTubeAppID = "233637DE"
    /// A cold start of the app on an old device takes several seconds.
    static let timeout: Duration = .seconds(20)
    private static let retryInterval: Duration = .seconds(1)

    public static func screenID(over channel: any CastChannel) async throws -> String {
        try await screenID(over: channel, sleep: { try await Task.sleep(for: $0) })
    }

    static func screenID(
        over channel: any CastChannel, sleep: @escaping @Sendable (Duration) async throws -> Void
    ) async throws -> String {
        let result: Result<String, any Error> = await withTaskGroup(of: Result<String, any Error>.self) { group in
            group.addTask {
                do { return .success(try await read(from: channel, sleep: sleep)) } catch { return .failure(error) }
            }
            group.addTask {
                try? await sleep(timeout)
                return .failure(CastError.timedOut)
            }
            let first = await group.next()
            group.cancelAll()
            // Ends a connection attempt or a read that is still waiting.
            await channel.close()
            return first ?? .failure(CastError.timedOut)
        }
        return try result.get()
    }

    private static func read(
        from channel: any CastChannel, sleep: @escaping @Sendable (Duration) async throws -> Void
    ) async throws -> String {
        let messages = try await channel.open()
        // Launching the app after the user cancelled would interrupt what the TV plays now.
        try Task.checkCancellation()
        try await channel.send(CastMessage(CastMessage.Namespace.connection, ["type": "CONNECT"]))
        // The app may be running already, and launching it again would interrupt it.
        try await channel.send(CastMessage(CastMessage.Namespace.receiver, ["type": "GET_STATUS", "requestId": 1]))

        var hasLaunched = false
        var asking: Task<Void, any Error>?
        defer { asking?.cancel() }
        for await message in messages {
            try Task.checkCancellation()
            if let pong = message.pong { try await channel.send(pong) }
            if message.type == "LAUNCH_ERROR" { throw CastError.launchFailed }
            if message.type == "mdxSessionStatus",
                let id = (message.payload["data"] as? [String: Any])?["screenId"] as? String, !id.isEmpty
            {
                return id
            }
            guard let status = CastReceiverStatus(message, appID: youTubeAppID) else { continue }
            if let app = status.app, asking == nil {
                try await channel.send(
                    CastMessage(to: app.transportID, CastMessage.Namespace.connection, ["type": "CONNECT"]))
                // The app doesn't answer until it has finished starting.
                asking = Task {
                    while !Task.isCancelled {
                        try await channel.send(
                            CastMessage(
                                to: app.transportID, CastMessage.Namespace.youTube, ["type": "getMdxSessionStatus"]))
                        try await sleep(retryInterval)
                    }
                }
            } else if status.app == nil, !hasLaunched {
                hasLaunched = true
                try await channel.send(
                    CastMessage(
                        CastMessage.Namespace.receiver, ["type": "LAUNCH", "appId": youTubeAppID, "requestId": 2]))
            }
        }
        throw CastError.connectionLost
    }
}
