import Foundation
import Testing

@testable import SmartTubeIOSCore

private func json(_ text: String) throws -> [String: Any] {
    try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
}

// MARK: - Storyboard

@Suite("Storyboard")
struct StoryboardTests {
    /// From a `/player` response of December 2026, with shorter signatures.
    private let spec =
        "https://i.ytimg.com/sb/dQw4w9WgXcQ/storyboard3_L$L/$N.jpg?sqp=abc"
        + "|48#27#100#10#10#0#default#rs$AOn4a|80#45#108#10#10#2000#M$M#rs$AOn4b|160#90#108#5#5#2000#M$M#rs$AOn4c"

    private func area(_ frame: Storyboard.Frame) -> CGRect {
        CGRect(x: frame.x, y: frame.y, width: frame.width, height: frame.height)
    }

    @Test("The large frames come from the last level")
    func detail() throws {
        let storyboard = try #require(Storyboard(spec: spec))
        // Frame 26: the second sheet, second frame.
        let frame = try #require(storyboard.detail.frame(at: 53.9, duration: 213))
        #expect(
            frame.sheetURL.absoluteString
                == "https://i.ytimg.com/sb/dQw4w9WgXcQ/storyboard3_L2/M1.jpg?sqp=abc&sigh=rs%24AOn4c")
        #expect(area(frame) == CGRect(x: 160, y: 0, width: 160, height: 90))
        let lower = try #require(storyboard.detail.frame(at: 14, duration: 213))
        #expect(area(lower) == CGRect(x: 320, y: 90, width: 160, height: 90))
    }

    @Test("The overview spreads its frames over the video")
    func overview() throws {
        let storyboard = try #require(Storyboard(spec: spec))
        let frame = try #require(storyboard.overview.frame(at: 106.5, duration: 213))
        #expect(frame.sheetURL.lastPathComponent == "default.jpg")
        #expect(area(frame) == CGRect(x: 0, y: 135, width: 48, height: 27))
        #expect(storyboard.overview.frame(at: 0, duration: 0) == nil)
    }

    @Test("Times outside the video use the nearest frame")
    func limits() throws {
        let detail = try #require(Storyboard(spec: spec)).detail
        #expect(detail.frame(at: -5, duration: 213) == detail.frame(at: 0, duration: 213))
        #expect(detail.frame(at: 9999, duration: 213) == detail.frame(at: 214, duration: 213))
    }

    @Test("Other content is refused", arguments: ["", "https://example.com", "https://example.com|48#27#0#1#1#0#a#b"])
    func invalid(spec: String) {
        #expect(Storyboard(spec: spec) == nil)
    }

    @Test("It is found in the player response")
    func response() throws {
        let response = try json(
            #"{"storyboards": {"playerStoryboardSpecRenderer": {"spec": "https://a.b/$L$N|1#2#3#4#5#6#n#s"}}}"#)
        #expect(Storyboard(playerResponse: response)?.detail.frameHeight == 2)
        #expect(Storyboard(playerResponse: [:]) == nil)
    }
}

// MARK: - Heatmap

@Suite("Heatmap")
struct HeatmapTests {
    /// Cut down from a WEB `/next` response of December 2026.
    @Test("Points and the most replayed part are read")
    func parses() throws {
        let response = try json(
            """
            {"frameworkUpdates": {"entityBatchUpdate": {"mutations": [
              {"payload": {"macroMarkersListEntity": {"markersList": {"markerType": "MARKER_TYPE_CHAPTERS"}}}},
              {"payload": {"macroMarkersListEntity": {"markersList": {
                "markerType": "MARKER_TYPE_HEATMAP",
                "markers": [
                  {"startMillis": "0", "durationMillis": "2000", "intensityScoreNormalized": 1},
                  {"startMillis": "2000", "durationMillis": "2000", "intensityScoreNormalized": 0.25}],
                "markersDecoration": {"timedMarkerDecorations": [
                  {"visibleTimeRangeStartMillis": 0, "visibleTimeRangeEndMillis": 6420}]}}}}}]}}}
            """)
        let heatmap = try #require(Heatmap(nextResponse: response))
        #expect(heatmap.points == [.init(time: 1, intensity: 1), .init(time: 3, intensity: 0.25)])
        #expect(heatmap.mostReplayed == 0...6.42)
        #expect(Heatmap(nextResponse: [:]) == nil)
    }

