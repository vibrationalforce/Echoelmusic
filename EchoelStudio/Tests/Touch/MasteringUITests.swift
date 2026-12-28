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

    /// XCTest can find an offscreen control but cannot always scroll in two
    /// directions with one tap. Pan along the headings to the final channel
    /// and scroll along the margin if needed, away from the mixer faders.
    @MainActor
    private func openMaster(in app: XCUIApplication) {
        let master = app.buttons["Master Effects"]
        XCTAssertTrue(master.waitForExistence(timeout: 10))
        let strips = app.scrollViews.containing(.button, identifier: "Master Effects").firstMatch
        let origin = app.coordinate(withNormalizedOffset: .zero)
        for _ in 0..<18 {
            let frame = master.frame
            let screen = app.frame
            if master.isHittable && screen.contains(CGPoint(x: frame.midX, y: frame.midY)) {
                master.tap()
                return
            }
            let viewport = strips.exists ? strips.frame.intersection(screen) : screen
            XCTAssertFalse(viewport.isEmpty)
            let left = viewport.minX + 0.10 * viewport.width
            let right = viewport.maxX - 0.10 * viewport.width
            let top = viewport.minY + (strips.exists ? 18 : 0.25 * viewport.height)
            let bottom = viewport.maxY - 0.16 * viewport.height
            let from: CGPoint, to: CGPoint
            if frame.midX >= viewport.maxX - 2 || frame.midX <= viewport.minX + 2 {
                let forward = frame.midX > viewport.midX
                from = CGPoint(x: forward ? right : left, y: top)
                to = CGPoint(x: forward ? left : right, y: top)
            } else {
                let x = viewport.minX + 10
                let up = frame.midY >= viewport.midY
                from = CGPoint(x: x, y: up ? bottom : top)
                to = CGPoint(x: x, y: up ? top : bottom)
            }
            let start = origin.withOffset(CGVector(dx: from.x, dy: from.y))
            let end = origin.withOffset(CGVector(dx: to.x, dy: to.y))
            start.press(forDuration: 0.02, thenDragTo: end)
        }
        XCTFail("Master Effects did not become hittable. Button \(master.frame), screen \(app.frame)")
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
