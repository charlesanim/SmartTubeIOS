import Foundation
import os

private let postLog = Logger(subsystem: appSubsystem, category: "InnerTube")

// MARK: - PublicPostError

/// Why a comment or chat message was not published.
public enum PublicPostError: Error, Equatable, Sendable {
    case signedOut
    /// Another account or channel became active after the user started writing.
    case accountChanged
    /// The request never reached YouTube.
    case offline
    /// YouTube refused it, with its reason or the HTTP status if there was one.
    case refused(reason: String?, status: Int?)
    /// It may or may not be public now, so sending it again could post it twice.
    /// `detail` says what went wrong, for a bug report.
    case unconfirmed(detail: String)

    /// Throws if an answer with a success status carries an error message. Without one the post is
    /// public: the TV client refuses with an HTTP error, and doesn't always send the post back.
    static func check(_ response: [String: Any]) throws {
        if let reason = errorText(in: response) { throw PublicPostError.refused(reason: reason, status: nil) }
        if let error = response["error"] as? [String: Any] {
            throw PublicPostError.refused(reason: error["message"] as? String, status: error["code"] as? Int)
        }
        postLog.notice("posted, answer has keys: \(response.keys.sorted(), privacy: .public)")
    }

    public init(_ error: any Error) {
        switch error {
        case let error as PublicPostError:
            self = error
        case APIError.httpError(let status) where (400..<500).contains(status):
            self = .refused(reason: nil, status: status)
        case let error as URLError
        where [
            .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .dataNotAllowed,
        ].contains(error.code):
            self = .offline
        case APIError.httpError(let status):
            self = .unconfirmed(detail: "HTTP \(status)")
        case let error as URLError:
            self = .unconfirmed(detail: "network \(error.code.rawValue)")
        default:
            self = .unconfirmed(detail: "unreadable answer")
        }
    }

    /// The text of the first `errorMessage` at any depth.
    private static func errorText(in value: Any, isError: Bool = false) -> String? {
        if let list = value as? [Any] {
            for element in list { if let found = errorText(in: element, isError: isError) { return found } }
        }
        guard let object = value as? [String: Any] else { return nil }
        if isError {
            if let text = object["simpleText"] as? String { return text }
            if let runs = object["runs"] as? [[String: Any]] {
                return runs.compactMap { $0["text"] as? String }.joined()
            }
        }
        for (key, element) in object {
            if let found = errorText(in: element, isError: isError || key == "errorMessage") { return found }
        }
        return nil
    }
}

// MARK: - Publishing

extension InnerTubeAPI {

    /// Sends something that becomes public under the signed-in account. Never retried, because a
    /// second request would post it twice.
    func publish(endpoint: String, fields: [String: Any]) async throws -> [String: Any] {
        guard authToken != nil else { throw PublicPostError.signedOut }
        // The only client that accepts this app's sign-in.
        let body = makeBody(client: tvClientContext).merging(fields) { $1 }
        do {
            return try await postTV(endpoint: endpoint, body: body)
        } catch {
            postLog.error(
                "\(endpoint, privacy: .public) failed: \(String(describing: error), privacy: .public)")
            throw PublicPostError(error)
        }
    }
}

// MARK: - PublicPostParams

/// Builds the protobuf messages that say where a post goes. YouTube's web page receives them ready-made,
/// but only when it is signed in with cookies. The fields are those that YouTube.js documents.
enum PublicPostParams {

    static func comment(videoId: String) -> String {
        encode(string(2, videoId) + message(5, number(1, 0)) + number(10, 7))
    }

    static func reply(videoId: String, threadId: String) -> String {
        encode(string(2, videoId) + string(4, threadId) + message(5, number(1, 0)) + number(10, 7))
    }

    /// Unlike the others, this one is encoded twice.
    static func liveChat(videoId: String, channelId: String) -> String {
        let target = message(5, string(1, channelId) + string(2, videoId))
        return Data(encode(message(1, target) + number(2, 1) + number(3, 4)).utf8).base64EncodedString()
    }

    private static func encode(_ bytes: [UInt8]) -> String {
        let base64 = Data(bytes).base64EncodedString()
        return base64.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? base64
    }

    private static func number(_ field: UInt8, _ value: Int) -> [UInt8] { [field << 3] + varint(value) }

    private static func string(_ field: UInt8, _ value: String) -> [UInt8] { message(field, Array(value.utf8)) }

    private static func message(_ field: UInt8, _ bytes: [UInt8]) -> [UInt8] {
        [field << 3 | 2] + varint(bytes.count) + bytes
    }

    private static func varint(_ value: Int) -> [UInt8] {
        value < 0x80 ? [UInt8(value)] : [UInt8(value & 0x7F) | 0x80] + varint(value >> 7)
    }
}
