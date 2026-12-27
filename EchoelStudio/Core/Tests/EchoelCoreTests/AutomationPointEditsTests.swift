import XCTest
@testable import EchoelCore

// File-level values, not properties: the store test reads them inside `MainActor.run`, whose
// closure may not capture the test case.
private let quarter = MusicalTime.ticksPerQuarter
private let level = ParameterDescriptor(address: .masterVolume, title: "Level", unit: .decibel,
                                        range: -60...0, defaultValue: -6, taper: .fader)
private let choice = ParameterDescriptor(address: .masterVolume, title: "Shape", unit: .choice,
                                         range: 0...3, defaultValue: 0, taper: .stepped,
                                         choices: ["A", "B", "C", "D"])

final class AutomationPointEditsTests: XCTestCase {
    func testFullLaneRefusesInsertionButKeepsTheLastValidDragAndUndoBoundary() async throws {
        try await MainActor.run {
            let target = ParameterAddress.masterVolume
            let store = ProjectStore()
            let initial = (0..<AutomationLane.maximumPoints).map { index in
                AutomationPoint(tick: Tick(index * 2), value: -12)
            }
            try store.perform(.setAutomation(target, points: initial))
            let original = store.project
            let baseLevel = original.master.volumeDB
            let before = store.undoStack.count
            for value in [-10.0, -6.5] {
                let full = try XCTUnwrap(store.project.automation(for: target))
                let moved = full.pointsRecording(value, at: 20, after: 20, initialValue: baseLevel)
                try store.perform(.setAutomation(target, points: moved), coalescingKey: "test.full")
            }
            let edited = store.project
            let current = try XCTUnwrap(edited.automation(for: target))
            XCTAssertEqual(current.points.count, AutomationLane.maximumPoints)
            XCTAssertEqual(current.points[10].value, -6.5)
            let extra = current.pointsRecording(-8, at: 21, after: 20, initialValue: baseLevel)
            XCTAssertThrowsError(try store.perform(.setAutomation(target, points: extra), coalescingKey: "test.full"))
            store.endGesture()
            XCTAssertEqual(store.project, edited)
            XCTAssertEqual(store.project.master.volumeDB, baseLevel)
            XCTAssertEqual(store.undoStack.count, before + 1)
            let fresh = current.pointsRecording(-9, at: 20, after: nil, initialValue: baseLevel)
            try store.perform(.setAutomation(target, points: fresh), coalescingKey: "test.full")
            store.endGesture()
            XCTAssertEqual(store.undoStack.count, before + 2)
            store.undo()
            XCTAssertEqual(store.project, edited)
            store.undo()
            XCTAssertEqual(store.project, original)
            store.redo()
            XCTAssertEqual(store.project, edited)
        }
    }

    private func lane(_ points: [(Tick, Double)]) -> AutomationLane {
        AutomationLane(target: .masterVolume, points: points.map { AutomationPoint(tick: $0.0, value: $0.1) })
    }
    private func ticks(_ points: [AutomationPoint]?) -> [Tick] { points?.map(\.tick) ?? [] }

    func testRecordingAtZeroAndReturningToAnEarlierTickReplaceOnlyThatPoint() throws {
        let first = lane([]).pointsRecording(-6, at: 0, after: nil, initialValue: -3)
        XCTAssertEqual(first, [AutomationPoint(tick: 0, value: -6)])
        var existing = lane([(0, -6), (60, -8), (100, -12), (200, -4)])
        existing.points[1].curve = 0.4
        let wrapped = existing.pointsRecording(-10, at: 60, after: 200, initialValue: -3)
        var expected = existing.points
        expected[1].value = -10
        XCTAssertEqual(wrapped, expected)
        let forward = existing.pointsRecording(-9, at: 150, after: 60, initialValue: -3)
        XCTAssertEqual(ticks(forward), [0, 60, 150, 200])
        XCTAssertEqual(forward[1], existing.points[1])
        try AutomationLane.validate(forward, range: level.range)
    }