    @Test("Entries cached before the graph existed still load")
    func oldCacheEntry() throws {
        let old = Data(#"{"relatedVideos": [], "likeStatus": {"none": {}}, "chapters": []}"#.utf8)
        #expect(try JSONDecoder().decode(NextInfo.self, from: old).heatmap == nil)
    }
}

// MARK: - Transcript

@Suite("Transcript")
struct TranscriptTests {
    /// Automatic captions: a window event without text, words with offsets, and line breaks of their own.
    private func transcript() throws -> Transcript {
        try Transcript(
            json3: Data(
                """
                {"wireMagic": "pb3", "events": [
                  {"tStartMs": 0, "dDurationMs": 9000, "id": 1, "wpWinPosId": 1},
                  {"tStartMs": 160, "dDurationMs": 4000, "wWinId": 1,
                   "segs": [{"utf8": "never"}, {"utf8": " gonna", "tOffsetMs": 300}]},
                  {"tStartMs": 2380, "dDurationMs": 10, "wWinId": 1, "aAppend": 1, "segs": [{"utf8": "\\n"}]},
                  {"tStartMs": 2390, "dDurationMs": 4000, "segs": [{"utf8": "give\\nyou up"}]},
                  {"tStartMs": 5000, "dDurationMs": 4000, "segs": [{"utf8": "Déjà vu"}]}]}
                """.utf8))
    }

    @Test("Lines are read without the empty events")
    func lines() throws {
        let transcript = try transcript()
        #expect(transcript.lines.map(\.text) == ["never gonna", "give you up", "Déjà vu"])
        #expect(transcript.lines.map(\.id) == [0, 1, 2])
        #expect(transcript.lines[1].startTime == 2.39)
        #expect(transcript.line(at: 0) == nil)
        #expect(transcript.line(at: 4)?.id == 1)
    }

    @Test(
        "Search ignores case and accents, and finds phrases across lines",
        arguments: [
            ("GONNA", [0]), ("deja", [2]), ("gonna  give", [0]), ("you", [1]), ("absent", []), (" ", [0, 1, 2]),
        ])
    func search(query: String, ids: [Int]) throws {
        #expect(try transcript().lines(matching: query).map(\.id) == ids)
    }

    private func track(_ language: String, isAutomatic: Bool = false) throws -> CaptionTrack {
        CaptionTrack(
            id: (isAutomatic ? "a." : ".") + language,
            baseURL: try #require(URL(string: "https://example.com/timedtext?lang=\(language)&fmt=vtt")),
            name: language, languageCode: language, isAutoGenerated: isAutomatic)
    }

    @Test("The track is asked for in the other format")
    func address() throws {
        #expect(
            try track("en").transcriptURL?.absoluteString == "https://example.com/timedtext?lang=en&fmt=json3")
    }

    @Test("The shown track, then the viewer's language, then the spoken one")
    func preferredTrack() throws {
        let (german, english, automatic) = (try track("de"), try track("en-GB"), try track("en", isAutomatic: true))
        let tracks = [german, automatic, english]
        #expect(tracks.preferredForTranscript(selected: german, languages: ["en-US"]) == german)
        #expect(tracks.preferredForTranscript(selected: nil, languages: ["en-US"]) == english)
        #expect(tracks.preferredForTranscript(selected: nil, languages: ["fr", "de-AT"]) == german)
        #expect(tracks.preferredForTranscript(selected: nil, languages: ["fr"]) == automatic)
        #expect([CaptionTrack]().preferredForTranscript(selected: nil) == nil)
    }
}
