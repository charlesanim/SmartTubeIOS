import Foundation
import Testing

@testable import SmartTubeIOSCore

@Suite("Choosing the streams to download")
struct DownloadSourceTests {
    private static let h264 = #"video/mp4; codecs="avc1.640028""#
    private static let aac = #"audio/mp4; codecs="mp4a.40.2""#

    private func format(
        _ name: String, _ mimeType: String, width: Int = 0, height: Int = 0, bitrate: Int = 1, query: String = ""
    ) -> VideoFormat {
        VideoFormat(
            label: name, width: width, height: height, fps: 30, mimeType: mimeType,
            url: URL(string: "https://example.com/\(name)\(query)"), bitrate: bitrate)
    }

    private func source(_ formats: [VideoFormat], maxHeight: Int = 1080) -> [String]? {
        PlayerInfo(
            video: Video(id: "id", title: "", channelTitle: ""), formats: formats, hlsURL: nil, dashURL: nil,
            captionTracks: [], trackingURLs: nil, endCards: []
        )
        .downloadSource(maxHeight: maxHeight)
        .map { [$0.videoURL, $0.audioURL].compactMap { $0?.lastPathComponent } }
    }

    private var qualities: [VideoFormat] {
        [
            format("360", Self.h264, width: 640, height: 360),
            format("1080", Self.h264, width: 1920, height: 1080, bitrate: 3),
            format("720", Self.h264, width: 1280, height: 720, bitrate: 2),
            format("sound", Self.aac),
        ]
    }

    @Test(
        "Takes the best quality up to the limit", arguments: [(1080, "1080"), (720, "720"), (480, "360"), (144, "360")])
    func quality(limit: Int, expected: String) {
        #expect(source(qualities, maxHeight: limit) == [expected, "sound"])
    }

    @Test("Skips codecs that older iPhones can't play from a file, whatever their bitrate")
    func onlyH264AndAAC() {
        let others = [
            format("av1", #"video/mp4; codecs="av01.0.08M.08""#, width: 1920, height: 1080, bitrate: 9),
            format("vp9", #"video/webm; codecs="vp9""#, width: 1920, height: 1080, bitrate: 9),
            format("opus", #"audio/webm; codecs="opus""#, bitrate: 9),
            format("ac3", #"audio/mp4; codecs="ec-3""#, bitrate: 9),
        ]
        #expect(source(others + qualities) == ["1080", "sound"])
        #expect(source(others) == nil)
    }

    @Test("A vertical video counts by its short side")
    func vertical() {
        let formats = [
            format("tall1080", Self.h264, width: 1080, height: 1920),
            format("tall720", Self.h264, width: 720, height: 1280),
            format("sound", Self.aac),
        ]
        #expect(source(formats) == ["tall1080", "sound"])
        #expect(source(formats, maxHeight: 720) == ["tall720", "sound"])
    }

    @Test("Prefers the original soundtrack")
    func originalSound() {
        let video = format("video", Self.h264, width: 640, height: 360)
        let dubbed = format("dubbed", Self.aac, bitrate: 9, query: "?xtags=acont%3Ddubbed-auto%3Alang%3Des-US")
        let even = format("even", Self.aac, bitrate: 8, query: "?xtags=drc%3D1")
        let original = format("original", Self.aac, query: "?xtags=acont%3Doriginal%3Alang%3Den-US")
        #expect(source([video, dubbed, even, original]) == ["video", "original"])
        #expect(source([video, dubbed, even]) == ["video", "even"])
        #expect(source([video, dubbed]) == ["video", "dubbed"])
    }

    @Test("Falls back to one file with picture and sound")
    func muxed() {
        let both = format("both", #"video/mp4; codecs="avc1.42001E, mp4a.40.2""#, width: 640, height: 360)
        #expect(source([both]) == ["both"])
        let larger = format(
            "larger", #"video/mp4; codecs="avc1.64001F, mp4a.40.2""#, width: 1280, height: 720, bitrate: 9)
        #expect(source([both, larger]) == ["larger"])
        #expect(source([both, larger], maxHeight: 480) == ["both"])
        #expect(source([both, format("silent", Self.h264, width: 1920, height: 1080)]) == ["both"])
        #expect(source([both] + qualities) == ["1080", "sound"])
    }
}
