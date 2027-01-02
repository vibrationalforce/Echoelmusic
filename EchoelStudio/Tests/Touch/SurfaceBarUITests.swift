import XCTest

/// Use an isolated simulator with the seeded example and no external MIDI routes.
/// A hit must switch views, including when a playable surface sits above the bar.
final class SurfaceBarUITests: XCTestCase {
    @MainActor
    private func launch(largeText: Bool, showKeys: Bool = true, fieldWindow: Bool = true) -> XCUIApplication {
        continueAfterFailure = false
        // A test that stopped in landscape must not turn the next one.
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                                "-playKeys.shown", showKeys ? "YES" : "NO", "-playKeys.chords", "YES"]
        if largeText {
            app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        }
        // For this launch only; the setting kept on the device stays as it is.
        if !fieldWindow { app.launchArguments += ["-field.window.shown", "NO"] }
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
        let app = launch(largeText: largeText, showKeys: false, fieldWindow: !largeText)
        let mixer = app.buttons["studio.surface.mixer"]
        mixer.tap()
        XCTAssertTrue(mixer.wait(for: \.isSelected, toEqual: true, timeout: 4))
        let all = app.descendants(matching: .any)
        let prefix = "studio.mixer.fader."
        // The master is pinned outside the tracks' scroll view, so an open query may answer with it.
        let faders = all.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND identifier != %@",
                                              prefix, prefix + "master"))
        let first = faders.firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 6))
        let id = String(first.identifier.dropFirst(prefix.count))
        XCTAssertFalse(id.isEmpty)
        XCTAssertNotEqual(id, "master")
        let fader = all[prefix + id]
        let level = all["studio.mixer.level." + id]
        let pan = all["studio.mixer.pan." + id]
        // Outer first: the page scrolls up and down, the tracks inside it sideways. The master
        // stands beside the tracks, so it is on screen without a sideways stroke.
        let scrolls = app.scrollViews.containing(.any, identifier: prefix + id)
        XCTAssertEqual(scrolls.count, 2)
        let page = scrolls.element(boundBy: 0), rails = scrolls.element(boundBy: 1)
        let master = all[prefix + "master"], masterLevel = all["studio.mixer.level.master"]
        XCTAssertTrue(page.waitForExistence(timeout: 4))
        // The Field window rests over the master's last rows; the page scrolls them clear of it.
        // The gestures below run with the window put away, as its own button does.
        let hideField = app.buttons["Hide Field Window"]
        if !largeText {
            XCTAssertTrue(hideField.waitForExistence(timeout: 4))
            reveal(app.buttons["studio.mixer.details.master"], in: page)
            hideField.tap()
            XCTAssertTrue(hideField.waitForNonExistence(timeout: 4))
        }
        reveal(fader, in: page)
        XCTAssertTrue(master.isHittable, "The master needs no scrolling")
        XCTAssertGreaterThanOrEqual(master.frame.minX, rails.frame.maxX - 1)
        XCTAssertEqual(master.frame.height, fader.frame.height, accuracy: 1)
        XCTAssertEqual(master.frame.minY, fader.frame.minY, accuracy: 1)
        keep(app, largeText ? "mixer-largest-text" : "mixer")
        XCTAssertTrue(level.waitForExistence(timeout: 4))
        XCTAssertFalse(fader.label.isEmpty)
        // A 160 pt frame measured 159.9999999999999 after coordinate
        // conversion at AX5. Allow only floating point noise, not a pixel.
        let coordinateNoise: CGFloat = 1e-9
        XCTAssertGreaterThanOrEqual(fader.frame.width + coordinateNoise, 44)
        XCTAssertGreaterThanOrEqual(fader.frame.height + coordinateNoise, 160)
        // At the standard text size the fader takes the room the phone has, not its minimum.
        if !largeText { XCTAssertGreaterThan(fader.frame.height, 220) }
        let neighbour = try inspectNeighbour(app, fader: fader, page: page, in: rails)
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
        let afterDrag = try inspectNeighbour(app, fader: fader, page: page, in: rails)
        XCTAssertEqual(afterDrag.id, neighbour.id)
        XCTAssertEqual(afterDrag.value, neighbour.value)
        // The whole stroke is one undo step, and Redo brings it back.
        press(app, beginning: "Undo")
        XCTAssertEqual(try spokenLevel(fader, level), louder, accuracy: 0.1)
        press(app, beginning: "Redo")
        XCTAssertEqual(try spokenLevel(fader, level), angled, accuracy: 0.1)
        try checkMaster(app, master, masterLevel, page: page, fader: fader, level: level)

        // Recreate the strip so an overlay or transient drag readout cannot pass.
        let tracks = app.buttons["studio.surface.tracks"]
        tracks.tap()
        XCTAssertTrue(tracks.wait(for: \.isSelected, toEqual: true, timeout: 4))
        XCTAssertTrue(fader.waitForNonExistence(timeout: 4))
        mixer.tap()
        XCTAssertTrue(fader.waitForExistence(timeout: 4))
        reveal(fader, in: page)
        let restored = try spokenLevel(fader, level)
        XCTAssertEqual(restored, angled, accuracy: 0.1)
        fader.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).doubleTap()
        let reset = try spokenLevel(fader, level)
        XCTAssertEqual(reset, 0, accuracy: 0.1)
        XCTAssertTrue(pan.waitForExistence(timeout: 4))
        reveal(pan, in: page)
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
        let below = app.buttons["studio.mixer.details." + id].frame.maxY > visible(page, app).maxY + 12
        let above = middle.withOffset(CGVector(dx: 0, dy: -45))
        middle.press(forDuration: 0.05, thenDragTo: above, withVelocity: .slow, thenHoldForDuration: 0.1)
        XCTAssertTrue(try XCTUnwrap(pan.value as? String).hasPrefix("Center"))
        // With nothing below the fold there is nowhere to scroll; in landscape there always is, see
        // checkLargestTextInLandscape.
        if below {
            XCTAssertGreaterThan(beforeScroll - pan.frame.midY, 10, "Vertical scrolling blocked at Pan")
        }
        reveal(fader, in: page)
        let afterScroll = try spokenLevel(fader, level)
        XCTAssertEqual(afterScroll, 0, accuracy: 0.1)
        let afterPan = try inspectNeighbour(app, fader: fader, page: page, in: rails)
        XCTAssertEqual(afterPan.id, neighbour.id)
        XCTAssertEqual(afterPan.value, neighbour.value)

        for name in ["mute", "solo"] {
            let key = app.buttons["studio.mixer.\(name)." + id]
            reveal(key, in: page)
            XCTAssertGreaterThanOrEqual(key.frame.width + coordinateNoise, 44)
            XCTAssertGreaterThanOrEqual(key.frame.height + coordinateNoise, 44)
            XCTAssertTrue(holds(key, value: "Off"), name)
            key.tap()
            XCTAssertTrue(holds(key, value: "On"), name)
            key.tap()
            XCTAssertTrue(holds(key, value: "Off"), name)
        }
        reveal(level, in: page)
        try typeLevel(app, level)
        XCTAssertEqual(try spokenLevel(fader, level), -12.5, accuracy: 0.01)
        press(app, beginning: "Undo")
        XCTAssertEqual(try spokenLevel(fader, level), 0, accuracy: 0.1)
        try checkDetails(app, id: id, fader: fader, page: page, rails: rails, largeText: largeText)
        if largeText {
            try checkLargestTextInLandscape(app, fader: fader, level: level, pan: pan, page: page)
        } else {
            checkReturns(app, id: id, fader: fader, page: page)
            app.buttons["More"].firstMatch.tap()
            let window = app.buttons["Field Window"]
            XCTAssertTrue(window.waitForExistence(timeout: 4))
            window.tap()
            XCTAssertTrue(hideField.waitForExistence(timeout: 4))
        }
    }

    /// The master moves under its own finger, alone, as one undo step.
    @MainActor
    private func checkMaster(_ app: XCUIApplication, _ master: XCUIElement, _ masterLevel: XCUIElement,
                             page: XCUIElement, fader: XCUIElement, level: XCUIElement) throws {
        let track = try spokenLevel(fader, level), before = try spokenLevel(master, masterLevel)
        let frame = master.frame
        let high = master.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.30))
        let low = master.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.70))
        high.press(forDuration: 0.05, thenDragTo: low, withVelocity: .slow, thenHoldForDuration: 0.1)
        let quiet = try spokenLevel(master, masterLevel)
        XCTAssertTrue((-36.0 ... -18.0).contains(quiet), "The master ended at \(quiet) dB")
        assertStationary(master, frame)
        XCTAssertEqual(try spokenLevel(fader, level), track, accuracy: 0.01)
        press(app, beginning: "Undo")
        XCTAssertEqual(try spokenLevel(master, masterLevel), before, accuracy: 0.01)
    }

    /// A strip's details open by name, hold what left the strip, and close to the same strip at
    /// the same scroll position. Upright they cover the strips, in landscape they stand beside.
    @MainActor
    private func checkDetails(_ app: XCUIApplication, id: String, fader: XCUIElement,
                              page: XCUIElement, rails: XCUIElement, largeText: Bool) throws {
        let title = app.descendants(matching: .any)["studio.mixer.detail.title"]
        let done = app.buttons["studio.mixer.detail.done"]
        let effects = app.buttons["studio.mixer.detail.effects"]
        // Away from the first strip, so an unchanged position is not just the starting one.
        reveal(fader, in: page)
        let resting = fader.frame
        slide(app, rails, from: 0.85, to: 0.35)
        XCTAssertLessThan(fader.frame.midX, resting.midX - 10)
        let doors = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND identifier != %@",
                                                     "studio.mixer.details.", "studio.mixer.details.master"))
        let middle = rails.frame.midX
        let nearest = try XCTUnwrap(doors.allElementsBoundByIndex.min {
            abs($0.frame.midX - middle) < abs($1.frame.midX - middle)
        })
        let door = app.buttons[nearest.identifier]
        reveal(door, in: page, sideways: false)
        XCTAssertGreaterThanOrEqual(door.frame.height + 1e-9, 44)
        let name = door.label, place = door.frame
        XCTAssertTrue(name.hasPrefix("Details of "))
        XCTAssertTrue(holds(door, value: "Closed"))
        door.tap()
        XCTAssertTrue(title.waitForExistence(timeout: 4))
        XCTAssertEqual(title.label, name)
        XCTAssertTrue(door.waitForNonExistence(timeout: 4), "Strips under the details stay out of VoiceOver's path")
        XCTAssertTrue(done.isHittable)
        XCTAssertTrue(effects.isHittable)
        for menu in ["mapLevel", "mapPan"] {
            XCTAssertTrue(app.descendants(matching: .any)["studio.mixer.detail." + menu].exists, menu)
        }
        keep(app, largeText ? "details-largest-text" : "details")
        done.tap()
        XCTAssertTrue(title.waitForNonExistence(timeout: 4))
        XCTAssertTrue(door.waitForExistence(timeout: 4))
        assertStationary(door, place)
        XCTAssertTrue(holds(door, value: "Closed"))

        // Turning the phone keeps the channel: the strips come back beside its details.
        door.tap()
        XCTAssertTrue(title.waitForExistence(timeout: 4))
        turn(app, to: .landscapeLeft)
        XCTAssertTrue(door.waitForExistence(timeout: 8))
        XCTAssertEqual(title.label, name)
        XCTAssertGreaterThanOrEqual(title.frame.minX, page.frame.maxX - 1)
        XCTAssertTrue(holds(door, value: "Open"))
        keep(app, largeText ? "landscape-largest-text" : "landscape")
        turn(app, to: .portrait)
        XCTAssertTrue(door.waitForNonExistence(timeout: 8))
        XCTAssertEqual(title.label, name)

        // A sheet opened from the details closes back to the same channel.
        effects.tap()
        let closeSheet = app.navigationBars.buttons["Done"].firstMatch
        XCTAssertTrue(closeSheet.waitForExistence(timeout: 6))
        closeSheet.tap()
        XCTAssertTrue(closeSheet.waitForNonExistence(timeout: 6))
        XCTAssertEqual(title.label, name)
        done.tap()
        XCTAssertTrue(door.waitForExistence(timeout: 4))
        XCTAssertTrue(rails.frame.intersects(door.frame), "The strip whose details were open is still there")
        // Back to the first strip for the checks that follow.
        reveal(app.descendants(matching: .any)["studio.mixer.fader.master"], in: page)
        for _ in 0..<6 where fader.frame.midX < resting.midX - 2 { slide(app, rails, from: 0.15, to: 0.9) }
        XCTAssertEqual(fader.frame.midX, resting.midX, accuracy: 2)
    }

    /// A sideways stroke over the tracks, on the row of the faders: the master stands on that row
    /// too and is always on screen, while the rails reach past the view when a strip is taller.
    @MainActor
    private func slide(_ app: XCUIApplication, _ rails: XCUIElement, from: CGFloat, to: CGFloat) {
        let row = app.descendants(matching: .any)["studio.mixer.fader.master"].frame.midY - app.frame.minY
        let corner = app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
        let left = rails.frame.minX - app.frame.minX, width = rails.frame.width
        corner.withOffset(CGVector(dx: left + from * width, dy: row))
            .press(forDuration: 0.05, thenDragTo: corner.withOffset(CGVector(dx: left + to * width, dy: row)),
                   withVelocity: .slow, thenHoldForDuration: 0.3)
    }

    /// Two returns add two sends to the details and take nothing from the fader. Taken back
    /// afterwards, so the tests that follow find the seeded example's tracks.
    @MainActor
    private func checkReturns(_ app: XCUIApplication, id: String, fader: XCUIElement, page: XCUIElement) {
        let height = fader.frame.height
        let tracks = app.buttons["studio.surface.tracks"], mixer = app.buttons["studio.surface.mixer"]
        tracks.tap()
        for _ in 0..<2 {
            let add = app.buttons["Add Track"]
            for _ in 0..<4 where !add.isHittable { app.swipeUp() }
            add.tap()
            let kind = app.buttons["Return"]
            XCTAssertTrue(kind.waitForExistence(timeout: 4))
            kind.tap()
        }
        mixer.tap()
        XCTAssertTrue(fader.waitForExistence(timeout: 4))
        XCTAssertEqual(fader.frame.height, height, accuracy: 1, "Returns must not shorten the fader")
        let door = app.buttons["studio.mixer.details." + id]
        reveal(door, in: page)
        door.tap()
        let sends = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "Send to "))
        XCTAssertTrue(sends.firstMatch.waitForExistence(timeout: 4))
        XCTAssertEqual(sends.count, 2)
        let first = sends.element(boundBy: 0), second = sends.element(boundBy: 1)
        let off = first.value as? String, other = second.value as? String
        first.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5))
            .press(forDuration: 0.05, thenDragTo: first.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5)))
        XCTAssertNotEqual(first.value as? String, off)
        XCTAssertEqual(second.value as? String, other)
        keep(app, "details-two-returns")
        press(app, beginning: "Undo")
        XCTAssertEqual(first.value as? String, off)
        press(app, beginning: "Undo")
        press(app, beginning: "Undo")
        XCTAssertTrue(sends.firstMatch.waitForNonExistence(timeout: 4))
        app.buttons["studio.mixer.detail.done"].tap()
        XCTAssertTrue(fader.waitForExistence(timeout: 4))
    }

    /// The largest text on a phone turned sideways: the strips scroll up and down from a control
    /// without moving it, and a level can be typed with every key in reach.
    @MainActor
    private func checkLargestTextInLandscape(_ app: XCUIApplication, fader: XCUIElement, level: XCUIElement,
                                             pan: XCUIElement, page: XCUIElement) throws {
        turn(app, to: .landscapeLeft)
        XCTAssertTrue(pan.waitForExistence(timeout: 4))
        reveal(pan, in: page)
        let before = pan.frame, value = pan.value as? String
        let middle = pan.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        middle.press(forDuration: 0.05, thenDragTo: middle.withOffset(CGVector(dx: 0, dy: 45)),
                     withVelocity: .slow, thenHoldForDuration: 0.15)
        XCTAssertGreaterThanOrEqual(pan.frame.midY - before.midY, 10, "Vertical scroll blocked on pan")
        XCTAssertEqual(pan.value as? String, value)
        reveal(level, in: page)
        try typeLevel(app, level)
        XCTAssertEqual(try spokenLevel(fader, level), -12.5, accuracy: 0.01)
        press(app, beginning: "Undo")
        XCTAssertEqual(try spokenLevel(fader, level), 0, accuracy: 0.1)
        turn(app, to: .portrait)
    }

    /// Turns the simulator and waits until the app has the new shape.
    @MainActor
    private func turn(_ app: XCUIApplication, to orientation: UIDeviceOrientation) {
        XCUIDevice.shared.orientation = orientation
        let deadline = ContinuousClock.now.advanced(by: .seconds(8))
        while (app.frame.width > app.frame.height) != orientation.isLandscape, ContinuousClock.now < deadline {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
        }
        XCTAssertEqual(app.frame.width > app.frame.height, orientation.isLandscape)
    }

    /// Whether `element` reads `value` to VoiceOver within a moment.
    @MainActor
    private func holds(_ element: XCUIElement, value: String) -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(4))
        while element.value as? String != value, ContinuousClock.now < deadline {
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
        }
        return element.value as? String == value
    }

    /// Types −12.5 dB on the number pad that `level` opens; every key it needs is on screen.
    @MainActor
    private func typeLevel(_ app: XCUIApplication, _ level: XCUIElement) throws {
        level.tap()
        let pad = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@", "Number pad")).firstMatch
        XCTAssertTrue(pad.waitForExistence(timeout: 4))
        let confirm = pad.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "OK, set")).firstMatch
        XCTAssertTrue(confirm.wait(for: \.isHittable, toEqual: true, timeout: 4))
        for key in ["Cancel", "Make Negative", "1", "2", "Decimal Separator", "5"] {
            let button = pad.buttons[key]
            XCTAssertTrue(button.isHittable && app.frame.contains(button.frame), "Out of reach: \(key)")
            if key != "Cancel" { button.tap() }
        }
        keep(app, "number-pad-\(Int(app.frame.width))")
        XCTAssertTrue(app.frame.contains(confirm.frame))
        confirm.tap()
        XCTAssertTrue(pad.waitForNonExistence(timeout: 4))
    }

    /// Presses the one button whose label begins with `word` (Undo and Redo name their step).
    @MainActor
    private func press(_ app: XCUIApplication, beginning word: String) {
        let button = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", word)).firstMatch
        XCTAssertTrue(button.wait(for: \.isEnabled, toEqual: true, timeout: 4), word)
        button.tap()
    }

    /// A picture of the simulator for a person to look at; no assertion reads it.
    @MainActor
    private func keep(_ app: XCUIApplication, _ name: String) {
        let picture = XCTAttachment(screenshot: app.screenshot())
        picture.name = name
        picture.lifetime = .keepAlways
        add(picture)
    }

    /// The part of a scroll view above the bar of views: its accessibility frame reaches under the
    /// bar, and a stroke that starts there presses a view's button instead of scrolling (10110).
    @MainActor
    private func visible(_ scroll: XCUIElement, _ app: XCUIApplication) -> CGRect {
        let bounds = scroll.frame.intersection(app.frame)
        let bar = min(app.buttons["studio.surface.instrument"].frame.minY,
                      app.buttons["studio.surface.mixer"].frame.minY)
        let bottom = min(bounds.maxY, bar - 8)
        XCTAssertGreaterThan(bottom, bounds.minY)
        return CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: bottom - bounds.minY)
            .insetBy(dx: 1, dy: 1)
    }

    /// Keep a full rail or Pan in the viewport. The scalable two-line track header
    /// and the level readout can move the lower control below the fold.
    @MainActor
    private func reveal(_ control: XCUIElement, in scroll: XCUIElement, sideways: Bool = true) {
        let app = XCUIApplication()
        let rails = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "studio.mixer.fader."))
        // A strip as wide as the view at the largest text may stand partly beside it after a
        // sideways stroke; `sideways: false` asks for its height only.
        let page = visible(scroll, app)
        let viewport = sideways ? page : page.insetBy(dx: -page.width, dy: 0)
        XCTAssertGreaterThanOrEqual(viewport.height, control.frame.height)
        let corner = app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
        for attempt in 0..<12 {
            let frame = control.frame
            if viewport.contains(frame) && control.isHittable { return }
            // Avoid the screen edge, the Field window at the right and every fader's active axis:
            // the first free column of the left half, with a window anchor.
            let taken = rails.allElementsBoundByIndex.map { $0.frame.insetBy(dx: -6, dy: 0) }
            let columns = stride(from: page.minX + 28, to: page.midX, by: 4)
            guard let x = columns.first(where: { x in !taken.contains { $0.minX <= x && x <= $0.maxX } }) else {
                XCTFail("No column free of faders in \(page): \(taken)")
                return
            }
            let sign: CGFloat = frame.midY >= viewport.midY ? -1 : 1
            let y = viewport.midY - sign * viewport.height * 0.26
            let distance = min(viewport.height * 0.50, max(60, abs(frame.midY - viewport.midY)))
            let start = corner.withOffset(CGVector(dx: x - app.frame.minX, dy: y - app.frame.minY))
            let end = start.withOffset(CGVector(dx: 0, dy: sign * distance))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.15)
            let after = control.frame
            XCTAssertGreaterThan(sign * (after.midY - frame.midY), 5,
                                 "Stroke \(attempt) did not move the strips: view \(viewport), from \(frame) to \(after), column \(x)")
        }
        XCTAssertTrue(control.isHittable && viewport.contains(control.frame), "Control not fully exposed")
    }

    /// Prove horizontal scrolling with an actual displacement from the fader.
    /// Then locate the next *track* in the viewport, even if a large channel
    /// strip spans most of the phone. Never mistake the master for a neighbour.
    @MainActor
    private func inspectNeighbour(_ app: XCUIApplication, fader: XCUIElement, page: XCUIElement,
                                  in scroll: XCUIElement) throws -> (id: String, value: String) {
        let before = fader.frame
        let originalID = fader.identifier
        let value = try XCTUnwrap(fader.value as? String)
        let start = fader.coordinate(withNormalizedOffset: CGVector(dx: 0.80, dy: 0.5))
        let distance = min(CGFloat(64), before.midX - page.frame.minX - 18)
        XCTAssertGreaterThanOrEqual(distance, 24)
        let end = start.withOffset(CGVector(dx: -distance, dy: 0))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.15)
        XCTAssertGreaterThanOrEqual(before.midX - fader.frame.midX, 10, "Horizontal scroll blocked on fader")
        XCTAssertEqual(fader.frame.midY, before.midY, accuracy: 2)
        XCTAssertEqual(fader.value as? String, value)
        let rails = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "studio.mixer.fader."))
        let viewport = visible(scroll, app)
        // Keep subsequent sideways strokes on the rail row, away from Pan.
        // Screen-space coordinates stay valid when the first strip scrolls out.
        let topLeft = app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
        let railStart = topLeft.withOffset(CGVector(dx: viewport.minX - app.frame.minX,
                                                    dy: before.midY - app.frame.minY))
        var found: XCUIElement?
        var steps = 0
        for _ in 0..<6 {
            found = rails.allElementsBoundByIndex.filter {
                $0.identifier != originalID && $0.identifier != "studio.mixer.fader.master" &&
                viewport.contains($0.frame) && $0.isHittable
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
