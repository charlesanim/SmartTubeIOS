#if os(iOS)
import Foundation
import Network
import SmartTubeIOSCore

// MARK: - NWConnection

extension NWConnection {
    /// Returns nil when the other side has closed the connection.
    func receive(atLeast minimum: Int, atMost maximum: Int) async throws -> Data? {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data?, any Error>) in
            receive(minimumIncompleteLength: minimum, maximumLength: maximum) { data, _, _, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: data?.isEmpty == false ? data : nil)
                }
            }
        }
    }

    func send(_ data: Data, isLast: Bool = false) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            send(
                content: data, contentContext: isLast ? .finalMessage : .defaultMessage, isComplete: true,
                completion: .contentProcessed { error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume()
                    }
                })
        }
    }
}

// MARK: - NetworkCastChannel

/// The TLS connection to a Cast device.
final class NetworkCastChannel: CastChannel {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "\(appSubsystem).cast.channel")

    init(endpoint: NWEndpoint) {
        let tls = NWProtocolTLS.Options()
        // Cast devices identify themselves with certificates of their own that no phone can verify, so
        // every Cast sender accepts them. Nothing private goes over this connection.
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, _, accept in accept(true) }, queue)
        let parameters = NWParameters(tls: tls)
        // The device gets this phone's address as part of a link. Over IPv6, that would usually be a
        // link-local address, which needs an interface name that only means something on this phone.
        if let ip = parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
            ip.version = .v4
        }
        connection = NWConnection(to: endpoint, using: parameters)
    }

    func open() async throws -> AsyncStream<CastMessage> {
        let (states, stateContinuation) = AsyncStream<NWConnection.State>.makeStream()
        connection.stateUpdateHandler = { stateContinuation.yield($0) }
        connection.start(queue: queue)
        var isReady = false
        for await state in states {
            if case .ready = state {
                isReady = true
                break
            }
            if case .failed(let error) = state { throw error }
            if case .cancelled = state { break }
        }
        guard isReady else { throw CastError.connectionLost }

        let (messages, continuation) = AsyncStream<CastMessage>.makeStream()
        let connection = connection
        Task {
            // Ends with an error when the connection is closed on this side.
            while let message = try? await Self.receiveMessage(from: connection) { continuation.yield(message) }
            continuation.finish()
        }
        return messages
    }

    private static func receiveMessage(from connection: NWConnection) async throws -> CastMessage? {
        guard let header = try await connection.receive(atLeast: 4, atMost: 4),
            let length = CastMessage.length(from: header),
            let body = try await connection.receive(atLeast: length, atMost: length)
        else { return nil }
        return CastMessage(body: body)
    }

    func send(_ message: CastMessage) async throws {
        try await connection.send(message.framed())
    }

    func close() {
        connection.cancel()
    }

    func localHost() -> String? {
        guard case .hostPort(let host, _) = connection.currentPath?.localEndpoint else { return nil }
        // An address can carry the interface it belongs to, as in "10.0.0.2%en0".
        return "\(host)".split(separator: "%").first.map(String.init)
    }
}
#endif
