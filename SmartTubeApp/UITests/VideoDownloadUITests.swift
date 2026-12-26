import XCTest

// MARK: - VideoDownloadUITests
//
// Downloads a real, short video from the player and finds it in Library → Downloads.
// Needs the network; skips when YouTube can't be reached.

private let kDownloadVideoID = "JhCjw57u8mQ"

final class VideoDownloadUITests: XCTestCase {

    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = ["--uitesting", "--uitesting-deeplink-video=\(kDownloadVideoID)"]
        app.launch()
    }

    override func tearDownWithError() throws {
        app = nil
    }

    func testDownloadFromPlayerAppearsInLibrary() throws {
        // Everything after this has to work. YouTube answers this address with an empty page.
        guard let url = URL(string: "https://www.youtube.com/generate_204"), (try? Data(contentsOf: url)) != nil else {
            throw XCTSkip("YouTube can't be reached from here")
        }
        let downloadButton = app.buttons["watchPage.downloadButton"].firstMatch
        XCTAssertTrue(downloadButton.waitForExistence(timeout: 20), "The player must offer the download")
        if downloadButton.label != "Downloaded" { downloadButton.tap() }
        let isDownloaded = expectation(
            for: NSPredicate(format: "label == 'Downloaded'"), evaluatedWith: downloadButton)
        XCTAssertEqual(XCTWaiter.wait(for: [isDownloaded], timeout: 120), .completed, "The download must finish")

        app.buttons["player.backButton"].firstMatch.tap()
        UITestHelpers.tapTab(named: "Library", in: app)
        app.segmentedControls["library.sectionPicker"].buttons["Downloads"].tap()

        let row = app.descendants(matching: .any)["downloads.videoRow.\(kDownloadVideoID)"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), "A finished download must be listed in the library")
    }
}
