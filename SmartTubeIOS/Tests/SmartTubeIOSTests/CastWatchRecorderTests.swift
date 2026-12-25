import Foundation
import Testing

@testable import SmartTubeIOS
@testable import SmartTubeIOSCore

@MainActor
@Suite("CastWatchRecorder", .serialized)
struct CastWatchRecorderTests {
    private let video = Video(id: "cast-recorder", title: "T", channelTitle: "C", duration: 100)
    private let positions = VideoStateStore(suiteName: "test-\(UUID().uuidString)")

    private let silence = AsyncStream<Void>.makeStream()

    /// YouTube never answers, which must not hold up what is saved on the phone.
    private func makeRecorder(isEnabled: @escaping @MainActor () -> Bool = { true }) -> CastWatchRecorder {
        CastWatchRecorder(
            api: InnerTubeAPI(), positions: positions,
            findTrackingURLs: { [silence] _ in
                for await _ in silence.stream {}
                return nil
            },
            isEnabled: isEnabled)
    }

    @Test("Resumes where the user left off, also after seeking back")
    func savesLastPosition() async {
        let recorder = makeRecorder()
        recorder.record(video, load: 1, position: 50, duration: 100)
        #expect(await recorder.savedPosition(of: video.id) == 50)
        recorder.recordSeek(to: 10, from: 50, duration: 100)
        recorder.finish(position: 10, duration: 100)
        #expect(await recorder.savedPosition(of: video.id) == 10)
    }

    @Test("A finished video starts over, and a missing end position changes nothing")
    func handlesEnd() async {
        let recorder = makeRecorder()
        recorder.record(video, load: 1, position: 50, duration: 100)
        recorder.finish(position: 0, duration: 100)
        #expect(await recorder.savedPosition(of: video.id) == 50)
        recorder.record(video, load: 2, position: 60, duration: 100)
        recorder.finish(position: 100, duration: 100)
        #expect(await recorder.savedPosition(of: video.id) == 0)
    }

    @Test("Saves nothing while the history is off, also when that changes halfway")
    func respectsHistorySetting() async {
        var isEnabled = false
        let recorder = makeRecorder { isEnabled }
        recorder.record(video, load: 1, position: 50, duration: 100)
        recorder.finish(position: 60, duration: 100)
        #expect(await recorder.savedPosition(of: video.id) == 0)
        isEnabled = true
        recorder.record(video, load: 2, position: 50, duration: 100)
        isEnabled = false
        recorder.finish(position: 60, duration: 100)
        #expect(await recorder.savedPosition(of: video.id) == 50)
    }

    @Test("A report without a position keeps the saved one")
    func ignoresUnknownPosition() async {
        let recorder = makeRecorder()
        recorder.record(video, load: 1, position: 50, duration: 100)
        recorder.record(video, load: 2, position: 0, duration: 100)
        #expect(await recorder.savedPosition(of: video.id) == 50)
    }
}
