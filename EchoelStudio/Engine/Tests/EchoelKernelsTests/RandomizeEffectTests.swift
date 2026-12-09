import EchoelCore
import EchoelKernels
import XCTest

final class RandomizeEffectTests: XCTestCase {
    func testButtonActionUsesRealCatalogAndRestoresPreviousInsert() async throws {
        try await MainActor.run {
            let store = ProjectStore(), track = TrackID(), id = InsertID()
            try store.perform(.addTrack(id: track, name: "Bus", kind: .audio, index: nil))
            try store.perform(.addInsert(track: track, id: id, plugin: StandardEffect.duck.component, index: nil))
            let before = store.project, count = store.undoStack.count
            try StandardEffectSettings.randomize(id, owner: .track(track), in: store, seed: 647)
            let data = try XCTUnwrap(store.project.track(track)?.inserts.first?.state)
            let values = StandardEffectSettings.values(in: data, for: .duck)
            let rows = EffectKernel.parameters(for: .duck)
            XCTAssertEqual(values.count, rows.count)
            for (row, value) in zip(rows, values) {
                XCTAssertEqual(row.address, value.address)
                XCTAssertTrue(row.range.contains(value.value))
                if row.unit == .choice { XCTAssertEqual(value.value, value.value.rounded()) }
            }
            XCTAssertEqual(store.undoStack.count, count + 1)
            store.undo()
            XCTAssertEqual(store.project, before)
            try StandardEffectSettings.randomize(id, owner: .track(track), in: store, seed: 647)
            XCTAssertEqual(store.project.track(track)?.inserts.first?.state, data)
            let firstChoice = store.project
            let edited = try XCTUnwrap(StandardEffectSettings.state(["rate": 1], for: .duck))
            try store.perform([.setInsertState(track: track, id, edited)], title: "Plugin Settings")
            let afterKnob = store.project
            try StandardEffectSettings.randomize(id, owner: .track(track), in: store, seed: 648)
            store.undo()
            XCTAssertEqual(store.project, afterKnob)
            store.undo()
            XCTAssertEqual(store.project, firstChoice)
            store.undo()
            XCTAssertEqual(store.project, before)
        }
    }
}
