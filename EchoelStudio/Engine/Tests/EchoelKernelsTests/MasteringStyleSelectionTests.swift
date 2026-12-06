import EchoelCore
import EchoelKernels
import XCTest

final class MasteringStyleSelectionTests: XCTestCase {
    func testUntitledCaptureAfterChangingStylePreservesWarmOnUndo() async throws {
        try await MainActor.run {
            let store = ProjectStore()
            let id = try MasteringStyle.warm.apply(in: store)
            _ = try MasteringStyle.clear.apply(in: store, insert: id)
            let count = store.undoStack.count
            let edited = try XCTUnwrap(StandardEffectSettings.state(["ceiling": -3], for: .deepmaster))
            try store.absorb([.setMasterInsertState(id, edited)])
            XCTAssertEqual(store.undoStack.count, count)
            store.undo()
            XCTAssertEqual(store.project.masterInserts.first?.state, MasteringStyle.warm.state)
            store.redo()
            XCTAssertEqual(store.project.masterInserts.first?.state, edited)
        }
    }

    func testChoosingAStyleAddsOrUpdatesOnlyItsInsertInOneStep() async throws {
        try await MainActor.run {
            let store = ProjectStore(), unrelated = InsertID()
            try store.perform(.addMasterInsert(id: unrelated, plugin: StandardEffect.delay.component, index: nil))
            let before = store.project, count = store.undoStack.count
            let id = try MasteringStyle.warm.apply(in: store)
            XCTAssertEqual(store.project.masterInserts.map(\.id), [unrelated, id])
            XCTAssertEqual(store.project.masterInserts.last?.state, MasteringStyle.warm.state)
            XCTAssertEqual(store.undoStack.count, count + 1)
            let warm = store.project
            let edited = try XCTUnwrap(StandardEffectSettings.state(["ceiling": -3], for: .deepmaster))
            try store.perform([.setMasterInsertState(id, edited)], title: "Plugin Settings")
            let afterKnob = store.project
            _ = try MasteringStyle.clear.apply(in: store, insert: id)
            XCTAssertEqual(store.project.masterInserts.map(\.id), [unrelated, id])
            XCTAssertEqual(store.project.masterInserts.last?.state, MasteringStyle.clear.state)
            XCTAssertThrowsError(try MasteringStyle.clear.apply(in: store, insert: unrelated))
            store.undo()
            XCTAssertEqual(store.project, afterKnob)
            store.undo()
            XCTAssertEqual(store.project, warm)
            store.undo()
            XCTAssertEqual(store.project, before)
        }
    }
}
