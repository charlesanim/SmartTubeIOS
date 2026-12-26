import Foundation

// MARK: - DownloadSource

/// The files that make up a download: a video and its sound, or one file with both.
public struct DownloadSource: Sendable, Equatable {
    public let videoURL: URL
    /// Nil when `videoURL` has the sound too.
    public let audioURL: URL?

    public var parts: [DownloadJob.Part] {
        [videoURL, audioURL].compactMap { $0 }.map { url in
            // The length of the content, in the address of nearly every stream.
            let length = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                .first { $0.name == "clen" }?.value
            return DownloadJob.Part(url: url, size: length.flatMap { Int64($0) })
        }
    }
}

extension PlayerInfo {
    /// The best streams that every iPhone can play from a file, up to `maxHeight` lines. If all are
    /// larger, the smallest one.
    ///
    /// Only H.264 with AAC: AV1 needs a recent iPhone, and VP9 doesn't go into an MP4 for AVPlayer.
    public func downloadSource(maxHeight: Int) -> DownloadSource? {
        let playable = formats.filter { $0.url != nil && $0.mimeType.hasPrefix("video/mp4") && $0.isH264 }
        let video = playable.filter { !$0.hasSound && $0.lines > 0 }.best(maxHeight: maxHeight)
        let audio =
            formats
            .filter { $0.url != nil && $0.mimeType.hasPrefix("audio/mp4") && $0.mimeType.contains("mp4a") }
            .max { ($0.originalSoundRank, $0.bitrate ?? 0) < ($1.originalSoundRank, $1.bitrate ?? 0) }
        if let videoURL = video?.url, let audioURL = audio?.url {
            return DownloadSource(videoURL: videoURL, audioURL: audioURL)
        }
        return playable.filter(\.hasSound).best(maxHeight: maxHeight)?.url
            .map { DownloadSource(videoURL: $0, audioURL: nil) }
    }
}

extension [VideoFormat] {
    fileprivate func best(maxHeight: Int) -> VideoFormat? {
        filter { $0.lines <= maxHeight }.max { ($0.lines, $0.bitrate ?? 0) < ($1.lines, $1.bitrate ?? 0) }
            ?? self.min { ($0.lines, $0.bitrate ?? 0) < ($1.lines, $1.bitrate ?? 0) }
    }
}

extension VideoFormat {
    fileprivate var isH264: Bool { mimeType.contains("avc1") }

    /// Two codecs, as in `video/mp4; codecs="avc1.42001E, mp4a.40.2"`.
    fileprivate var hasSound: Bool { mimeType.contains(", ") }

    /// What "1080p" counts, also for a vertical video, which is 1920 high.
    fileprivate var lines: Int { width > 0 ? min(width, height) : height }

    /// Prefers the original soundtrack to dubbed ones and to versions with evened-out volume.
    /// YouTube names them in the URL, for example `xtags=acont=dubbed:lang=es-US` and `xtags=drc=1`.
    fileprivate var originalSoundRank: Int {
        guard let url,
            let tags = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                .first(where: { $0.name == "xtags" })?.value
        else { return 2 }
        if tags.contains("acont="), !tags.contains("acont=original") { return 0 }
        return tags.contains("drc=1") ? 1 : 2
    }
}
