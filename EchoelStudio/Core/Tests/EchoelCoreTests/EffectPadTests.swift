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
}
