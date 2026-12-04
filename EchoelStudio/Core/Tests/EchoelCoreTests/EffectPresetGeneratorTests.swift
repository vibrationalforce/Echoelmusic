import EchoelCore
import XCTest

final class EffectPresetGeneratorTests: XCTestCase {
    func testSeedBoundsWholeChoicesAndLockedValues() throws {
        let rows: [EffectPresetGenerator.Parameter] = [
            .init("time", 0.01...2), .init("mode", 0...5, stepped: true), .init("mix", 0...1)
        ]
        let limits: [String: ClosedRange<Float>] = ["time": 0.2...0.4, "mode": 1.1...4.8, "mix": 0.6...0.6]
        var observed: Set<Float> = []
        var times: Set<Float> = []
        for seed in UInt64(0)..<128 {
            let a = try EffectPresetGenerator.values(for: rows, seed: seed, limits: limits)
            XCTAssertEqual(a, try EffectPresetGenerator.values(for: rows.reversed(), seed: seed, limits: limits))
            let time = try XCTUnwrap(a["time"]), mode = try XCTUnwrap(a["mode"])
            XCTAssertTrue((0.2...0.4).contains(time))
            XCTAssertEqual(a["mix"], 0.6)
            observed.insert(mode)
            times.insert(time)
        }
        XCTAssertEqual(observed, [2, 3, 4])
        XCTAssertGreaterThan(times.count, 120)
    }

    func testBadRangesAndNamesAreRejected() {
        let p = EffectPresetGenerator.Parameter("mode", 0...1, stepped: true)
        for limits: [String: ClosedRange<Float>] in [["mode": 0.1...0.9], ["mode": 2...3], ["typo": 0...1]] {
            XCTAssertThrowsError(try EffectPresetGenerator.values(for: [p], seed: 1, limits: limits))
        }
        XCTAssertThrowsError(try EffectPresetGenerator.values(for: [p, p], seed: 1))
        XCTAssertThrowsError(try EffectPresetGenerator.values(for: [.init("bad", 0...Float.infinity)], seed: 1))
        XCTAssertThrowsError(try EffectPresetGenerator.values(for: [], seed: 1))
    }

    func testApplyingToTrackOrMasterIsOneExactUndoAndEncodingFailureChangesNothing() async throws {
        try await MainActor.run {
            let store = ProjectStore(), track = TrackID(), a = InsertID(), b = InsertID()
            try store.perform(.addTrack(id: track, name: "Bus", kind: .audio, index: nil))
            try store.perform(.addInsert(track: track, id: a, plugin: StandardEffect.delay.component, index: nil))
            try store.perform(.addMasterInsert(id: b, plugin: StandardEffect.reverb.component, index: nil))
            try store.perform(.setInsertState(track: track, a, Data([42])))
            for (id, owner, expected) in [(a, Optional(track), StandardEffect.delay), (b, nil, .reverb)] {
                let before = store.project, count = store.undoStack.count
                try EffectPresetGenerator.apply(to: id, track: owner, in: store, seed: 2, parameters: { effect in
                    XCTAssertEqual(effect, expected)
                    return [.init("mix", 0...1), .init("size", 0.1...0.9)]
                }, encode: { values, effect in
                    XCTAssertEqual(effect, expected)
                    XCTAssertEqual(Set(values.keys), ["mix", "size"])
                    return Data([73])
                })
                let after = store.project
                XCTAssertNotEqual(after, before)
                XCTAssertEqual(DeviceComparison.current(.insert(id), in: after), .state(Data([73])))
                XCTAssertEqual(store.undoStack.count, count + 1)
                store.undo()
                XCTAssertEqual(store.project, before)
                store.redo()
                XCTAssertEqual(store.project, after)
                XCTAssertThrowsError(try EffectPresetGenerator.apply(to: id, track: owner, in: store, seed: 2,
                    parameters: { _ in [.init("mix", 0...1)] }, encode: { _, _ in nil }))
                XCTAssertEqual(store.project, after)
                XCTAssertEqual(store.undoStack.count, count + 1)
            }
        }
    }
}
