import CoreGraphics
import Foundation
import ImageIO
import SmartTubeIOSCore

// MARK: - ScrubPreviewController

/// Loads the picture shown above the progress bar while someone drags it.
///
/// A drag crosses many sheets of frames, so only one sheet loads at a time, and the next one is
/// always the one under the finger by then. Until it is there, a tiny frame of the overview fills in.
@MainActor
@Observable
final class ScrubPreviewController {

    /// The frame at the finger; nil while nothing is loaded yet.
    private(set) var image: CGImage?

    /// Lets a decoded image, which never changes, leave the background task that made it.
    struct Sheet: @unchecked Sendable {
        let image: CGImage
    }

    private static let maxSheets = 16

    @ObservationIgnored private var storyboard: Storyboard?
    /// The frames to show, best first.
    @ObservationIgnored private var wanted: [Storyboard.Frame] = []
    @ObservationIgnored private var sheets: [URL: Sheet] = [:]
    /// The keys of `sheets`, oldest first.
    @ObservationIgnored private var sheetOrder: [URL] = []
    @ObservationIgnored private var failedSheets: Set<URL> = []
    @ObservationIgnored private(set) var loadTask: Task<Void, Never>?

    private let fetch: @Sendable (URL) async throws -> Data

    init(fetch: @escaping @Sendable (URL) async throws -> Data = { try await URLSession.shared.data(from: $0).0 }) {
        self.fetch = fetch
    }

    func show(_ storyboard: Storyboard?, at time: TimeInterval, duration: TimeInterval) {
        if storyboard != self.storyboard {
            reset()
            self.storyboard = storyboard
        }
        guard let storyboard else { return }
        wanted = [storyboard.detail, storyboard.overview].compactMap { $0.frame(at: time, duration: duration) }
        updateImage()
        loadSheets()
    }

    func reset() {
        loadTask?.cancel()
        loadTask = nil
        storyboard = nil
        image = nil
        wanted = []
        sheets = [:]
        sheetOrder = []
        failedSheets = []
    }

    private func updateImage() {
        for frame in wanted {
            guard let sheet = sheets[frame.sheetURL], let picture = Self.crop(frame, from: sheet.image) else {
                continue
            }
            image = picture
            return
        }
        image = nil
    }

    /// The overview goes first: one small image that covers the whole video.
    private var nextSheet: URL? {
        wanted.reversed().map(\.sheetURL).first { sheets[$0] == nil && !failedSheets.contains($0) }
    }

    private func loadSheets() {
        guard loadTask == nil, nextSheet != nil else { return }
        loadTask = Task { [weak self, fetch] in
            while let url = self?.nextSheet {
                let sheet = await Self.sheet(at: url, fetch: fetch)
                // After a reset, another task may be at work already.
                guard !Task.isCancelled, let self else { return }
                if let sheet { self.store(sheet, for: url) } else { self.failedSheets.insert(url) }
                self.updateImage()
            }
            self?.loadTask = nil
        }
    }

    private func store(_ sheet: Sheet, for url: URL) {
        sheets[url] = sheet
        sheetOrder.append(url)
        if sheetOrder.count > Self.maxSheets { sheets[sheetOrder.removeFirst()] = nil }
    }

    // MARK: - Images

    /// `nonisolated`, so that decoding doesn't hold up the drag.
    nonisolated private static func sheet(
        at url: URL, fetch: @Sendable (URL) async throws -> Data
    ) async -> Sheet? {
        guard let data = try? await fetch(url) else { return nil }
        return decode(data)
    }

    nonisolated static func decode(_ data: Data) -> Sheet? {
        let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let image = CGImageSourceCreateImageAtIndex(source, 0, options)
        else { return nil }
        return Sheet(image: image)
    }

    /// Nil when the sheet ends before the frame: the last sheet only has the rows it needs.
    nonisolated static func crop(_ frame: Storyboard.Frame, from sheet: CGImage) -> CGImage? {
        let area = CGRect(x: frame.x, y: frame.y, width: frame.width, height: frame.height)
        guard CGRect(x: 0, y: 0, width: sheet.width, height: sheet.height).contains(area) else { return nil }
        return sheet.cropping(to: area)
    }
}
