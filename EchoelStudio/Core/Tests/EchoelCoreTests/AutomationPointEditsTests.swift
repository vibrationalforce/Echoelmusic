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
}
