import EchoelCore
import XCTest

final class EffectPadTests: XCTestCase {
    func testCornerWeightsAndEdges() {
        XCTAssertEqual(EffectPad.weights(x: -1, y: 1), [1, 0, 0, 0])
        XCTAssertEqual(EffectPad.weights(x: 2, y: -1), [0, 0, 0, 1])
        XCTAssertEqual(EffectPad.weights(x: 0.25, y: 0.5), [0.375, 0.125, 0.375, 0.125])
        XCTAssertEqual(EffectPad.weights(x: .nan, y: .infinity), [0.25, 0.25, 0.25, 0.25])
    }

    func testGroupedWritesAcrossControlsAndEventsUndoTogether() async throws {
        try await MainActor.run {
            let store = ProjectStore()
            let before = store.project
            for value in [125.0, 135] {
                try store.withGesture(key: "pad") {
                    try store.perform(.setTempo(bpm: value), coalescingKey: "tempo")
                    try store.perform(.setPan(.master, pan: value / 200), coalescingKey: "pan")
                }
            }
            store.endGesture()
            XCTAssertEqual(store.undoStack.count, 1)
            store.undo()
            XCTAssertEqual(store.project, before)
            store.redo()
            XCTAssertEqual(store.project.tempo, 135)
        }
    }

    func testTwoPadDragsWithAnInterveningKnobEditUndoToTheOriginalInsert() async throws {
        try await MainActor.run {
            let insert = InsertID()
            var original = Project()
            try Command.addMasterInsert(id: insert, plugin: StandardEffect.delay.component, index: nil)
                .apply(to: &original)
            try Command.setMasterInsertState(insert, Data([1])).apply(to: &original)
            let store = ProjectStore(project: original)

            @MainActor func drag(to state: Data) throws {
                try store.withGesture(key: "xy." + insert.description) {
                    try store.perform([.setMasterInsertState(insert, state)], title: "Move XY Pad")
                }
                store.endGesture()
            }

            try drag(to: Data([2]))
            let afterFirstDrag = store.project
            // The knob changed the live unit. The next drag captures it before opening its gesture.
            let pendingKnobState = Data([3])
            try store.perform([.setMasterInsertState(insert, pendingKnobState)], title: "Plugin Settings")
            let afterKnob = store.project
            try drag(to: Data([4]))

            XCTAssertEqual(store.project.masterInserts.first?.state, Data([4]))
            XCTAssertEqual(store.undoStack.map(\.title), ["Move XY Pad", "Plugin Settings", "Move XY Pad"])
            store.undo()
            XCTAssertEqual(store.project, afterKnob)
            store.undo()
            XCTAssertEqual(store.project, afterFirstDrag)
            store.undo()
            XCTAssertEqual(store.project, original)
            XCTAssertFalse(store.canUndo)
        }
    }
}
