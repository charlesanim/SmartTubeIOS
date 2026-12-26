import Foundation
import Testing

@testable import SmartTubeIOSCore

#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Serves `file` in ranges, after giving the answers in `troubles`.
private actor FakeLoader: RangeLoading {
    enum Trouble { case status(Int), offline, short }

    private let file: Data
    private var troubles: [Trouble]
    private(set) var ranges: [Range<Int64>] = []

    init(file: Data, troubles: [Trouble] = []) {
        self.file = file
        self.troubles = troubles
    }

    func load(_ range: Range<Int64>, of url: URL, userAgent: String) async throws -> RangeResponse {
        ranges.append(range)
        var piece = file[Int(range.lowerBound)..<min(Int(range.upperBound), file.count)]
        if !troubles.isEmpty {
            switch troubles.removeFirst() {
            case .offline: throw URLError(.networkConnectionLost)
            case .short: piece = piece.prefix(1)
            case .status(200): return RangeResponse(status: 200, data: file, totalLength: nil)
            case .status(206): return RangeResponse(status: 206, data: Data(piece), totalLength: nil)
            case .status(let status): return RangeResponse(status: status, data: Data(), totalLength: nil)
            }
        }
        return RangeResponse(status: 206, data: Data(piece), totalLength: Int64(file.count))
    }
}

private actor Log<Value: Sendable> {
    private(set) var values: [Value] = []
    func append(_ value: Value) { values.append(value) }
}

@Suite("Downloading in pieces")
struct RangedDownloaderTests {
    private let file = Data((0..<10).map { UInt8($0) })

    /// Returns what was written, and the progress and pauses on the way.
    private func download(
        from loader: FakeLoader
    ) async throws -> (data: Data, progress: [Double], pauses: [Duration]) {
        let destination = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: destination) }
        let pauses = Log<Duration>()
        let progress = Log<Double>()
        let downloader = RangedDownloader(loader: loader, pieceSize: 4) { await pauses.append($0) }
        let url = try #require(URL(string: "https://example.com/video"))
        try await downloader.download(url, userAgent: "agent", to: destination) { await progress.append($0) }
        return (try Data(contentsOf: destination), await progress.values, await pauses.values)
    }

    @Test("Asks for one piece after the other")
    func pieces() async throws {
        let loader = FakeLoader(file: file)
        let result = try await download(from: loader)
        #expect(result.data == file)
        #expect(result.progress == [0.4, 0.8, 1])
        #expect(await loader.ranges == [0..<4, 4..<8, 8..<10])
    }

    @Test("Repeats a piece after a lost connection or a busy server, waiting longer each time")
    func retries() async throws {
        let loader = FakeLoader(file: file, troubles: [.offline, .status(503), .status(429)])
        let result = try await download(from: loader)
        #expect(result.data == file)
        #expect(result.pauses == [.seconds(1), .seconds(2), .seconds(4)])
    }

    @Test("Goes on after a piece that was cut short")
    func shortPiece() async throws {
        let loader = FakeLoader(file: file, troubles: [.short])
        #expect(try await download(from: loader).data == file)
        #expect(await loader.ranges == [0..<4, 1..<5, 5..<9, 9..<10])
    }

    @Test("Takes the whole file from a server that ignores ranges")
    func wholeFile() async throws {
        let loader = FakeLoader(file: file, troubles: [.status(200)])
        let result = try await download(from: loader)
        #expect(result.data == file)
        #expect(result.progress == [1])
    }

    @Test("Gives up at once when YouTube refuses")
    func rejected() async {
        let loader = FakeLoader(file: file, troubles: [.status(403)])
        await #expect(throws: RangedDownloader.Failure.rejected(status: 403)) { try await download(from: loader) }
        #expect(await loader.ranges.count == 1)
    }

    @Test("Doesn't take a file of unknown length for complete")
    func unknownLength() async {
        let loader = FakeLoader(file: file, troubles: [.status(206)])
        await #expect(throws: RangedDownloader.Failure.incomplete) { try await download(from: loader) }
    }

    @Test("Stops trying in the end")
    func lastAttempt() async {
        let loader = FakeLoader(file: file, troubles: Array(repeating: .offline, count: 10))
        await #expect(throws: URLError.self) { try await download(from: loader) }
        #expect(await loader.ranges.count == RangedDownloader.maximumAttempts)
    }

    @Test("A cancelled download asks for nothing more")
    func cancelled() async {
        let loader = FakeLoader(file: file)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            _ = try await download(from: loader)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(await loader.ranges.isEmpty)
    }

    @Test("Reads the file size", arguments: [("bytes 0-99/1000", 1000), ("bytes 0-99/*", nil)] as [(String, Int64?)])
    func contentRange(header: String, expected: Int64?) {
        #expect(URLSessionRangeLoader.totalLength(contentRange: header) == expected)
    }
}