    func testTwoFaderEventsInOneTickKeepTheLastValueAndUndoTogether() async throws {
        try await MainActor.run {
            let store = ProjectStore()
            let original = store.project
            let target = ParameterAddress.masterVolume
            for value in [-12.0, -8.375] {
                let existing = store.project.automation(for: target)
                let lane = existing ?? AutomationLane(target: target, points: [])
                let points = lane.pointsRecording(value, at: 240, after: existing?.points.last?.tick,
                                                  initialValue: original.master.volumeDB)
                try store.perform(.setAutomation(target, points: points), coalescingKey: "test.fader")
            }
            store.endGesture()
            let edited = store.project
            XCTAssertEqual(edited.master.volumeDB, original.master.volumeDB)
            let points = try XCTUnwrap(edited.automation(for: target)?.points)
            XCTAssertEqual(points.map(\.tick), [0, 239, 240])
            XCTAssertEqual(points.map(\.value), [original.master.volumeDB, original.master.volumeDB, -8.375])
            XCTAssertEqual(try ProjectCodec.decode(ProjectCodec.encode(edited)), edited)
            XCTAssertEqual(store.undoStack.count, 1)
            store.undo()
            XCTAssertEqual(store.project, original)
            store.redo()
            XCTAssertEqual(store.project, edited)
        }
    }

    func testAnAddedPointKeepsWhatTheLanePlaysThereAndTakesThePlaceOfOneOnTheSameTick() {
        let ramp = lane([(0, -40), (2 * quarter, -20)])
        let added = ramp.pointsAdding(at: quarter, fallback: -6)
        XCTAssertEqual(ticks(added), [0, quarter, 2 * quarter])
        XCTAssertEqual(added[1].value, -30, accuracy: 1e-9, "the point sits on the line, so nothing is heard to change")
        let again = AutomationLane(target: .masterVolume, points: added).pointsAdding(at: quarter, fallback: -6)
        XCTAssertEqual(again, added, "a second add on the same tick adds nothing")
        XCTAssertEqual(lane([]).pointsAdding(at: 3 * quarter, fallback: -6),
                       [AutomationPoint(tick: 3 * quarter, value: -6)], "an empty lane starts at the parameter's default")
    }

    func testDeleteTakesTheNearestPointWithinAQuarterAndNothingFurther() {
        let points = lane([(0, -40), (quarter, -30), (4 * quarter, -20)])
        XCTAssertEqual(ticks(points.pointsRemoving(near: quarter + 10)), [0, 4 * quarter])
        XCTAssertEqual(ticks(points.pointsRemoving(near: quarter / 3)), [quarter, 4 * quarter], "the nearer of two")
        XCTAssertNil(points.pointsRemoving(near: 2 * quarter + quarter / 2), "none within a quarter: nothing goes")
        XCTAssertNil(lane([]).pointsRemoving(near: 0))
    }

    func testANudgeMovesAChoiceOneStepAndARangeATwentiethAndStopsAtItsEnds() throws {
        let levels = lane([(0, -30)])
        XCTAssertEqual(try XCTUnwrap(levels.pointsNudging(near: 0, up: true, in: level)).first?.value, -27)
        XCTAssertEqual(try XCTUnwrap(levels.pointsNudging(near: 0, up: false, in: level)).first?.value, -33)
        XCTAssertEqual(try XCTUnwrap(lane([(0, -1)]).pointsNudging(near: 0, up: true, in: level)).first?.value, 0,
                       "held inside the range")
        XCTAssertNil(lane([(0, 0)]).pointsNudging(near: 0, up: true, in: level), "already at the top: no edit")
        XCTAssertEqual(try XCTUnwrap(lane([(0, 1)]).pointsNudging(near: 0, up: true, in: choice)).first?.value, 2)
        XCTAssertNil(lane([(0, 3)]).pointsNudging(near: 0, up: true, in: choice))
        XCTAssertNil(levels.pointsNudging(near: 2 * quarter, up: true, in: level), "no point near the playhead")
    }

    func testEveryEditPassesTheDoorAndIsOneUndoStep() async throws {
        try await MainActor.run {
            let store = ProjectStore()
            try store.perform(.setAutomation(.masterVolume, points: [AutomationPoint(tick: 0, value: -40),
                                                                     AutomationPoint(tick: 2 * quarter, value: -20)]))
            let start = store.project
            @MainActor func current() throws -> AutomationLane { try XCTUnwrap(store.project.automation(for: .masterVolume)) }
            try store.perform(.setAutomation(.masterVolume, points: current().pointsAdding(at: quarter, fallback: -6)))
            try store.perform(.setAutomation(.masterVolume,
                                             points: XCTUnwrap(current().pointsNudging(near: quarter, up: true, in: level))))
            try store.perform(.setAutomation(.masterVolume, points: XCTUnwrap(current().pointsRemoving(near: 0))))
            XCTAssertEqual(try current().points.map(\.value), [-27, -20])
            store.undo()
            store.undo()
            store.undo()
            XCTAssertEqual(store.project, start, "three edits, three undo steps, back where it began")
        }
    }

