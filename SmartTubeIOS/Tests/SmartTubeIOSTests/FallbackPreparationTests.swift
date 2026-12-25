import Foundation
import Testing

@testable import SmartTubeIOS
@testable import SmartTubeIOSCore

/// What `loadAsync` prepares before it asks for streams, so that it also holds when a
/// fallback client plays the video.
@Suite("Preparation for the fallback clients")
@MainActor
struct FallbackPreparationTests {

    private let video = Video(id: "v", title: "T", channelTitle: "C")

    private func makeViewModel() -> PlaybackViewModel {
        let vm = PlaybackViewModel(api: InnerTubeAPI())
        vm.currentVideo = video
        return vm
    }

    private func cached(_ segments: [SponsorSegment]?, isStale: Bool = false) -> CachedVideoData {
        CachedVideoData(
            playerInfo: nil, trackingURLs: nil, nextInfo: nil, endCards: nil, sponsorSegments: segments,
            deArrowBranding: nil, staleFields: isStale ? [.sponsorSegments] : [])
    }

    @Test("Resumes where the user left off")
    func restoresPosition() async {
        let store = VideoStateStore(suiteName: "test-\(UUID().uuidString)")
        await store.save(videoId: "v", position: 60, duration: 600)
        let vm = makeViewModel()
        await vm.loadSavedPosition(for: video, from: store)
        #expect(vm.savedPositionToRestore == 60)
    }

    @Test("A video without a saved position doesn't start at the previous one's")
    func clearsPosition() async {
        let vm = makeViewModel()
        vm.savedPositionToRestore = 60
        await vm.loadSavedPosition(for: video, from: VideoStateStore(suiteName: "test-\(UUID().uuidString)"))
        #expect(vm.savedPositionToRestore == nil)
    }

    @Test("A lookup that finishes after another video was opened changes nothing")
    func ignoresLatePosition() async {
        let store = VideoStateStore(suiteName: "test-\(UUID().uuidString)")
        await store.save(videoId: "v", position: 60, duration: 600)
        let vm = makeViewModel()
        vm.currentVideo = Video(id: "other", title: "T", channelTitle: "C")
        await vm.loadSavedPosition(for: video, from: store)
        #expect(vm.savedPositionToRestore == nil)
    }

    @Test("Cached sponsor segments apply at once; missing and stale ones are fetched")
    func appliesSponsorSegments() {
        let vm = makeViewModel()
        vm.settings.sponsorBlockEnabled = true
        let segment = SponsorSegment(start: 10, end: 40, category: .sponsor)
        #expect(vm.applyCachedSponsorSegments(cached([segment]), for: video))
        #expect(vm.sponsorSegments.map(\.start) == [10])
        #expect(!vm.applyCachedSponsorSegments(cached([segment], isStale: true), for: video))
        #expect(vm.sponsorSegments.map(\.start) == [10])
        #expect(!vm.applyCachedSponsorSegments(cached(nil), for: video))
        #expect(vm.sponsorSegments.isEmpty)
    }
}
