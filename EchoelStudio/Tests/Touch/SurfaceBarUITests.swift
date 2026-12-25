import XCTest

/// Use an isolated simulator with the seeded example and no external MIDI routes.
/// A hit must switch views, including when a playable surface sits above the bar.
final class SurfaceBarUITests: XCTestCase {
    @MainActor
    private func launch(largeText: Bool) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                                "-playKeys.shown", "YES", "-playKeys.chords", "YES"]
        if largeText {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        }
        app.launch()
        let restore = app.buttons["studio.showAllViews"]
        if restore.waitForExistence(timeout: 3) { restore.tap() }
        XCTAssertTrue(app.buttons["studio.surface.arrange"].waitForExistence(timeout: 15))
        return app
    }

    @MainActor
    func testSevenViewsWithKeys() {
        checkContacts(in: launch(largeText: false))
    }

    @MainActor
    func testSevenViewsWithKeysAndLargestText() {
        checkContacts(in: launch(largeText: true))
    }

    @MainActor
    private func checkContacts(in app: XCUIApplication) {
        let names = ["instrument", "tracks", "arrange", "session", "mixer", "field", "cycles"]
        let tabs = names.map { app.buttons["studio.surface." + $0] }
        let points = [
            CGVector(dx: 0.50, dy: 0.50), CGVector(dx: 0.12, dy: 0.16),
            CGVector(dx: 0.88, dy: 0.16), CGVector(dx: 0.12, dy: 0.84),
            CGVector(dx: 0.88, dy: 0.84)
        ]
        for (index, button) in tabs.enumerated() {
            XCTAssertTrue(button.isHittable, names[index])
            XCTAssertFalse(button.label.isEmpty)
            let frame = button.frame
            XCTAssertTrue(app.frame.contains(frame), names[index])
            XCTAssertGreaterThanOrEqual(frame.width, 48)
            XCTAssertGreaterThanOrEqual(frame.height, 48)
            for other in tabs.prefix(index) {
                let overlap = frame.intersection(other.frame)
                // Vertically adjacent rows can share a horizontal edge with zero area.
                XCTAssertTrue(overlap.isNull || overlap.width <= 1 || overlap.height <= 1,
                              "Overlapping controls: \(button.identifier), \(other.identifier)")
            }
        }
        // Never tap an already-selected tab. Return to a surface with pads before
        // every target, so even Mixer, Field and Cycle Tones start next to the pads.
        let pads = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label IN %@", ["Chords", "Drum Pads", "Slice Pads"] as NSArray))
            .firstMatch
        for point in points {
            for (index, button) in tabs.enumerated() {
                let origin = index == 0 ? tabs[1] : tabs[0]
                origin.tap()
                XCTAssertTrue(origin.wait(for: \.isSelected, toEqual: true, timeout: 4))
                XCTAssertTrue(pads.waitForExistence(timeout: 3), "Expected playable pads in the seeded example")
                XCTAssertLessThanOrEqual(pads.frame.maxY, button.frame.minY + 1)
                XCTAssertFalse(button.isSelected)
                button.coordinate(withNormalizedOffset: point).tap()
                XCTAssertTrue(button.wait(for: \.isSelected, toEqual: true, timeout: 4),
                              "Missed \(names[index]) at \(point)")
                XCTAssertEqual(tabs.filter { $0.isSelected }.count, 1)
            }
        }
    }

    /// Re-enter the existing scene with pads visible. Check the first touch at the
    /// upper edge of a different tab, then the path back. This cannot observe MIDI.
    @MainActor
    func testTabHitAfterBackgroundAndPadRestoration() {
        let app = launch(largeText: false)
        let instrument = app.buttons["studio.surface.instrument"]
        let mixer = app.buttons["studio.surface.mixer"]
        let pads = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label IN %@", ["Chords", "Drum Pads", "Slice Pads"] as NSArray))
            .firstMatch
        instrument.tap()
        XCTAssertTrue(instrument.wait(for: \.isSelected, toEqual: true, timeout: 4))
        XCTAssertTrue(pads.waitForExistence(timeout: 4))

        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 4) || app.state == .runningBackgroundSuspended)
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 8))
        XCTAssertTrue(instrument.wait(for: \.isSelected, toEqual: true, timeout: 4))
        XCTAssertTrue(pads.waitForExistence(timeout: 4))
        XCTAssertTrue(mixer.wait(for: \.isHittable, toEqual: true, timeout: 4))
        XCTAssertFalse(mixer.isSelected)
        XCTAssertLessThanOrEqual(pads.frame.maxY, mixer.frame.minY + 1)
        mixer.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.10)).tap()
        XCTAssertTrue(mixer.wait(for: \.isSelected, toEqual: true, timeout: 4))
        XCTAssertFalse(instrument.isSelected)
        XCTAssertTrue(pads.waitForNonExistence(timeout: 4))

        instrument.tap()
        XCTAssertTrue(instrument.wait(for: \.isSelected, toEqual: true, timeout: 4))
        XCTAssertFalse(mixer.isSelected)
        XCTAssertTrue(pads.waitForExistence(timeout: 4))
    }

    @MainActor
    func testFirstHitAfterResumeOnEveryTab() {
        checkResumeTargets(in: launch(largeText: false))
    }

    @MainActor
    func testFirstHitAfterResumeOnEveryTabWithLargestText() {
        checkResumeTargets(in: launch(largeText: true))
    }

    @MainActor
    private func checkResumeTargets(in app: XCUIApplication) {
        let names = ["instrument", "tracks", "arrange", "session", "mixer", "field", "cycles"]
        let tabs = names.map { app.buttons["studio.surface." + $0] }
        let pads = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label IN %@", ["Chords", "Drum Pads", "Slice Pads"] as NSArray))
            .firstMatch
        for (index, target) in tabs.enumerated() {
            let origin = index == 0 ? tabs[1] : tabs[0]
            origin.tap()
            XCTAssertTrue(origin.wait(for: \.isSelected, toEqual: true, timeout: 4))
            XCTAssertTrue(pads.waitForExistence(timeout: 4))
            XCUIDevice.shared.press(.home)
            XCTAssertTrue(app.wait(for: .runningBackground, timeout: 4) || app.state == .runningBackgroundSuspended)
            app.activate()
            XCTAssertTrue(app.wait(for: .runningForeground, timeout: 8))
            XCTAssertTrue(origin.wait(for: \.isSelected, toEqual: true, timeout: 4))
            XCTAssertTrue(pads.waitForExistence(timeout: 4))
            XCTAssertTrue(target.wait(for: \.isHittable, toEqual: true, timeout: 4))
            XCTAssertFalse(target.isSelected)
            XCTAssertGreaterThanOrEqual(target.frame.width, 48)
            XCTAssertGreaterThanOrEqual(target.frame.height, 48)
            XCTAssertLessThanOrEqual(pads.frame.maxY, target.frame.minY + 1)
            target.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.10)).tap()
            XCTAssertTrue(target.wait(for: \.isSelected, toEqual: true, timeout: 4), names[index])
            XCTAssertEqual(tabs.filter { $0.isSelected }.count, 1)
            if ["mixer", "field", "cycles"].contains(names[index]) {
                XCTAssertTrue(pads.waitForNonExistence(timeout: 4))
            } else {
                XCTAssertTrue(pads.waitForExistence(timeout: 4))
            }
        }
    }

    @MainActor
    func testArrangeOnlyWithTapsAndLargestText() {
        let app = launch(largeText: true)
        let session = app.buttons["studio.surface.session"]
        session.tap()
        XCTAssertTrue(session.wait(for: \.isSelected, toEqual: true, timeout: 4))
        let song = app.descendants(matching: .any)["studio.songMenu"]
        XCTAssertTrue(song.wait(for: \.isHittable, toEqual: true, timeout: 4))
        song.tap()
        let only = app.descendants(matching: .any)["studio.menuArrangeOnly"]
        XCTAssertTrue(only.wait(for: \.isHittable, toEqual: true, timeout: 4))
        only.tap()
        let restore = app.buttons["studio.showAllViews"]
        XCTAssertTrue(restore.wait(for: \.isHittable, toEqual: true, timeout: 4))
        XCTAssertGreaterThanOrEqual(restore.frame.height, 48)
        XCTAssertTrue(session.waitForNonExistence(timeout: 4))
        XCTAssertGreaterThan(restore.frame.width, app.frame.width * 0.75)
        restore.coordinate(withNormalizedOffset: CGVector(dx: 0.06, dy: 0.5)).tap()
        let arrange = app.buttons["studio.surface.arrange"]
        XCTAssertTrue(arrange.wait(for: \.isSelected, toEqual: true, timeout: 4))
        XCTAssertTrue(session.wait(for: \.isHittable, toEqual: true, timeout: 4))
        session.tap()
        XCTAssertTrue(session.wait(for: \.isSelected, toEqual: true, timeout: 4))
    }

    @MainActor
    func testArrangeOnlyRestoresBarAndSelection() {
        let app = launch(largeText: false)
        let arrange = app.buttons["studio.surface.arrange"]
        arrange.press(forDuration: 1)
        let only = app.descendants(matching: .any)["studio.arrangeOnly"]
        XCTAssertTrue(only.waitForExistence(timeout: 4))
        only.tap()
        let restore = app.buttons["studio.showAllViews"]
        XCTAssertTrue(restore.waitForExistence(timeout: 4))
        XCTAssertTrue(arrange.waitForNonExistence(timeout: 4))
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 4) || app.state == .runningBackgroundSuspended)
        app.activate()
        XCTAssertTrue(restore.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertGreaterThan(restore.frame.width, app.frame.width * 0.75)
        restore.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        XCTAssertTrue(arrange.waitForExistence(timeout: 4))
        XCTAssertTrue(arrange.isSelected)
        let session = app.buttons["studio.surface.session"]
        session.tap()
        XCTAssertTrue(session.wait(for: \.isSelected, toEqual: true, timeout: 4))
    }
}
