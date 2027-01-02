import XCTest

/// The mixer on an iPad: a channel's details stand beside the strips, and the faders stay in use.
/// Run on an iPad simulator with the seeded example; the phone's checks are `SurfaceBarUITests`.
final class MixerTabletUITests: XCTestCase {
    @MainActor
    func testDetailsStandBesideTheStrips() throws {
        continueAfterFailure = false
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad, "Needs an iPad")
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-playKeys.shown", "NO"]
        XCUIDevice.shared.orientation = .portrait
        app.launch()
        let restore = app.buttons["studio.showAllViews"]
        if restore.waitForExistence(timeout: 3) { restore.tap() }
        let mixer = app.buttons["studio.surface.mixer"]
        XCTAssertTrue(mixer.waitForExistence(timeout: 15))
        mixer.tap()
        let all = app.descendants(matching: .any)
        let door = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND identifier != %@",
                                                    "studio.mixer.details.", "studio.mixer.details.master")).firstMatch
        XCTAssertTrue(door.waitForExistence(timeout: 6))
        let id = String(door.identifier.dropFirst("studio.mixer.details.".count)), name = door.label
        XCTAssertNotEqual(id, "master")
        let fader = all["studio.mixer.fader." + id], master = all["studio.mixer.fader.master"]
        let level = all["studio.mixer.level." + id], title = all["studio.mixer.detail.title"]
        keep(app, "ipad-mixer")
        let height = fader.frame.height
        door.tap()
        XCTAssertTrue(title.waitForExistence(timeout: 4))
        for orientation in [UIDeviceOrientation.portrait, .landscapeLeft] {
            XCUIDevice.shared.orientation = orientation
            let deadline = ContinuousClock.now.advanced(by: .seconds(8))
            while (app.frame.width > app.frame.height) != orientation.isLandscape, ContinuousClock.now < deadline {
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
            }
            XCTAssertEqual(title.label, name)
            XCTAssertTrue(fader.isHittable)
            XCTAssertTrue(master.isHittable)
            XCTAssertGreaterThanOrEqual(title.frame.minX, master.frame.maxX)
            keep(app, orientation.isLandscape ? "ipad-details-landscape" : "ipad-details")
            if orientation == .portrait { XCTAssertEqual(fader.frame.height, height, accuracy: 1) }
            let before = level.value as? String
            fader.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
                .press(forDuration: 0.05, thenDragTo: fader.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6)),
                       withVelocity: .slow, thenHoldForDuration: 0.1)
            XCTAssertNotEqual(level.value as? String, before)
            fader.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).doubleTap()
        }
        app.buttons["studio.mixer.detail.done"].tap()
        XCTAssertTrue(title.waitForNonExistence(timeout: 4))
        XCTAssertTrue(fader.isHittable)
        XCUIDevice.shared.orientation = .portrait
    }

    @MainActor
    private func keep(_ app: XCUIApplication, _ name: String) {
        let picture = XCTAttachment(screenshot: app.screenshot())
        picture.name = name
        picture.lifetime = .keepAlways
        add(picture)
    }
}
