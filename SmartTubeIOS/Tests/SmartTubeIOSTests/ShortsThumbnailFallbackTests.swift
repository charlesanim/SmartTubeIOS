import Foundation
import Testing

@testable import SmartTubeIOSCore

// i.ytimg.com has no `oardefault.jpg` for many Shorts, so their cards need a chain of
// other portrait thumbnails. `ImageStoreTests` covers how a missing one is skipped.

@Suite("Shorts thumbnail fallbacks")
struct ShortsThumbnailFallbackTests {
    @Test("Shorts fall back from the cover to the generated portrait frame, then hqdefault")
    func portraitFallbackOrder() {
        let video = Video(id: "abcdefghijk", title: "", channelTitle: "", isShort: true, hasPortraitThumbnail: true)
        let names = video.portraitThumbnailFallbackURLs(excluding: video.portraitThumbnailURL)
            .map(\.lastPathComponent)
        #expect(names == ["oar2.jpg", "hqdefault.jpg"])
    }

    @Test("an API-provided Short thumbnail keeps the whole portrait chain as fallbacks")
    func portraitFallbacksAfterAPIThumbnail() {
        let api = URL(string: "https://i.ytimg.com/vi/abcdefghijk/hq2.jpg?sqp=x")!
        let video = Video(id: "abcdefghijk", title: "", channelTitle: "", thumbnailURL: api, isShort: true)
        let names = video.portraitThumbnailFallbackURLs(excluding: api).map(\.lastPathComponent)
        #expect(names == ["oardefault.jpg", "oar2.jpg", "hqdefault.jpg"])
    }
}
