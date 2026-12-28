import XCTest

/// Fresh unsigned simulator with the seeded song, no MIDI inputs or user documents.
/// Never tap an insert, Apply, a preview, or a mixer fader.
final class MasteringUITests: XCTestCase {
    @MainActor
    func testCompareAndCancelOnSeededMix() {
        let app = openComparison(largeText: false)
        let start = app.buttons["studio.mastering.start"]
        start.tap()
        let cancel = app.buttons["studio.mastering.cancel"]
        // A short render may finish between two accessibility snapshots.
        if cancel.waitForExistence(timeout: 8), cancel.isHittable {
            XCTAssertFalse(app.buttons["Apply to Master"].exists)
            cancel.tap()
            XCTAssertTrue(cancel.waitForNonExistence(timeout: 30))
            XCTAssertTrue(start.waitForExistence(timeout: 10))
            XCTAssertEqual(start.label, "Analyse Mix")
            XCTAssertFalse(app.buttons["Apply to Master"].exists)
            XCTAssertFalse(app.buttons["Listen · Bypass"].exists)
        } else {
            XCTAssertTrue(start.waitForExistence(timeout: 60))
            XCTAssertEqual(start.label, "Analyse Again")
            reveal(app.buttons["Listen · Bypass"], in: app)
        }
    }

    @MainActor
    func testCompareControlsWithLargestText() {
        let app = openComparison(largeText: true)
        let start = app.buttons["studio.mastering.start"]
        XCTAssertGreaterThanOrEqual(start.frame.height, 44)
        XCTAssertFalse(app.buttons["studio.mastering.cancel"].exists)
    }

    @MainActor
    private func openComparison(largeText: Bool) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-playKeys.shown", "NO"]
        if largeText {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        }
        app.launch()
        let restore = app.buttons["studio.showAllViews"]
        if restore.waitForExistence(timeout: 3) { restore.tap() }
        let mixer = app.buttons["studio.surface.mixer"]
        XCTAssertTrue(mixer.wait(for: \.isHittable, toEqual: true, timeout: 20))
        if !mixer.isSelected { mixer.tap() }
        XCTAssertTrue(mixer.wait(for: \.isSelected, toEqual: true, timeout: 5))

        // The channel strips live in a non-lazy two-axis ScrollView. Let XCTest
        // scroll directly to the named button instead of dragging over live levels.
        let master = app.buttons["Master Effects"]
        XCTAssertTrue(master.waitForExistence(timeout: 10))
        master.tap()
        XCTAssertTrue(app.navigationBars["Master Effects"].waitForExistence(timeout: 8))
        let analysis = app.buttons["Mix Analysis…"]
        reveal(analysis, in: app)
        analysis.tap()

        // Echoel's toggle may be exposed as a button with the toggle trait.
        let nodes = app.descendants(matching: .any)
        let compare = nodes.matching(identifier: "studio.mastering.compare").firstMatch
        let cutoff = nodes.matching(identifier: "studio.mastering.cutoff").firstMatch
        XCTAssertTrue(compare.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertFalse(cutoff.exists)
        compare.tap()
        XCTAssertTrue(cutoff.waitForExistence(timeout: 5))
        XCTAssertTrue(nodes.matching(NSPredicate(format: "label CONTAINS %@", "20 Hz"))
            .firstMatch.waitForExistence(timeout: 5))
        let increment = app.buttons["Increment"]
        XCTAssertTrue(increment.wait(for: \.isHittable, toEqual: true, timeout: 5))
        increment.tap()
        XCTAssertTrue(nodes.matching(NSPredicate(format: "label CONTAINS %@", "21 Hz"))
            .firstMatch.waitForExistence(timeout: 5))

        let start = app.buttons["studio.mastering.start"]
        reveal(start, in: app)
        XCTAssertTrue(start.wait(for: \.isEnabled, toEqual: true, timeout: 30))
        XCTAssertEqual(start.label, "Analyse Mix")
        XCTAssertFalse(app.buttons["Apply to Master"].exists)
        return app
    }

    /// Lists can virtualize rows below the fold, especially at accessibility XXXL.
    @MainActor
    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<8 {
            if element.exists && element.isHittable { return }
            app.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(element.wait(for: \.isHittable, toEqual: true, timeout: 5))
    }
}
