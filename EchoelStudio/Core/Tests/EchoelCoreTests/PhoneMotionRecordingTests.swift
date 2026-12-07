import XCTest
@testable import EchoelCore

final class PhoneMotionRecordingTests: XCTestCase {
    func testPhoneGestureLandsWithGapsInOneUndoAndReopens() async throws {
        try await MainActor.run {
            let store = ProjectStore()
            var recording = PhoneMotionRecording()
            for (tick, value): (Double, Double?) in [(0, 0.1), (20, 0.4), (40, nil), (60, 0.6), (80, 0.8)] {
                recording.record(at: tick) { source in
                    switch source {
                    case .motionTiltX: value
                    case .motionTiltY: 0.5
                    default: nil
                    }
                }
            }
            let result = try recording.commit(to: store)
            XCTAssertEqual(result.channels, 2)
            XCTAssertFalse(result.reachedLimit)
            let reopened = try ProjectCodec.decode(ProjectCodec.encode(store.project))
            let tilt = try XCTUnwrap(reopened.bodyTake(of: .motionTiltX))
            XCTAssertEqual(try XCTUnwrap(tilt.value(atPosition: 10)), 0.25, accuracy: 1e-12)
            XCTAssertNil(tilt.value(atPosition: 50))
            XCTAssertEqual(try XCTUnwrap(tilt.value(atPosition: 70)), 0.7, accuracy: 1e-12)
            XCTAssertEqual(reopened.bodyTake(of: .motionTiltY)?.value(atPosition: 50), 0.5)
            XCTAssertNil(reopened.bodyTake(of: .motionRotation))
            XCTAssertNil(reopened.bodyTake(of: .heartRate))
            store.undo()
            XCTAssertTrue(store.project.bodyTakes.isEmpty)
            store.redo()
            XCTAssertEqual(store.project, reopened)
        }
    }

    func testSeekLeavesUnvisitedTimeEmptyAndAnAbsentOverdubLeavesTheOriginal() async throws {
        try await MainActor.run {
            let store = ProjectStore()
            var recording = PhoneMotionRecording()
            recording.record(at: 0) { _ in 0 }
            recording.record(at: 20) { _ in 0.75 }
            recording.jump(from: 20, to: 100)
            recording.record(at: 100) { _ in 0.25 }
            recording.record(at: 120) { _ in 1 }
            _ = try recording.commit(to: store)
            let before = store.project
            let take = try XCTUnwrap(before.bodyTake(of: .motionEnergy))
            XCTAssertNil(take.value(atPosition: 60))
            XCTAssertEqual(take.value(atPosition: 110), 0.625)
            var absent = PhoneMotionRecording()
            absent.record(at: 0) { _ in nil }
            absent.record(at: 100) { _ in nil }
            XCTAssertEqual(try absent.commit(to: store).channels, 0)
            XCTAssertEqual(store.project, before)
            store.undo()
            XCTAssertTrue(store.project.bodyTakes.isEmpty)
        }
    }
}