    func testTheFirstMovementOfAPassLeavesEverythingBeforeItAsItWas() throws {
        var seed: UInt64 = 7
        func below(_ limit: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int(seed >> 33) % limit
        }
        for _ in 0..<300 {
            var points: [AutomationPoint] = [], at = below(300)
            for _ in 0...below(5) {
                points.append(AutomationPoint(tick: Tick(at), value: -Double(below(60)), curve: Double(below(201) - 100) / 100))
                at += 1 + below(400)
            }
            let old = AutomationLane(target: .masterVolume, points: points)
            let near = points[below(points.count)].tick
            for touch in [0, 1, near, near + 1, near + 2, Tick(below(1_800))] {
                for stepped in [false, true] {
                    var new = old
                    new.points = old.pointsRecording(-3.5, at: touch, after: nil, initialValue: 0, stepped: stepped)
                    try AutomationLane.validate(new.points, range: level.range)
                    func plays(_ lane: AutomationLane, _ tick: Tick) throws -> Double {
                        try XCTUnwrap(stepped ? lane.heldValue(atPosition: Double(tick)) : lane.value(at: tick))
                    }
                    XCTAssertEqual(try plays(new, touch), -3.5)
                    let moved = try (0..<touch).filter { abs(try plays(new, $0) - plays(old, $0)) > 1e-9 }
                    XCTAssertEqual(moved.count, 0, "\(points.map(\.tick)) touched at \(touch), stepped \(stepped)")
                }
            }
        }
    }

    func testALaneWithRoomForOnePointTakesTheMovementWithoutTheHeldOne() throws {
        let points = (0..<AutomationLane.maximumPoints - 1).map { AutomationPoint(tick: Tick($0 * 4), value: -12) }
        let lane = AutomationLane(target: .masterVolume, points: points)
        let moved = lane.pointsRecording(-6, at: 22, after: nil, initialValue: 0)
        XCTAssertEqual(moved.count, AutomationLane.maximumPoints)
        XCTAssertNoThrow(try AutomationLane.validate(moved, range: level.range))
    }
}

extension AutomationPointEditsTests {
    func testAddingAtAnExistingPointPreservesItsOutgoingBendExactly() {
        var existing = lane([(0, -48), (quarter, -12.345), (3 * quarter, -4)])
        existing.points[0].curve = -0.75
        existing.points[1].curve = 0.88
        existing.points[2].curve = 0.25
        for point in existing.points {
            XCTAssertEqual(existing.pointsAdding(at: point.tick, fallback: -6), existing.points)
        }
    }

    func testAddingInsideACurvePreservesPlaybackOnBothSidesIncludingFractionalTicks() throws {
        for curve in [-1.0, -0.33, 0, 0.44, 1] {
            var original = lane([(120, -3), (2_040, -54), (3_000, -15)])
            original.points[0].curve = curve
            original.points[1].curve = -0.45
            var edited = original
            for tick: Tick in [600, 121, 2_039, 1_800, 2_360] {
                edited.points = edited.pointsAdding(at: tick, fallback: -6)
            }
            try AutomationLane.validate(edited.points, range: level.range)
            XCTAssertEqual(edited.points.count, 8)
            var error = 0.0
            for position in stride(from: 0.0, through: 3_120.0, by: 0.25) {
                let before = try XCTUnwrap(original.value(atPosition: position))
                let after = try XCTUnwrap(edited.value(atPosition: position))
                error = max(error, abs(after - before))
            }
            XCTAssertLessThan(error, 1e-10, "curve \(curve)")
        }
    }
}

