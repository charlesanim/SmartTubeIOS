import Foundation

// MARK: - HLS segment durations

/// Completes the per-quality playlists in which YouTube lists segments without the required
/// `#EXTINF` durations. Players reject those (AVPlayer with CoreMediaErrorDomain -12881).
/// The duration comes from the `/len/{ms}/` part of each address.
///
/// Returns master playlists, which have no durations either, and complete ones unchanged.
/// A live playlist isn't marked as ended, and keeps counting its segments.
public func addHLSSegmentDurations(to playlist: String, isLive: Bool = false) -> String {
    let listsVariants = playlist.contains("#EXT-X-STREAM-INF") || playlist.contains("#EXT-X-MEDIA:")
    guard !listsVariants, !playlist.contains("#EXTINF") else { return playlist }

    let lines = playlist.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map {
        $0.trimmingCharacters(in: .whitespaces)
    }
    let segments = lines.filter { !$0.isEmpty && !$0.hasPrefix("#") }
    guard lines.first == "#EXTM3U", let first = segments.first else { return playlist }

    func pathNumber(_ name: String, in address: String) -> Int? {
        guard let start = address.range(of: "/\(name)/") else { return nil }
        return Int(address[start.upperBound...].prefix { $0 != "/" })
    }
    func duration(of address: String) -> Double {
        pathNumber("len", in: address).flatMap { $0 > 0 ? Double($0) / 1000 : nil } ?? 4
    }

    let longest = segments.map(duration).reduce(4, max)
    var header = [
        ("#EXT-X-TARGETDURATION", "\(Int(longest.rounded(.up)))"), ("#EXT-X-VERSION", "3"),
        ("#EXT-X-MEDIA-SEQUENCE", "\(isLive ? pathNumber("sq", in: first) ?? 0 : 0)"),
    ]
    header.removeAll { tag, _ in lines.contains { $0.hasPrefix(tag + ":") } }

    var result = ["#EXTM3U"] + header.map { "\($0):\($1)" }
    for line in lines.dropFirst() {
        if !line.isEmpty, !line.hasPrefix("#") {
            result.append("#EXTINF:\(String(format: "%.6f", duration(of: line))),")
        }
        result.append(line)
    }
    if !isLive, !lines.contains("#EXT-X-ENDLIST") { result.append("#EXT-X-ENDLIST") }
    return result.joined(separator: "\n")
}
