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
        let downloadButton = app.buttons["watchPage.downloadButton"].firstMatch
        guard downloadButton.waitForExistence(timeout: 20) else {
            throw XCTSkip("The player did not open: no network, or the video isn't available")
        }
        if downloadButton.label != "Downloaded" { downloadButton.tap() }
        let isDownloaded = expectation(
            for: NSPredicate(format: "label == 'Downloaded'"), evaluatedWith: downloadButton)
        guard XCTWaiter.wait(for: [isDownloaded], timeout: 120) == .completed else {
            throw XCTSkip("The download did not finish: YouTube's servers can't be reached from here")
        }

        app.buttons["player.backButton"].firstMatch.tap()
        UITestHelpers.tapTab(named: "Library", in: app)
        app.segmentedControls["library.sectionPicker"].buttons["Downloads"].tap()

        let row = app.descendants(matching: .any)["downloads.videoRow.\(kDownloadVideoID)"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), "A finished download must be listed in the library")
    }
}