extension AutomationPointEditsTests {
    func testAddingAtPlayheadKeepsTheWaveformUntilTheActualSwitch() throws {
        var song = Project(tempo: 120)
        let keys = TrackID()
        try Command.addTrack(id: keys, name: "Keys", kind: .instrument, index: nil).apply(to: &song)
        let address = ParameterAddress(.track(keys), SynthParameter.waveform.key)
        let descriptor = try XCTUnwrap(song.descriptor(for: address))
        XCTAssertEqual(descriptor.taper, .stepped)
        let lane = AutomationLane(target: address, points: [AutomationPoint(tick: 0, value: 0),
                                                             AutomationPoint(tick: 960, value: 3)])
        let added = lane.pointsAdding(at: 600, fallback: descriptor.defaultValue, stepped: descriptor.taper == .stepped)
        try Command.setAutomation(address, points: added).apply(to: &song)
        let saved = try ProjectCodec.decode(ProjectCodec.encode(song))
        let reopened = try XCTUnwrap(saved.automation(for: address))
        XCTAssertEqual(reopened.points.map(\.value), [0, 0, 3])
        XCTAssertEqual(reopened.heldValue(atPosition: 959.75), 0)
        XCTAssertEqual(reopened.heldValue(atPosition: 960), 3)
    }

    func testCurveInsertionReopensAndUndoesAsOneEditWhileRepetitionDoesNothing() async throws {
        try await MainActor.run {
            let store = ProjectStore()
            let target = ParameterAddress.masterVolume
            let original = AutomationLane(target: target, points: [AutomationPoint(tick: 0, value: -48, curve: 0.8),
                                                                     AutomationPoint(tick: 960, value: -3)])
            try store.perform(.setAutomation(target, points: original.points))
            let before = store.project
            let count = store.undoStack.count
            let added = original.pointsAdding(at: 240, fallback: -6)
            try store.perform(.setAutomation(target, points: added))
            let saved = try ProjectCodec.decode(ProjectCodec.encode(store.project))
            let reopened = try XCTUnwrap(saved.automation(for: target))
            XCTAssertEqual(reopened.points[0].curve, 0.2, accuracy: 1e-14)
            XCTAssertEqual(reopened.points[1].curve, 0.6, accuracy: 1e-14)
            try store.perform(.setAutomation(target, points: reopened.pointsAdding(at: 240, fallback: -6)))
            XCTAssertEqual(store.undoStack.count, count + 1)
            store.undo()
            XCTAssertEqual(store.project, before)
            store.redo()
            XCTAssertEqual(store.project, saved)
        }
    }
}

extension AutomationPointEditsTests {
    func testSnappedTapReplacesJustTheValueAndKeepsTheNextBend() {
        var existing = lane([(0, -48), (quarter, -18), (2 * quarter, -4)])
        existing.points[0].curve = -0.5
        existing.points[1].curve = 0.875
        let changed = existing.pointsPlacing(at: quarter, value: -7.375, stepped: false)
        existing.points[1].value = -7.375
        XCTAssertEqual(changed, existing.points)
    }

    func testRemovingASplitRejoinsOnlyUneditedCurves() throws {
        for curve in [-1.0, -0.625, 0.625, 1] {
            var original = lane([(0, -44), (1_920, -10)])
            original.points[0].curve = curve
            var inserted = original
            inserted.points = original.pointsAdding(at: 720, fallback: -6)
            let removed = try XCTUnwrap(inserted.pointsRemoving(near: 720, reach: 0))
            XCTAssertEqual(removed, original.points)
            var adjusted = inserted
            adjusted.points[1].value += 1
            let afterValueChange = try XCTUnwrap(adjusted.pointsRemoving(near: 720, reach: 0))
            XCTAssertEqual(afterValueChange.first, inserted.points.first)
            adjusted = inserted
            adjusted.points[1].curve = 0
            let afterHandleChange = try XCTUnwrap(adjusted.pointsRemoving(near: 720, reach: 0))
            XCTAssertEqual(afterHandleChange.first, inserted.points.first)
        }
    }

    func testInsertBeforeOrAfterLaneLeavesExistingSegmentsUntouched() throws {
        var original = lane([(960, -6), (1_920, -30)])
        original.points[0].curve = -0.95
        let first = original.pointsAdding(at: 0, fallback: -8)
        XCTAssertEqual(first, [AutomationPoint(tick: 0, value: -6)] + original.points)
        let last = original.pointsAdding(at: 3_840, fallback: -8)
        XCTAssertEqual(last, original.points + [AutomationPoint(tick: 3_840, value: -30)])
        try AutomationLane.validate(first, range: level.range)
        try AutomationLane.validate(last, range: level.range)
    }
}
