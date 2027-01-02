import XCTest

/// Use an isolated simulator with the seeded example and no external MIDI routes.
/// A hit must switch views, including when a playable surface sits above the bar.
final class SurfaceBarUITests: XCTestCase {
    @MainActor
    private func launch(largeText: Bool, showKeys: Bool = true) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                                "-playKeys.shown", showKeys ? "YES" : "NO", "-playKeys.chords", "YES"]
        if largeText {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        }
        app.launch()
        let restore = app.buttons["studio.showAllViews"]
        if restore.waitForExistence(timeout: 3) { restore.tap() }
        XCTAssertTrue(app.buttons["studio.surface.arrange"].waitForExistence(timeout: 15))
        return app
    }

    /// Simulator load can delay the Home transition or skip straight to
    /// suspension. Require an actual background state, never a second tap.
    @MainActor
    private func assertInBackground(_ app: XCUIApplication) {
        let deadline = ContinuousClock.now.advanced(by: .seconds(15))
        repeat {
            let state = app.state
            if state == .runningBackground || state == .runningBackgroundSuspended { return }
            if state == .notRunning { XCTFail("App exited after Home"); return }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
        } while ContinuousClock.now < deadline
        XCTFail("Home did not background the app, state = \(app.state.rawValue)")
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
        assertInBackground(app)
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
            assertInBackground(app)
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
        assertInBackground(app)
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

    /// A drag must reach the parameter, not move the enclosing two-axis scroll view.
    /// The isolated seeded example has multiple unautomated channels. Use their
    /// identifiers rather than assuming a track name or a fixed order of UUIDs.
    @MainActor
    func testMixerFaderAndPan() throws {
        try checkMixer(largeText: false)
    }

    @MainActor
    func testMixerFaderWithLargestText() throws {
        try checkMixer(largeText: true)
    }

    @MainActor
    private func checkMixer(largeText: Bool) throws {
        let app = launch(largeText: largeText, showKeys: false)
        let mixer = app.buttons["studio.surface.mixer"]
        mixer.tap()
        XCTAssertTrue(mixer.wait(for: \.isSelected, toEqual: true, timeout: 4))
        let all = app.descendants(matching: .any)
        // A floating Field preview used to cover the neighbouring strip.
        XCTAssertFalse(all.matching(NSPredicate(format: "label == %@", "Hide Field Window")).firstMatch.exists)
        let prefix = "studio.mixer.fader."
        let faders = all.matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix))
        let first = faders.firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 6))
        let id = String(first.identifier.dropFirst(prefix.count))
        XCTAssertFalse(id.isEmpty)
        XCTAssertNotEqual(id, "master")
        let fader = all[prefix + id]
        let level = all["studio.mixer.level." + id]
        let pan = all["studio.mixer.pan." + id]
        let scroll = app.scrollViews.containing(.any, identifier: prefix + id).firstMatch
        XCTAssertTrue(scroll.waitForExistence(timeout: 4))
        reveal(fader, in: scroll, avoiding: fader, app: app)
        XCTAssertTrue(level.waitForExistence(timeout: 4))
        XCTAssertFalse(fader.label.isEmpty)
        // A 160 pt frame measured 159.9999999999999 after coordinate
        // conversion at AX5. Allow only floating point noise, not a pixel.
        let coordinateNoise: CGFloat = 1e-9
        XCTAssertGreaterThanOrEqual(fader.frame.width + coordinateNoise, 44)
        XCTAssertGreaterThanOrEqual(fader.frame.height + coordinateNoise, 160)
        let neighbour = try inspectNeighbour(app, fader: fader, in: scroll)
        let center = fader.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        center.doubleTap()
        let unity = try spokenLevel(fader, level)
        XCTAssertEqual(unity, 0, accuracy: 0.1)
        let frame = fader.frame
        let high = fader.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.20))
        let low = fader.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
        let mid = fader.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
        XCTAssertLessThan(low.screenPoint.y, mixer.frame.minY)
        high.press(forDuration: 0.05, thenDragTo: low, withVelocity: .slow, thenHoldForDuration: 0.08)
        let quiet = try spokenLevel(fader, level)
        XCTAssertTrue((-40.0 ... -23.0).contains(quiet), "Lower rail ended at \(quiet) dB")
        assertStationary(fader, frame)
        low.press(forDuration: 0.05, thenDragTo: mid)
        let louder = try spokenLevel(fader, level)
        XCTAssertTrue((-10.0 ... -1.0).contains(louder), "Upper rail ended at \(louder) dB")
        assertStationary(fader, frame)
        // A realistic thumb arc starts about 40 degrees off vertical. Its
        // travel is beyond the old 1.5:1 cone, but is still mostly vertical.
        let diagonal = center.withOffset(CGVector(dx: 50, dy: 60))
        center.press(forDuration: 0.05, thenDragTo: diagonal, withVelocity: .slow, thenHoldForDuration: 0.1)
        let angled = try spokenLevel(fader, level)
        XCTAssertLessThan(angled, -14)
        assertStationary(fader, frame)
        let afterDrag = try inspectNeighbour(app, fader: fader, in: scroll)
        XCTAssertEqual(afterDrag.id, neighbour.id)
        XCTAssertEqual(afterDrag.value, neighbour.value)

        // Recreate the strip so an overlay or transient drag readout cannot pass.
        let tracks = app.buttons["studio.surface.tracks"]
        tracks.tap()
        XCTAssertTrue(tracks.wait(for: \.isSelected, toEqual: true, timeout: 4))
        XCTAssertTrue(fader.waitForNonExistence(timeout: 4))
        mixer.tap()
        XCTAssertTrue(fader.waitForExistence(timeout: 4))
        reveal(fader, in: scroll, avoiding: fader, app: app)
        let restored = try spokenLevel(fader, level)
        XCTAssertEqual(restored, angled, accuracy: 0.1)
        fader.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).doubleTap()
        let reset = try spokenLevel(fader, level)
        XCTAssertEqual(reset, 0, accuracy: 0.1)
        XCTAssertTrue(pan.waitForExistence(timeout: 4))
        reveal(pan, in: scroll, avoiding: fader, app: app)
        XCTAssertFalse(pan.label.isEmpty)
        XCTAssertNotEqual(fader.label, pan.label)
        XCTAssertGreaterThanOrEqual(pan.frame.width + coordinateNoise, 44)
        XCTAssertGreaterThanOrEqual(pan.frame.height + coordinateNoise, 44)
        let origin = pan.frame
        let middle = pan.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let left = pan.coordinate(withNormalizedOffset: CGVector(dx: 0.10, dy: 0.5))
        let right = pan.coordinate(withNormalizedOffset: CGVector(dx: 0.90, dy: 0.5))
        middle.doubleTap()
        XCTAssertTrue(try XCTUnwrap(pan.value as? String).hasPrefix("Center"))
        middle.press(forDuration: 0.05, thenDragTo: right, withVelocity: .slow, thenHoldForDuration: 0.08)
        XCTAssertTrue(try XCTUnwrap(pan.value as? String).contains("percent right"))
        assertStationary(pan, origin)
        right.press(forDuration: 0.05, thenDragTo: left)
        XCTAssertTrue(try XCTUnwrap(pan.value as? String).contains("percent left"))
        assertStationary(pan, origin)
        middle.doubleTap()
        XCTAssertTrue(try XCTUnwrap(pan.value as? String).hasPrefix("Center"))
        // A scroll that starts on Pan must not write a pan value.
        let beforeScroll = pan.frame.midY
        let above = middle.withOffset(CGVector(dx: 0, dy: -45))
        middle.press(forDuration: 0.05, thenDragTo: above, withVelocity: .slow, thenHoldForDuration: 0.1)
        XCTAssertTrue(try XCTUnwrap(pan.value as? String).hasPrefix("Center"))
        if largeText {
            XCTAssertGreaterThan(beforeScroll - pan.frame.midY, 10, "Vertical scrolling blocked at Pan")
        }
        reveal(fader, in: scroll, avoiding: fader, app: app)
        let afterScroll = try spokenLevel(fader, level)
        XCTAssertEqual(afterScroll, 0, accuracy: 0.1)
        let afterPan = try inspectNeighbour(app, fader: fader, in: scroll)
        XCTAssertEqual(afterPan.id, neighbour.id)
        XCTAssertEqual(afterPan.value, neighbour.value)
    }

    /// The ScrollView accessibility frame extends under the safe-area inset.
    /// Both the rail and the swipe must be above the first row of tabs.
    @MainActor
    private func mixerViewport(_ scroll: XCUIElement, app: XCUIApplication) -> CGRect {
        let bounds = scroll.frame.intersection(app.frame)
        let bar = min(app.buttons["studio.surface.instrument"].frame.minY,
                      app.buttons["studio.surface.mixer"].frame.minY)
        let bottom = min(bounds.maxY, bar - 8)
        XCTAssertGreaterThan(bottom, bounds.minY)
        let visible = CGRect(x: bounds.minX, y: bounds.minY,
                             width: bounds.width, height: bottom - bounds.minY)
        print("Mixer view", bounds, "tab top", bar, "visible", visible)
        return visible.insetBy(dx: 1, dy: 1)
    }

    /// Keep a full rail or Pan in the viewport. The scalable two-line track header
    /// and the level readout can move the lower control below the fold.
    @MainActor
    private func reveal(_ control: XCUIElement, in scroll: XCUIElement,
                        avoiding fader: XCUIElement, app: XCUIApplication) {
        let viewport = mixerViewport(scroll, app: app)
        XCTAssertGreaterThanOrEqual(viewport.height, control.frame.height)
        let corner = app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
        for attempt in 0..<6 {
            let frame = control.frame
            if viewport.contains(frame) && control.isHittable { return }
            // Avoid the screen edge and the fader's active axis. Stay inside
            // this strip, in the space beside its rail, with a window anchor.
            let rail = fader.frame
            let x = rail.minX - viewport.minX >= 68 ? rail.minX - 36 : rail.maxX + 28
            XCTAssertGreaterThan(x, viewport.minX + 20)
            XCTAssertLessThan(x, viewport.maxX - 20)
            let sign: CGFloat = frame.midY >= viewport.midY ? -1 : 1
            let y = viewport.midY - sign * viewport.height * 0.26
            let distance = min(viewport.height * 0.50, max(60, abs(frame.midY - viewport.midY)))
            let start = corner.withOffset(CGVector(dx: x - app.frame.minX, dy: y - app.frame.minY))
            let end = start.withOffset(CGVector(dx: 0, dy: sign * distance))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.15)
            let after = control.frame
            print("Mixer scroll", attempt, "view", viewport, "before", frame, "after", after, "rail", rail)
            XCTAssertGreaterThan(sign * (after.midY - frame.midY), 5, "Vertical swipe did not move the strip")
        }
        XCTAssertTrue(control.isHittable && viewport.contains(control.frame), "Control not fully exposed")
    }

    /// Prove horizontal scrolling with an actual displacement from the fader.
    /// Then locate the next *track* in the viewport, even if a large channel
    /// strip spans most of the phone. Never mistake the master for a neighbour.
    @MainActor
    private func inspectNeighbour(_ app: XCUIApplication, fader: XCUIElement,
                                  in scroll: XCUIElement) throws -> (id: String, value: String) {
        let before = fader.frame
        let originalID = fader.identifier
        let value = try XCTUnwrap(fader.value as? String)
        let start = fader.coordinate(withNormalizedOffset: CGVector(dx: 0.80, dy: 0.5))
        let distance = min(CGFloat(64), before.midX - scroll.frame.minX - 18)
        XCTAssertGreaterThanOrEqual(distance, 24)
        let end = start.withOffset(CGVector(dx: -distance, dy: 0))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.15)
        XCTAssertGreaterThanOrEqual(before.midX - fader.frame.midX, 10, "Horizontal scroll blocked on fader")
        XCTAssertEqual(fader.frame.midY, before.midY, accuracy: 2)
        XCTAssertEqual(fader.value as? String, value)
        let rails = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "studio.mixer.fader."))
        let viewport = mixerViewport(scroll, app: app)
        // Keep subsequent sideways strokes on the rail row, away from Pan.
        // Screen-space coordinates stay valid when the first strip scrolls out.
        let topLeft = app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
        let railStart = topLeft.withOffset(CGVector(dx: viewport.minX - app.frame.minX,
                                                    dy: before.midY - app.frame.minY))
        var found: XCUIElement?
        var steps = 0
        for _ in 0..<6 {
            found = rails.allElementsBoundByIndex.filter {
                guard $0.identifier != originalID && $0.identifier != "studio.mixer.fader.master" else { return false }
                let candidate = $0.frame
                print("Neighbour rail", candidate, "visible area", viewport)
                return viewport.contains(candidate) && $0.isHittable
            }.min { $0.frame.midX < $1.frame.midX }
            if found != nil { break }
            let from = railStart.withOffset(CGVector(dx: 0.8 * viewport.width, dy: 0))
            let to = railStart.withOffset(CGVector(dx: 0.5 * viewport.width, dy: 0))
            from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.15)
            steps += 1
        }
        let other = try XCTUnwrap(found, "Seeded example needs two distinct visible-in-turn tracks")
        let key = other.identifier
        let reading = try XCTUnwrap(other.value as? String)
        for _ in 0...steps {
            let from = railStart.withOffset(CGVector(dx: 0.15 * viewport.width, dy: 0))
            let to = railStart.withOffset(CGVector(dx: 0.85 * viewport.width, dy: 0))
            from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.15)
            if fader.exists && fader.isHittable && fader.frame.midX >= before.midX - 2 { break }
        }
        // The return drag can bounce at the leading edge. Require two settled
        // samples and keep all final checks even when the settling window expires.
        var settled = 0
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while settled < 2 && ContinuousClock.now < deadline {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
            if fader.exists && fader.isHittable && abs(fader.frame.midX - before.midX) <= 2 {
                settled += 1
            } else {
                settled = 0
            }
        }
        XCTAssertEqual(settled, 2)
        XCTAssertTrue(fader.isHittable)
        assertStationary(fader, before)
        XCTAssertEqual(fader.value as? String, value)
        return (key, reading)
    }

    @MainActor
    private func assertStationary(_ element: XCUIElement, _ frame: CGRect) {
        XCTAssertEqual(element.frame.midX, frame.midX, accuracy: 2)
        XCTAssertEqual(element.frame.midY, frame.midY, accuracy: 2)
    }

    @MainActor
    private func spokenLevel(_ fader: XCUIElement, _ level: XCUIElement) throws -> Double {
        // The pad button reports the committed level and omits the optional
        // automation and modulation suffixes spoken on the fader.
        let value = try XCTUnwrap(level.value as? String)
        let spoken = try XCTUnwrap(fader.value as? String)
        XCTAssertTrue(spoken == value || spoken.hasPrefix(value + ", "))
        let unit = " decibels"
        XCTAssertTrue(value.hasSuffix(unit))
        let number = String(value.dropLast(unit.count)).replacingOccurrences(of: "minus ", with: "-")
        return try XCTUnwrap(Double(number))
    }
}
