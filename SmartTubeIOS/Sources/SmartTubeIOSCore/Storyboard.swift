import Foundation

// MARK: - Storyboard

/// The small pictures YouTube makes of a video for its progress bar. They come as sheets: images
/// that hold a grid of frames.
public struct Storyboard: Sendable, Equatable {

    /// All frames of one size.
    public struct Level: Sendable, Equatable {
        public let frameWidth: Int
        public let frameHeight: Int
        public let frameCount: Int
        public let columns: Int
        public let rows: Int
        /// Seconds between frames. Nil when they are spread evenly over the whole video.
        public let interval: TimeInterval?
        /// The address of a sheet, with `sheetPlaceholder` where its number goes.
        let sheetAddress: String

        static let sheetPlaceholder = "$M"

        /// The frame shown at `time` in a video of `duration` seconds.
        public func frame(at time: TimeInterval, duration: TimeInterval) -> Frame? {
            let step = interval ?? duration / Double(frameCount)
            guard step > 0, time.isFinite else { return nil }
            let index = Int(min(max(time / step, 0), Double(frameCount - 1)))
            let perSheet = columns * rows
            let sheet = index / perSheet
            guard let url = URL(string: sheetAddress.replacingOccurrences(of: Self.sheetPlaceholder, with: "\(sheet)"))
            else { return nil }
            let position = index % perSheet
            return Frame(
                sheetURL: url, x: position % columns * frameWidth, y: position / columns * frameHeight,
                width: frameWidth, height: frameHeight)
        }
    }

    /// Where to find one frame: a rectangle, in pixels from the top left, of a sheet.
    public struct Frame: Sendable, Equatable {
        public let sheetURL: URL
        public let x: Int
        public let y: Int
        public let width: Int
        public let height: Int
    }

    /// Tiny frames of the whole video, usually in a single sheet.
    public let overview: Level
    /// The largest frames.
    public let detail: Level

    /// Reads YouTube's description: an address, then one part for each level, all separated by "|".
    /// A level is `width#height#count#columns#rows#interval in ms#sheet name#signature`.
    public init?(spec: String) {
        let parts = spec.components(separatedBy: "|")
        let levels = parts.dropFirst().enumerated().compactMap { index, part -> Level? in
            let fields = part.components(separatedBy: "#")
            guard fields.count >= 8 else { return nil }
            let numbers = fields.prefix(6).compactMap { Int($0) }
            guard numbers.count == 6, numbers[0...4].allSatisfy({ $0 > 0 }) else { return nil }
            let address = parts[0]
                .replacingOccurrences(of: "$L", with: "\(index)")
                .replacingOccurrences(of: "$N", with: fields[6])
            // Escaped, so that a "$M" in the signature isn't taken for the sheet number.
            let signature = fields[7].replacingOccurrences(of: "$", with: "%24")
            return Level(
                frameWidth: numbers[0], frameHeight: numbers[1], frameCount: numbers[2], columns: numbers[3],
                rows: numbers[4], interval: numbers[5] > 0 ? Double(numbers[5]) / 1000 : nil,
                sheetAddress: address + (address.contains("?") ? "&" : "?") + "sigh=" + signature)
        }
        guard let overview = levels.first, let detail = levels.last else { return nil }
        self.overview = overview
        self.detail = detail
    }

    /// Reads the storyboard of a `/player` response. Live streams have another kind, which is left out.
    init?(playerResponse json: [String: Any]) {
        let renderer = (json["storyboards"] as? [String: Any])?["playerStoryboardSpecRenderer"] as? [String: Any]
        guard let spec = renderer?["spec"] as? String else { return nil }
        self.init(spec: spec)
    }
}
