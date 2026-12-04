import EchoelCore
import EchoelKernels
import XCTest

final class MasteringStyleSelectionTests: XCTestCase {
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
