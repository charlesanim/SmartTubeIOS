#if os(iOS)
import Foundation
import SmartTubeIOSCore

// MARK: - DownloadSession

/// Hands the pieces of downloads to iOS, which fetches them whether the app runs or not.
final class DownloadSession: NSObject, URLSessionDownloadDelegate, Sendable {
    enum Event: Sendable {
        case progress(DownloadPieceID, received: Int64, expected: Int64)
        /// A piece has arrived. The store holds the file until it is accepted.
        case arrived(DownloadPieceID, file: URL)
        /// The piece arrived, but couldn't be stored.
        case notStored(DownloadPieceID, any Error)
        case refused(DownloadPieceID, task: Int, status: Int)
        case failed(DownloadPieceID, task: Int, any Error)
        /// Everything that happened while the app was suspended has been reported.
        case caughtUp
    }

    static let identifier = "com.void.smarttube.downloads"

    let events: AsyncStream<Event>
    private let continuation: AsyncStream<Event>.Continuation
    private let store: DownloadJobStore

    init(store: DownloadJobStore) {
        self.store = store
        (events, continuation) = AsyncStream.makeStream()
        super.init()
    }

    /// Call it once: iOS allows one session per identifier.
    func makeURLSession() -> URLSession {
        let configuration = URLSessionConfiguration.background(withIdentifier: Self.identifier)
        // Now, not when iOS finds it convenient.
        configuration.isDiscretionary = false
        configuration.sessionSendsLaunchEvents = true
        configuration.httpMaximumConnectionsPerHost = 4
        configuration.urlCache = nil
        return URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    // MARK: URLSessionDownloadDelegate

    func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64
    ) {
        guard let piece = downloadTask.piece else { return }
        continuation.yield(.progress(piece, received: totalBytesWritten, expected: totalBytesExpectedToWrite))
    }

    func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL
    ) {
        // The file is gone when this returns. An error page isn't a piece.
        guard let piece = downloadTask.piece, [200, 206].contains(downloadTask.status) else { return }
        do {
            continuation.yield(.arrived(piece, file: try store.hold(location, of: piece.job)))
        } catch {
            continuation.yield(.notStored(piece, error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard let piece = task.piece else { return }
        if let error {
            continuation.yield(.failed(piece, task: task.taskIdentifier, error))
        } else if ![200, 206].contains(task.status) {
            continuation.yield(.refused(piece, task: task.taskIdentifier, status: task.status))
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        continuation.yield(.caughtUp)
    }
}

extension URLSessionTask {
    var piece: DownloadPieceID? { taskDescription.flatMap { DownloadPieceID($0) } }
    fileprivate var status: Int { (response as? HTTPURLResponse)?.statusCode ?? 0 }
}
#endif
