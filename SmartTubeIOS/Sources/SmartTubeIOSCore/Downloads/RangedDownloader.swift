import Foundation

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - RangeLoading

public struct RangeResponse: Sendable {
    public let status: Int
    public let data: Data
    /// The size of the whole file, when the server said.
    public let totalLength: Int64?

    public init(status: Int, data: Data, totalLength: Int64?) {
        self.status = status
        self.data = data
        self.totalLength = totalLength
    }
}

public protocol RangeLoading: Sendable {
    func load(_ range: Range<Int64>, of url: URL, userAgent: String) async throws -> RangeResponse
}

public struct URLSessionRangeLoader: RangeLoading {
    public init() {}

    public func load(_ range: Range<Int64>, of url: URL, userAgent: String) async throws -> RangeResponse {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        // YouTube ties a stream to the client that asked for it.
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("bytes=\(range.lowerBound)-\(range.upperBound - 1)", forHTTPHeaderField: "Range")
        let (data, response) = try await URLSession.shared.data(for: request)
        let http = response as? HTTPURLResponse
        return RangeResponse(
            status: http?.statusCode ?? 0, data: data,
            totalLength: http?.value(forHTTPHeaderField: "Content-Range").flatMap(Self.totalLength))
    }

    /// The 1000 in `bytes 0-99/1000`.
    static func totalLength(contentRange: String) -> Int64? {
        contentRange.split(separator: "/").last.flatMap { Int64($0) }
    }
}

// MARK: - RangedDownloader

/// Downloads a file in pieces. YouTube slows down requests for a whole stream, and a piece that fails,
/// for example because iOS suspended the app, can be repeated without starting over.
public struct RangedDownloader: Sendable {
    public enum Failure: Error, Equatable {
        case rejected(status: Int)
        case incomplete
    }

    static let maximumAttempts = 6

    private let loader: any RangeLoading
    private let pieceSize: Int64
    private let pause: @Sendable (Duration) async throws -> Void

    public init(
        loader: any RangeLoading = URLSessionRangeLoader(), pieceSize: Int64 = 4 << 20,
        pause: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.loader = loader
        self.pieceSize = pieceSize
        self.pause = pause
    }

    /// Writes `url` to `file`, replacing it. `onProgress` gets the share that is done, from 0 to 1.
    public func download(
        _ url: URL, userAgent: String, to file: URL, onProgress: @Sendable (Double) async -> Void
    ) async throws {
        try Data().write(to: file)
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        var offset: Int64 = 0
        var total = Int64.max
        while offset < total {
            let response = try await load(offset..<min(offset + pieceSize, total), of: url, userAgent: userAgent)
            if response.status == 200, offset == 0 {
                // The server ignored the range and sent everything.
                total = Int64(response.data.count)
            } else if response.status == 206 {
                guard let length = response.totalLength else { throw Failure.incomplete }
                total = length
            } else {
                throw Failure.rejected(status: response.status)
            }
            guard !response.data.isEmpty else { throw Failure.incomplete }
            try handle.write(contentsOf: response.data)
            offset += Int64(response.data.count)
            await onProgress(min(Double(offset) / Double(total), 1))
        }
    }

    private func load(_ range: Range<Int64>, of url: URL, userAgent: String) async throws -> RangeResponse {
        var attempt = 1
        while true {
            try Task.checkCancellation()
            do {
                let response = try await loader.load(range, of: url, userAgent: userAgent)
                let isTemporary = response.status == 429 || response.status >= 500
                if !isTemporary || attempt == Self.maximumAttempts { return response }
            } catch let error as URLError {
                try Task.checkCancellation()
                if attempt == Self.maximumAttempts { throw error }
            }
            try await pause(.seconds(1 << (attempt - 1)))
            attempt += 1
        }
    }
}
