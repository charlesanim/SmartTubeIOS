import Foundation

// MARK: - DownloadJob

/// A download that isn't finished. It is kept on disk, because iOS downloads its pieces while the app
/// is suspended, and may have to start the app again to put them together.
public struct DownloadJob: Codable, Sendable, Identifiable {
    /// One of the files to download: the video, or its sound.
    public struct Part: Codable, Sendable, Equatable {
        public let url: URL
        /// Nil when YouTube didn't say. The file then comes in one piece.
        public let size: Int64?
    }

    /// YouTube slows down requests for a whole stream, so each part is requested in pieces.
    public struct Piece: Sendable, Hashable {
        public let part: Int
        public let index: Int
        public let range: Range<Int64>?
    }

    static let pieceSize: Int64 = 10 << 20

    public let id: UUID
    public let video: Video
    /// What YouTube said about the video; more complete than `video`.
    public var details: Video?
    /// Which of the YouTube clients the parts are from.
    public var client = 0
    /// Goes up when the parts get new addresses, to tell late answers from the old ones.
    public var attempt = 0
    /// Empty until YouTube has been asked, and again after it refused the addresses.
    public var parts: [Part] = []

    public init(video: Video) {
        id = UUID()
        self.video = video
    }

    /// Nil when the size of a part is unknown.
    public var totalSize: Int64? {
        parts.reduce(0) { total, part in total.flatMap { total in part.size.map { total + $0 } } }
    }

    public var pieces: [Piece] {
        parts.enumerated().flatMap { part, file -> [Piece] in
            guard let size = file.size, size > 0 else { return [Piece(part: part, index: 0, range: nil)] }
            return stride(from: 0, to: size, by: Int(Self.pieceSize)).enumerated().map { index, start in
                Piece(part: part, index: index, range: start..<min(start + Self.pieceSize, size))
            }
        }
    }
}

// MARK: - DownloadPieceID

/// Names a piece in the description of its URL session task, the only thing that outlives the app.
public struct DownloadPieceID: Sendable, Hashable, CustomStringConvertible {
    public let job: UUID
    public let client: Int
    public let attempt: Int
    public let part: Int
    public let index: Int

    public init(_ piece: DownloadJob.Piece, of job: DownloadJob) {
        self.job = job.id
        client = job.client
        attempt = job.attempt
        part = piece.part
        index = piece.index
    }

    public init?(_ description: String) {
        let fields = description.split(separator: "/")
        let numbers = fields.dropFirst().compactMap { Int($0) }
        guard fields.count == 5, numbers.count == 4, let job = UUID(uuidString: String(fields[0])) else { return nil }
        self.job = job
        (client, attempt, part, index) = (numbers[0], numbers[1], numbers[2], numbers[3])
    }

    public var description: String { "\(job)/\(client)/\(attempt)/\(part)/\(index)" }
}

// MARK: - DownloadJobStore

/// The folder with the unfinished downloads: for each, its description and the pieces that have arrived.
public struct DownloadJobStore: Sendable {
    private let directory: URL

    public init(
        directory: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("UnfinishedDownloads")
    ) {
        self.directory = directory
    }

    public func folder(of job: UUID) -> URL { directory.appendingPathComponent(job.uuidString) }

    public func fileURL(for piece: DownloadPieceID) -> URL {
        folder(of: piece.job).appendingPathComponent("\(piece.client)-\(piece.part)-\(piece.index)")
    }

    private func joinedURL(part: Int, of job: DownloadJob) -> URL {
        folder(of: job.id).appendingPathComponent("\(job.client)-\(part).mp4")
    }

    // MARK: Jobs

    public func load() -> [DownloadJob] {
        let folders = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        return (folders ?? []).compactMap { folder in
            guard let data = try? Data(contentsOf: folder.appendingPathComponent("job.json")) else { return nil }
            return try? JSONDecoder().decode(DownloadJob.self, from: data)
        }
    }

    public func save(_ job: DownloadJob) throws {
        let folder = folder(of: job.id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var directory = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        try JSONEncoder().encode(job).write(to: folder.appendingPathComponent("job.json"), options: .atomic)
    }

    public func remove(_ job: UUID) { try? FileManager.default.removeItem(at: folder(of: job)) }

    // MARK: Pieces

    /// Puts a file that just arrived where it stays until `accept`, or until the job ends. An answer to
    /// an earlier attempt must not replace a piece of the current one.
    public func hold(_ file: URL, of job: UUID) throws -> URL {
        let held = folder(of: job).appendingPathComponent("held-\(UUID().uuidString)")
        try FileManager.default.moveItem(at: file, to: held)
        return held
    }

    public func accept(_ held: URL, as piece: DownloadPieceID) throws {
        let destination = fileURL(for: piece)
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: held, to: destination)
    }

    /// Those that haven't arrived, or not completely.
    public func missingPieces(of job: DownloadJob) -> [DownloadJob.Piece] {
        job.pieces.filter { piece in
            if FileManager.default.fileExists(atPath: joinedURL(part: piece.part, of: job).path) { return false }
            let size = size(of: fileURL(for: DownloadPieceID(piece, of: job)))
            return piece.range.map { size != Int64($0.count) } ?? (size == 0)
        }
    }

    /// Forgets the pieces from the current client.
    public func removePieces(of job: DownloadJob) {
        for piece in job.pieces {
            try? FileManager.default.removeItem(at: fileURL(for: DownloadPieceID(piece, of: job)))
        }
    }

    /// Puts the pieces of every part together, and returns the resulting files. Can be repeated if iOS
    /// stopped the app halfway.
    public func joinPieces(of job: DownloadJob) throws -> [URL] {
        let pieces = Dictionary(grouping: job.pieces, by: \.part)
        return try job.parts.indices.map { part in
            let result = joinedURL(part: part, of: job)
            guard !FileManager.default.fileExists(atPath: result.path) else { return result }
            let files = (pieces[part] ?? []).map { fileURL(for: DownloadPieceID($0, of: job)) }
            let draft = result.appendingPathExtension("draft")
            try Data().write(to: draft)
            let handle = try FileHandle(forWritingTo: draft)
            defer { try? handle.close() }
            for file in files {
                try Task.checkCancellation()
                try handle.write(contentsOf: Data(contentsOf: file, options: .mappedIfSafe))
            }
            try FileManager.default.moveItem(at: draft, to: result)
            for file in files { try? FileManager.default.removeItem(at: file) }
            return result
        }
    }

    private func size(of file: URL) -> Int64 {
        let attributes = try? FileManager.default.attributesOfItem(atPath: file.path)
        return (attributes?[.size] as? NSNumber)?.int64Value ?? 0
    }
}
