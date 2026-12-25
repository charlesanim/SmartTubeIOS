import Foundation
import Testing

@testable import SmartTubeIOS
@testable import SmartTubeIOSCore

private actor FakeVotes: VoteCountsFetching {
    private(set) var requests: [String] = []
    private var failuresLeft: Int

    init(failures: Int = 0) { failuresLeft = failures }

    func fetchVotes(videoId: String) throws -> VoteCounts? {
        requests.append(videoId)
        if failuresLeft > 0 {
            failuresLeft -= 1
            throw URLError(.timedOut)
        }
        return VoteCounts(likes: videoId.count, dislikes: 1)
    }
}

@MainActor
@Suite("VoteCountsController")
struct VoteCountsControllerTests {

    @Test("Counts belong to the video they were loaded for")
    func countsFollowTheVideo() async {
        let controller = VoteCountsController(service: FakeVotes())
        controller.load(videoId: "a")
        await controller.loadTask?.value
        #expect(controller.counts(for: "a") == VoteCounts(likes: 1, dislikes: 1))
        #expect(controller.counts(for: "bb") == nil)

        controller.load(videoId: "bb")
        #expect(controller.counts(for: "a") == nil)
        await controller.loadTask?.value
        #expect(controller.counts(for: "bb") == VoteCounts(likes: 2, dislikes: 1))
    }

    @Test("A video is fetched once")
    func fetchesOnce() async {
        let service = FakeVotes()
        let controller = VoteCountsController(service: service)
        controller.load(videoId: "a")
        controller.load(videoId: "a")
        await controller.loadTask?.value
        controller.load(videoId: "a")
        #expect(await service.requests == ["a"])
    }

    @Test("A late answer for the previous video is dropped")
    func dropsLateAnswer() async {
        let controller = VoteCountsController(service: FakeVotes())
        controller.load(videoId: "a")
        let first = controller.loadTask
        controller.load(videoId: "bb")
        await first?.value
        await controller.loadTask?.value
        #expect(controller.counts(for: "bb") == VoteCounts(likes: 2, dislikes: 1))
    }

    @Test("A replaced request that fails doesn't affect a newer one for the same video")
    func ignoresReplacedFailure() async {
        let controller = VoteCountsController(service: FakeVotes(failures: 1))
        controller.load(videoId: "a")
        let first = controller.loadTask
        controller.load(videoId: "bb")
        controller.load(videoId: "a")
        await first?.value
        await controller.loadTask?.value
        #expect(controller.counts(for: "a") == VoteCounts(likes: 1, dislikes: 1))
    }

    @Test("A failed fetch is retried on the next load")
    func retriesAfterFailure() async {
        let controller = VoteCountsController(service: FakeVotes(failures: 1))
        controller.load(videoId: "a")
        await controller.loadTask?.value
        #expect(controller.counts(for: "a") == nil)
        controller.load(videoId: "a")
        await controller.loadTask?.value
        #expect(controller.counts(for: "a") != nil)
    }
}
