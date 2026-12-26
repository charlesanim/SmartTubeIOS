import Foundation
import Testing

@testable import SmartTubeIOS
@testable import SmartTubeIOSCore

@Suite("LiveChatParser")
struct LiveChatParserTests {

    private func json(_ text: String) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    private func next(chat: String) throws -> [String: Any] {
        try json(
            #"{"contents":{"twoColumnWatchNextResults":{"conversationBar":{"liveChatRenderer":\#(chat)}}}}"#)
    }

    @Test("Finds the token of a live chat, but not of a replay")
    func token() throws {
        let continuations = #""continuations":[{"reloadContinuationData":{"continuation":"T1"}}]"#
        #expect(LiveChatParser.token(from: try next(chat: "{\(continuations)}")) == "T1")
        #expect(LiveChatParser.token(from: try next(chat: #"{"isReplay":true,\#(continuations)}"#)) == nil)
        #expect(LiveChatParser.token(from: try json("{}")) == nil)
    }

    @Test("Reads messages, emoji, the pinned banner and the next poll")
    func page() throws {
        let page = LiveChatParser.page(
            from: try json(
                #"""
                {"continuationContents":{"liveChatContinuation":{
                  "continuations":[{"invalidationContinuationData":
                    {"timeoutMs":10000,"continuation":"T2","invalidationId":{"topic":"x"}}}],
                  "actions":[
                    {"addChatItemAction":{"item":{"liveChatTextMessageRenderer":{
                      "id":"1","authorExternalChannelId":"UCann","authorName":{"simpleText":"Ann"},
                      "authorPhoto":{"thumbnails":[{"url":"https://a/s"},{"url":"https://a/l"}]},
                      "message":{"runs":[{"text":"hi "},{"emoji":{"emojiId":"😀","shortcuts":[":grin:"]}},
                        {"emoji":{"emojiId":"UC/1","isCustomEmoji":true,"shortcuts":[":wave:"]}}]}}}}},
                    {"addBannerToLiveChatCommand":{"bannerRenderer":{"liveChatBannerRenderer":{"actionId":"B1","contents":
                      {"liveChatTextMessageRenderer":{"id":"2","authorName":{"simpleText":"Host"},
                        "message":{"runs":[{"text":"Welcome"}]}}}}}}},
                    {"removeBannerForLiveChatCommand":{"targetActionId":"B1"}},
                    {"addChatItemAction":{"item":{"liveChatMembershipItemRenderer":{"id":"3"}}}},
                    {"removeChatItemAction":{"targetItemId":"1"}},
                    {"markChatItemsByAuthorAsDeletedAction":{"externalChannelId":"UCbad"}}
                  ]}}}
                """#))
        #expect(
            page.events == [
                .message(
                    LiveChatMessage(
                        id: "1", author: "Ann", authorChannelId: "UCann",
                        authorAvatarURL: URL(string: "https://a/l"), text: "hi 😀:wave:")),
                .pin(
                    LiveChatMessage(id: "2", author: "Host", authorAvatarURL: nil, text: "Welcome"), bannerId: "B1"),
                .unpin(bannerId: "B1"),
                .removeMessage(id: "1"),
                .removeMessages(authorChannelId: "UCbad"),
            ])
        #expect(page.continuation == "T2")
        #expect(page.pollDelay == .seconds(10))
    }

    @Test("A sent message counts only when YouTube returns it")
    func sent() throws {
        let item = #"{"liveChatTextMessageRenderer":{"id":"9","message":{"runs":[{"text":"hi"}]}}}"#
        let events = try LiveChatParser.sent(from: json(#"{"actions":[{"addChatItemAction":{"item":\#(item)}}]}"#))
        #expect(events == [.message(LiveChatMessage(id: "9", author: "", authorAvatarURL: nil, text: "hi"))])
        #expect(throws: PublicPostError.refused(reason: "Slow mode", status: nil)) {
            try LiveChatParser.sent(
                from: json(
                    #"{"errorMessage":{"liveChatTextActionsErrorMessageRenderer":{"errorText":{"runs":[{"text":"Slow mode"}]}}}}"#
                ))
        }
        #expect(throws: PublicPostError.unconfirmed) { try LiveChatParser.sent(from: json("{}")) }
    }

    @Test("A response without a continuation ends the session")
    func endOfSession() throws {
        #expect(
            LiveChatParser.page(from: try json("{}"))
                == LiveChatPage(events: [], continuation: nil, pollDelay: nil))
    }
}

// MARK: - Controller

/// Replays scripted answers. When the script runs out, the video has no live chat, which ends `run`.
private actor ScriptedChat: LiveChatService {
    private var pages: [Result<LiveChatPage, URLError>]
    private var tokenFailures: Int
    private(set) var delays: [Duration] = []

    init(_ pages: [Result<LiveChatPage, URLError>], tokenFailures: Int = 0) {
        self.pages = pages
        self.tokenFailures = tokenFailures
    }

    func fetchLiveChatSession(videoId: String) throws -> LiveChatSession? {
        if tokenFailures > 0 {
            tokenFailures -= 1
            throw URLError(.notConnectedToInternet)
        }
        return pages.isEmpty ? nil : LiveChatSession(token: "start", channelId: "UC")
    }
    func sendLiveChatMessage(_ text: String, videoId: String, channelId: String) -> [LiveChatEvent] {
        [
            .message(
                LiveChatMessage(id: "\(videoId)/\(channelId)/\(text)", author: "me", authorAvatarURL: nil, text: text))
        ]
    }
    func fetchLiveChat(continuation: String) throws -> LiveChatPage { try pages.removeFirst().get() }
    func recordSleep(_ delay: Duration) { delays.append(delay) }
    var unusedPages: Int { pages.count }
}

@MainActor
@Suite("LiveChatController")
struct LiveChatControllerTests {

    private func message(_ id: String, from author: String = "a") -> LiveChatMessage {
        LiveChatMessage(id: id, author: author, authorChannelId: author, authorAvatarURL: nil, text: id)
    }

    private func page(_ ids: [String], next: String?, delay: Duration? = .seconds(3)) -> LiveChatPage {
        LiveChatPage(
            events: ids.map { .message(message($0)) },
            continuation: next, pollDelay: delay)
    }

    private func run(
        _ pages: [Result<LiveChatPage, URLError>]
    ) async -> (LiveChatController, [Duration]) {
        let chat = ScriptedChat(pages)
        let controller = LiveChatController(api: chat, sleep: { await chat.recordSleep($0) })
        await controller.run(videoId: "v")
        return (controller, await chat.delays)
    }

    @Test("Waits as long as YouTube asks, reconnects after a session ends, and skips repeats")
    func pollsAndReconnects() async {
        let (controller, delays) = await run([
            .success(page(["1", "2"], next: "b")),
            .success(page(["3"], next: nil)),
            .success(page(["2", "3", "4"], next: nil)),
        ])
        #expect(controller.messages.map(\.id) == ["1", "2", "3", "4"])
        #expect(delays == [.seconds(3), .seconds(5), .seconds(5)])
        #expect(controller.state == .unavailable)
    }

    @Test("A sent message shows up at once, and only in the chat it was written for")
    func sends() async throws {
        let (controller, _) = await run([.success(page(["1"], next: nil))])
        try await controller.send("hi", videoId: "v")
        #expect(controller.messages.map(\.id) == ["1", "v/UC/hi"])
        await #expect(throws: PublicPostError.offline) { try await controller.send("hi", videoId: "other") }
    }

    @Test("Errors back off from 1 s and a good poll resets the delay")
    func backsOff() async {
        let failure = Result<LiveChatPage, URLError>.failure(URLError(.notConnectedToInternet))
        let (_, delays) = await run([
            failure, failure, failure, .success(page([], next: "b")), failure,
        ])
        #expect(delays == [.seconds(1), .seconds(2), .seconds(4), .seconds(3), .seconds(1)])
    }

    @Test("The error delay stops growing at 30 s")
    func backoffIsCapped() {
        var backoff = LiveChatBackoff()
        let delays = (0..<7).map { _ in backoff.nextDelay() }
        #expect(delays.suffix(2) == [.seconds(30), .seconds(30)])
    }

    @Test("A zero poll delay cannot cause a busy loop")
    func enforcesMinimumDelay() async {
        let (_, delays) = await run([
            .success(page([], next: "b", delay: .zero)), .success(page([], next: nil)),
        ])
        #expect(delays.first == .seconds(1))
    }

    @Test("Only the newest messages are kept")
    func trimsHistory() async {
        let ids = (0..<250).map(String.init)
        let (controller, _) = await run([.success(page(ids, next: nil))])
        #expect(controller.messages.count == LiveChatController.maxMessages)
        #expect(controller.messages.last?.id == "249")
    }

    @Test("Removed messages disappear, also when the removal comes later, and stay away")
    func removesMessages() async {
        let (controller, _) = await run([
            .success(
                LiveChatPage(
                    events: [
                        .message(message("1")), .message(message("2", from: "b")), .message(message("3")),
                        .removeMessage(id: "1"),
                    ], continuation: "b", pollDelay: nil)),
            .success(
                LiveChatPage(events: [.removeMessages(authorChannelId: "b")], continuation: nil, pollDelay: nil)),
            .success(page(["1", "2", "3", "4"], next: nil)),
        ])
        #expect(controller.messages.map(\.id) == ["3", "4"])
    }

    @Test("Old message IDs are forgotten")
    func forgetsOldIds() async {
        let ids = (0...LiveChatController.maxSeenIds).map(String.init)
        let (controller, _) = await run([.success(page(ids, next: "b")), .success(page(["1000", "0"], next: nil))])
        #expect(controller.messages.suffix(2).map(\.id) == ["1000", "0"])
    }

    @Test("Reports a live chat only for the video that has one")
    func availability() async {
        let live = LiveChatController(api: ScriptedChat([.success(page([], next: nil))]))
        await live.checkAvailability(videoId: "v")
        #expect(live.isAvailable(for: "v"))
        #expect(!live.isAvailable(for: "other"))

        let notLive = LiveChatController(api: ScriptedChat([]))
        await notLive.checkAvailability(videoId: "v")
        #expect(!notLive.isAvailable(for: "v"))
    }

    @Test("Checking for a live chat goes on after a failure, but not forever")
    func availabilityRetries() async {
        let chat = ScriptedChat([.success(page([], next: nil))], tokenFailures: 2)
        let controller = LiveChatController(api: chat, sleep: { await chat.recordSleep($0) })
        await controller.checkAvailability(videoId: "v")
        #expect(controller.isAvailable(for: "v"))
        #expect(await chat.delays == [.seconds(1), .seconds(2)])

        let offline = ScriptedChat([], tokenFailures: .max)
        let other = LiveChatController(api: offline, sleep: { await offline.recordSleep($0) })
        await other.checkAvailability(videoId: "v")
        #expect(await offline.delays.count == LiveChatController.maxAvailabilityChecks)
    }

    @Test("Reopening the panel starts over, so messages removed in the meantime are gone")
    func reopening() async {
        let chat = ScriptedChat([
            .success(page(["1", "2"], next: "b")), .failure(URLError(.cancelled)),
            .success(page(["2", "3"], next: nil)),
        ])
        // The second pause comes after the failure; the panel closes there.
        let controller = LiveChatController(
            api: chat,
            sleep: {
                await chat.recordSleep($0)
                if await chat.delays.count == 2 { throw CancellationError() }
            })
        await controller.run(videoId: "v")
        #expect(controller.messages.map(\.id) == ["1", "2"])
        await controller.run(videoId: "v")
        #expect(controller.messages.map(\.id) == ["2", "3"])
    }

    @Test("A message still on screen isn't added twice, however old its ID is")
    func skipsVisibleRepeats() async {
        let removed = (0...LiveChatController.maxSeenIds).map { "x\($0)" }
        let events: [LiveChatEvent] =
            [.message(message("1"))] + removed.flatMap { [.message(message($0)), .removeMessage(id: $0)] }
        let (controller, _) = await run([
            .success(LiveChatPage(events: events, continuation: "b", pollDelay: nil)),
            .success(page(["1", "2"], next: nil)),
        ])
        #expect(controller.messages.map(\.id) == ["1", "2"])
    }

    @Test("Cancelling stops the polling")
    func cancellation() async {
        let chat = ScriptedChat([.success(page(["1"], next: "b")), .success(page(["2"], next: "c"))])
        let (waiting, signal) = AsyncStream.makeStream(of: Void.self)
        let controller = LiveChatController(
            api: chat,
            sleep: { _ in
                signal.yield()
                // Waits until the task is cancelled.
                for await _ in AsyncStream<Void>.makeStream().stream {}
                try Task.checkCancellation()
            })
        let task = Task { await controller.run(videoId: "v") }
        for await _ in waiting { break }
        #expect(controller.messages.map(\.id) == ["1"])
        task.cancel()
        await task.value
        #expect(controller.messages.map(\.id) == ["1"])
        #expect(await chat.unusedPages == 1)
    }

    @Test("A pinned message shows even if its ID was seen long ago, until it is unpinned or removed")
    func pinnedMessage() async {
        let ids = (0..<250).map(String.init)
        func events(_ events: LiveChatEvent..., next: String?) -> Result<LiveChatPage, URLError> {
            .success(LiveChatPage(events: events, continuation: next, pollDelay: nil))
        }
        let pin = LiveChatEvent.pin(message("0"), bannerId: "B")
        let (pinned, _) = await run([.success(page(ids, next: "b")), events(pin, next: nil)])
        #expect(pinned.pinned?.id == "0")
        #expect(pinned.messages.count == LiveChatController.maxMessages)

        let (other, _) = await run([events(pin, .unpin(bannerId: "other"), next: nil)])
        #expect(other.pinned?.id == "0")
        let (unpinned, _) = await run([events(pin, .unpin(bannerId: "B"), next: nil)])
        #expect(unpinned.pinned == nil)
        let (removed, _) = await run([events(pin, .removeMessage(id: "0"), next: nil)])
        #expect(removed.pinned == nil)
        let (reconnected, _) = await run([events(pin, next: nil), .success(page(["1"], next: nil))])
        #expect(reconnected.pinned == nil)
    }

    @Test("A session with messages resets the delay even if it ends at once; an empty one doesn't")
    func shortSessions() async {
        let failure = Result<LiveChatPage, URLError>.failure(URLError(.notConnectedToInternet))
        let (_, delays) = await run([
            failure, failure, failure, failure, .success(page([], next: nil)),
            .success(page(["1"], next: nil)), failure,
        ])
        #expect(
            delays == [
                .seconds(1), .seconds(2), .seconds(4), .seconds(8), .seconds(16), .seconds(5), .seconds(1),
            ])
    }
}
