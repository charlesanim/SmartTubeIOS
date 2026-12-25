import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - CastPlaylist

/// Rewrites YouTube's HLS playlists for a Cast device.
enum CastPlaylist {

    /// The highest resolution that Cast devices without 4K play.
    static let maxHeight = 1080

    /// Points every address in `playlist` at the phone. In a master playlist, it also drops what the TV
    /// may not be able to play: codecs other than H.264, more than 1080p, dubbed audio and subtitles.
    /// Returns nil if nothing playable is left.
    static func rewritten(_ playlist: String, baseURL: URL, address: (URL, CastRelay.Kind) -> String) -> String? {
        let lines = playlist.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        guard lines.first == "#EXTM3U" else { return nil }
        let listsVariants = lines.contains { $0.hasPrefix(variantTag) }
        let kind: CastRelay.Kind = listsVariants ? .playlist : .segment
        func resolve(_ string: String) -> String? {
            URL(string: string, relativeTo: baseURL).map { address($0.absoluteURL, kind) }
        }

        let originalAudio = parseHLSAudioLanguages(from: playlist).first { $0.isOriginal }
        var result: [String] = []
        var skipsNextAddress = false
        var variants = 0
        for line in lines {
            if line.hasPrefix(variantTag) {
                skipsNextAddress = !isPlayable(line, originalAudio: originalAudio)
                guard !skipsNextAddress else { continue }
                variants += 1
                result.append(
                    line.replacingOccurrences(of: #",SUBTITLES="[^"]*""#, with: "", options: .regularExpression))
            } else if line.hasPrefix("#EXT-X-I-FRAME-STREAM-INF") || line.contains("TYPE=SUBTITLES") {
                continue
            } else if line.hasPrefix("#") {
                if let address = extractQuotedHLSAttribute("URI", from: line) {
                    guard let new = resolve(address) else { return nil }
                    result.append(line.replacingOccurrences(of: "URI=\"\(address)\"", with: "URI=\"\(new)\""))
                } else {
                    result.append(line)
                }
            } else if skipsNextAddress {
                skipsNextAddress = false
            } else if !line.isEmpty {
                guard let new = resolve(line) else { return nil }
                result.append(new)
            }
        }
        guard !listsVariants || variants > 0 else { return nil }
        return result.joined(separator: "\n") + "\n"
    }

    private static let variantTag = "#EXT-X-STREAM-INF:"

    private static func isPlayable(_ variant: String, originalAudio: AudioTrack?) -> Bool {
        guard extractQuotedHLSAttribute("CODECS", from: variant)?.contains("avc1") == true else { return false }
        if let resolution = variant.range(of: #"RESOLUTION=\d+x\d+"#, options: .regularExpression),
            let height = Int(variant[resolution].split(separator: "x").last ?? ""), height > maxHeight
        {
            return false
        }
        guard let originalAudio else { return true }
        return extractQuotedHLSAttribute("YT-EXT-AUDIO-CONTENT-ID", from: variant) == originalAudio.contentID
    }
}

// MARK: - CastRelay

/// Answers the TV's requests for playlists and segments by fetching them from YouTube.
/// Knows HTTP but not sockets; CastHTTPServer does those.
public actor CastRelay {
    enum Kind: String { case playlist = "p", segment = "s" }

    public struct Response: Sendable, Equatable {
        public var status: Int
        public var headers: [String: String] = [:]
        public var body = Data()
    }

    typealias Fetch = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    /// Part of every address, so that others on the network can't use the phone as a relay.
    private let secret: String
    private let fetch: Fetch
    private var userAgent = ""
    private var host = ""

    public init() {
        let session = URLSession(configuration: .ephemeral)
        self.init(secret: UUID().uuidString, fetch: { try await session.data(for: $0) })
    }

    init(secret: String, fetch: @escaping Fetch) {
        self.secret = secret
        self.fetch = fetch
    }

    /// Checks that `stream` has something a TV can play, and returns its address behind `host`.
    public func open(_ stream: CastStream, host: String) async throws -> URL {
        userAgent = stream.userAgent
        self.host = host
        let address = address(for: stream.playlistURL, .playlist)
        let response = await respond(toPath: path(for: stream.playlistURL, .playlist), range: nil)
        guard response.status == 200, let url = URL(string: address) else { throw CastError.noPlayableStream }
        return url
    }

    // MARK: - Requests

    /// Answers the head of an HTTP request. The TV's player is a web page, so everything needs CORS headers.
    public func respond(toHead head: String) async -> Response {
        let lines = head.components(separatedBy: "\r\n")
        let requestLine = lines[0].split(separator: " ")
        guard requestLine.count == 3 else { return finished(Response(status: 400)) }
        switch requestLine[0] {
        case "OPTIONS":
            return finished(Response(status: 204))
        case "GET", "HEAD":
            let range = lines.first { $0.lowercased().hasPrefix("range:") }?
                .dropFirst("range:".count).trimmingCharacters(in: .whitespaces)
            var response = finished(await respond(toPath: String(requestLine[1]), range: range))
            if requestLine[0] == "HEAD" { response.body = Data() }
            return response
        default:
            return finished(Response(status: 405))
        }
    }

    private func respond(toPath path: String, range: String?) async -> Response {
        guard let (url, kind) = target(ofPath: path) else { return Response(status: 404) }
        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("https://www.youtube.com", forHTTPHeaderField: "Origin")
        request.setValue("https://www.youtube.com/", forHTTPHeaderField: "Referer")
        if kind == .segment, let range { request.setValue(range, forHTTPHeaderField: "Range") }
        guard let (data, response) = try? await fetch(request), let http = response as? HTTPURLResponse else {
            return Response(status: 502)
        }
        guard (200..<300).contains(http.statusCode) else { return Response(status: http.statusCode) }

        if kind == .playlist {
            guard
                let playlist = String(bytes: data, encoding: .utf8).flatMap({
                    CastPlaylist.rewritten($0, baseURL: http.url ?? url, address: address)
                })
            else { return Response(status: 502) }
            return Response(
                status: 200, headers: ["Content-Type": "application/x-mpegURL", "Cache-Control": "no-cache"],
                body: Data(playlist.utf8))
        }
        var headers: [String: String] = [:]
        for name in ["Content-Type", "Content-Range", "Accept-Ranges"] {
            headers[name] = http.value(forHTTPHeaderField: name)
        }
        return Response(status: http.statusCode, headers: headers, body: data)
    }

    private func finished(_ response: Response) -> Response {
        var response = response
        response.headers["Content-Length"] = String(response.body.count)
        response.headers["Connection"] = "close"
        response.headers["Access-Control-Allow-Origin"] = "*"
        response.headers["Access-Control-Allow-Methods"] = "GET, HEAD, OPTIONS"
        response.headers["Access-Control-Allow-Headers"] = "*, Range"
        response.headers["Access-Control-Expose-Headers"] = "Content-Length, Content-Range, Accept-Ranges"
        return response
    }

    // MARK: - Addresses

    private func address(for url: URL, _ kind: Kind) -> String { "http://\(host)\(path(for: url, kind))" }

    private func path(for url: URL, _ kind: Kind) -> String {
        let encoded = Data(url.absoluteString.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
        return "/\(secret)/\(kind.rawValue)/\(encoded)"
    }

    /// The YouTube address in `path`, or nil unless this relay made it.
    private func target(ofPath path: String) -> (url: URL, kind: Kind)? {
        let parts = path.split(separator: "/")
        guard parts.count == 3, parts[0] == secret, let kind = Kind(rawValue: String(parts[1])),
            let data = Data(
                base64Encoded: parts[2].replacingOccurrences(of: "-", with: "+").replacingOccurrences(
                    of: "_", with: "/")),
            let url = String(bytes: data, encoding: .utf8).flatMap(URL.init(string:)),
            url.scheme == "https", let host = url.host, host.hasSuffix(".googlevideo.com")
        else { return nil }
        return (url, kind)
    }
}

extension CastRelay.Response {
    /// The status line and headers.
    public var head: Data {
        let fields = headers.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)\r\n" }.joined()
        return Data("HTTP/1.1 \(status) \(status < 400 ? "OK" : "Error")\r\n\(fields)\r\n".utf8)
    }
}
