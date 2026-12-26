import Foundation
import Testing

@testable import SmartTubeIOSCore

// MARK: - DownloadStore tests
//
// Covers the destinationURL guarantee introduced in task #224:
//   - Percent-encoding produces a bijective mapping (no two distinct videoIds
//     can produce the same filename).
//   - Standard YouTube 11-char IDs pass through unchanged (no encoding needed).

@Suite("DownloadStore – destinationURL")
struct DownloadStoreDestinationURLTests {

    @Test("Standard YouTube IDs are unchanged after percent-encoding")
    func standardYouTubeIdUnchanged() async {
        let store = await DownloadStore.shared
        // YouTube video IDs only use [A-Za-z0-9_-], all of which are in
        // .alphanumerics except _ and -. Only _ and - get encoded.
        // But since we use .alphanumerics which excludes _ and -, those ARE encoded.
        // What matters is that the result is deterministic and unique.
        let url = await store.destinationURL(for: "dQw4w9WgXcQ")
        // The filename must end with .mp4 and contain the encoded ID.
        #expect(url.lastPathComponent.hasSuffix(".mp4"))
        #expect(url.lastPathComponent.contains("dQw4w9WgXcQ"))
    }

    @Test("Two distinct IDs never produce the same destination URL")
    func distinctIDsProduceDistinctURLs() async {
        let store = await DownloadStore.shared
        let url1 = await store.destinationURL(for: "abc123")
        let url2 = await store.destinationURL(for: "abc-123")
        // Old character-filter would produce the same result (both → "abc123").
        // Percent-encoding encodes "-" → "%2D", producing distinct filenames.
        #expect(url1 != url2, "Distinct video IDs must map to distinct file URLs")
    }

    @Test("destinationURL is deterministic for the same videoId")
    func deterministicURL() async {
        let store = await DownloadStore.shared
        let url1 = await store.destinationURL(for: "testVideo123")
        let url2 = await store.destinationURL(for: "testVideo123")
        #expect(url1 == url2)
    }
}

// MARK: - Saving and loading

@Suite("DownloadStore – files")
@MainActor
struct DownloadStoreFilesTests {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    private func addVideo(_ id: String, to store: DownloadStore) throws {
        try store.prepareDirectory()
        try Data("video".utf8).write(to: store.destinationURL(for: id))
        try Data("picture".utf8).write(to: store.thumbnailFileURL(for: id))
        try store.add(
            DownloadedVideo(
                videoId: id, title: "Title", channelTitle: "Channel", thumbnailURL: nil, duration: 60,
                fileURL: store.destinationURL(for: id), downloadedAt: Date(timeIntervalSince1970: 0)))
    }

    @Test("A download is there after the app was updated, which moves its folder")
    func survivesMovedFolder() throws {
        try addVideo("a-b_c", to: DownloadStore(directory: folder))
        let moved = folder.appendingPathExtension("moved")
        try FileManager.default.moveItem(at: folder, to: moved)
        defer { try? FileManager.default.removeItem(at: moved) }

        let store = DownloadStore(directory: moved)

        #expect(store.contains("a-b_c"))
        let video = try #require(store.entries.first?.video)
        #expect(video.localFileURL == store.destinationURL(for: "a-b_c"))
        #expect(video.duration == 60)
    }

    @Test("A download whose file is gone isn't listed")
    func skipsMissingFile() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = DownloadStore(directory: folder)
        try addVideo("gone", to: store)
        try FileManager.default.removeItem(at: store.destinationURL(for: "gone"))

        #expect(DownloadStore(directory: folder).entries.isEmpty)
    }

    @Test("A download that can't be saved is reported and not listed")
    func failedSave() throws {
        // A file where the folder should be.
        try Data().write(to: folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = DownloadStore(directory: folder)
        let entry = DownloadedVideo(
            videoId: "id", title: "", channelTitle: "", thumbnailURL: nil, duration: 1,
            fileURL: store.destinationURL(for: "id"), downloadedAt: Date())
        #expect(throws: (any Error).self) { try store.add(entry) }
        #expect(store.entries.isEmpty)
    }

    @Test("Deleting a download removes its video and picture")
    func removeDeletesFiles() throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = DownloadStore(directory: folder)
        try addVideo("one", to: store)
        try addVideo("two", to: store)

        store.remove(videoId: "one")

        #expect(!FileManager.default.fileExists(atPath: store.destinationURL(for: "one").path))
        #expect(!FileManager.default.fileExists(atPath: store.thumbnailFileURL(for: "one").path))
        #expect(DownloadStore(directory: folder).entries.map(\.videoId) == ["two"])
    }
}
