import Foundation
import Testing

@testable import SmartTubeIOSCore

@Suite("Unfinished downloads")
struct DownloadJobTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var store: DownloadJobStore { DownloadJobStore(directory: folder) }

    private func makeJob(sizes: [Int64?]) throws -> DownloadJob {
        var job = DownloadJob(video: Video(id: "id", title: "Title", channelTitle: "Channel"))
        let url = try #require(URL(string: "https://example.com/stream"))
        job.parts = sizes.map { DownloadJob.Part(url: url, size: $0) }
        return job
    }

    private func write(_ text: String, to piece: DownloadJob.Piece, of job: DownloadJob) throws {
        try Data(text.utf8).write(to: store.fileURL(for: DownloadPieceID(piece, of: job)))
    }

    @Test("The pieces cover each part without gaps")
    func pieces() throws {
        let size = DownloadJob.pieceSize
        let job = try makeJob(sizes: [size * 2 + 5, size, nil])
        #expect(job.pieces.map(\.part) == [0, 0, 0, 1, 2])
        #expect(job.pieces.map(\.index) == [0, 1, 2, 0, 0])
        #expect(job.pieces.map(\.range) == [0..<size, size..<size * 2, size * 2..<size * 2 + 5, 0..<size, nil])
        #expect(job.totalSize == nil)
        #expect(try makeJob(sizes: [3, 4]).totalSize == 7)
    }

    @Test("Reads the size from the stream's address")
    func sizes() throws {
        let video = try #require(URL(string: "https://example.com/a?itag=137&clen=1234&dur=5"))
        let audio = try #require(URL(string: "https://example.com/b"))
        #expect(DownloadSource(videoURL: video, audioURL: audio).parts.map(\.size) == [1234, nil])
        #expect(DownloadSource(videoURL: video, audioURL: nil).parts.map(\.url) == [video])
    }

    @Test("A piece is recognised from its task description after a restart")
    func pieceID() throws {
        var job = try makeJob(sizes: [5])
        (job.client, job.attempt) = (1, 3)
        let id = DownloadPieceID(job.pieces[0], of: job)
        #expect(DownloadPieceID(id.description) == id)
        #expect(DownloadPieceID("something else") == nil)
    }

    @Test("Unfinished downloads are there after a restart, until they are removed")
    func reload() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let job = try makeJob(sizes: [5, nil])
        try store.save(job)
        let loaded = try #require(store.load().first)
        #expect(loaded.id == job.id)
        #expect(loaded.parts == job.parts)
        store.remove(job.id)
        #expect(store.load().isEmpty)
    }

    @Test("A file that arrives only becomes a piece once it is accepted")
    func hold() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let job = try makeJob(sizes: [3])
        try store.save(job)
        try write("new", to: job.pieces[0], of: job)
        let late = folder.appendingPathComponent("late")
        try Data("old".utf8).write(to: late)
        let id = DownloadPieceID(job.pieces[0], of: job)

        let held = try store.hold(late, of: job.id)
        #expect(try Data(contentsOf: store.fileURL(for: id)) == Data("new".utf8))
        try store.accept(held, as: id)
        #expect(try Data(contentsOf: store.fileURL(for: id)) == Data("old".utf8))

        store.remove(job.id)
        try Data().write(to: late)
        #expect(throws: (any Error).self) { try store.hold(late, of: job.id) }
    }

    @Test("Asks again for pieces that are missing or cut short, then joins them")
    func join() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let size = Int(DownloadJob.pieceSize)
        let job = try makeJob(sizes: [Int64(size + 3), nil])
        try store.save(job)
        #expect(store.missingPieces(of: job) == job.pieces)

        let first = String(repeating: "a", count: size)
        try write(first, to: job.pieces[0], of: job)
        try write("bb", to: job.pieces[1], of: job)
        try write("sound", to: job.pieces[2], of: job)
        #expect(store.missingPieces(of: job) == [job.pieces[1]])

        try write("bbb", to: job.pieces[1], of: job)
        #expect(store.missingPieces(of: job).isEmpty)
        let files = try store.joinPieces(of: job)
        #expect(try files.map { try Data(contentsOf: $0) } == [Data((first + "bbb").utf8), Data("sound".utf8)])

        // iOS may stop the app before the job is done.
        #expect(store.missingPieces(of: job).isEmpty)
        #expect(try store.joinPieces(of: job) == files)
    }
}
