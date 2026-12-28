import XCTest

/// Opt-in unsigned simulator test. The browser check uses its own temporary directory.
final class MediaBrowserUITests: XCTestCase {
    @MainActor
    func testBrowserChecksFilesWithoutOpeningTheSystemPicker() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let restore = app.buttons["studio.showAllViews"]
        if restore.waitForExistence(timeout: 3) { restore.tap() }
        XCTAssertTrue(app.buttons["studio.surface.arrange"].waitForExistence(timeout: 15))
        let elements = app.descendants(matching: .any)
        for id in ["studio.songMenu", "studio.song.mediaBrowser", "studio.browser.tools", "studio.browser.check"] {
            let item = elements[id]
            XCTAssertTrue(item.wait(for: \.isHittable, toEqual: true, timeout: 8), id)
            XCTAssertTrue(item.wait(for: \.isEnabled, toEqual: true, timeout: 8), id)
            item.tap()
        }
        let result = elements["studio.browser.checkResult"]
        XCTAssertTrue(result.waitForExistence(timeout: 30))
        let label = result.label
        XCTAssertTrue(label.contains("Test files passed"), label)
        XCTAssertTrue(label.contains("Offline WAV preview"), label)
        XCTAssertTrue(label.contains("524288"), label)
        let dismiss = app.buttons["Dismiss Check"]
        if !dismiss.isHittable { app.swipeUp() }
        XCTAssertTrue(dismiss.wait(for: \.isHittable, toEqual: true, timeout: 5))
        dismiss.tap()
        XCTAssertTrue(result.waitForNonExistence(timeout: 5))
    }
}
