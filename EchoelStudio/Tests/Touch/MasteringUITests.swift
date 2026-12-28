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

        openMaster(in: app)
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
        // VoiceOver can expose the stepper text as a label or a value.
        let original = nodes.matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "20 Hz", "20 Hz"))
        XCTAssertTrue(original.firstMatch.waitForExistence(timeout: 5))
        let increment = app.steppers.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "increment")).firstMatch
        if increment.wait(for: \.isHittable, toEqual: true, timeout: 3) {
            increment.tap()
        } else {
            // Some SwiftUI versions expose only one adjustable element.
            // Tap the plus end of the visible stepper, then require the changed frequency.
            let stepper = app.steppers.firstMatch
            XCTAssertTrue(stepper.wait(for: \.isHittable, toEqual: true, timeout: 5))
            stepper.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        }
        let changed = nodes.matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "21 Hz", "21 Hz"))
        XCTAssertTrue(changed.firstMatch.waitForExistence(timeout: 5))

        let start = app.buttons["studio.mastering.start"]
        reveal(start, in: app)
        XCTAssertTrue(start.wait(for: \.isEnabled, toEqual: true, timeout: 30))
        XCTAssertEqual(start.label, "Analyse Mix")
        XCTAssertFalse(app.buttons["Apply to Master"].exists)
        return app
    }

    /// The last channel can lie beyond both axes. Reveal its column along
    /// the heading row, away from live faders. Once horizontally visible,
    /// XCTest can bring the named button into vertical view with a tap.
    @MainActor
    private func openMaster(in app: XCUIApplication) {
        let master = app.buttons["Master Effects"]
        XCTAssertTrue(master.waitForExistence(timeout: 10))
        let strips = app.scrollViews.containing(.button, identifier: "Master Effects").firstMatch
        XCTAssertTrue(strips.waitForExistence(timeout: 5))
        let viewport = strips.frame.intersection(app.frame)
        XCTAssertFalse(viewport.isEmpty)
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let y = viewport.minY + 18
        let left = origin.withOffset(CGVector(dx: viewport.minX + 0.1 * viewport.width, dy: y))
        let right = origin.withOffset(CGVector(dx: viewport.maxX - 0.1 * viewport.width, dy: y))
        for _ in 0..<18 {
            // Asking for isHittable outside the viewport itself records an
            // XCTest failure on iOS 26. Check the geometry alone here.
            let frame = master.frame
            if frame.minX >= viewport.minX && frame.maxX <= viewport.maxX {
                master.tap()
                return
            }
            if frame.midX > viewport.midX {
                right.press(forDuration: 0.02, thenDragTo: left)
            } else {
                left.press(forDuration: 0.02, thenDragTo: right)
            }
        }
        XCTFail("Master column outside mixer. Button \(master.frame), viewport \(viewport)")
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
