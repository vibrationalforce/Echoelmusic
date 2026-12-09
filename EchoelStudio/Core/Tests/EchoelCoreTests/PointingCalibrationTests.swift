import Foundation
import XCTest
@testable import EchoelCore

final class PointingCalibrationTests: XCTestCase {
    // Columns are the physical screen-right, screen-up and screen-normal vectors in the room.
    // Rotating a portrait device 90 degrees about its own normal exchanges its first two axes.
    private func measured(yaw: Double, elevation: Double, landscape: Bool) throws -> PointingDirection {
        let c = cos(yaw), s = sin(yaw), a = cos(elevation), b = sin(elevation)
        let forward = SIMD3(s * a, c * a, b)
        let right = SIMD3(c, -s, 0)
        let up = SIMD3(-s * b, -c * b, a)
        let normal = -forward
        let row = landscape ? SIMD3(up.z, -right.z, normal.z) : SIMD3(right.z, up.z, normal.z)
        let gravity = -row
        return try XCTUnwrap(PointingDirection(zRow: row, zColumn: normal, gravity: gravity))
    }

    func testCalibratedDirectionIsIndependentOfScreenRollAndRoomHeading() throws {
        for yaw in [0.0, 0.8, -2.5] {
            for landscape in [false, true] {
                var tracking = PointingCalibration()
                let zero = try measured(yaw: yaw, elevation: 0, landscape: landscape)
                tracking.observe(zero, seconds: 1)
                XCTAssertTrue(tracking.setNeutral(at: 1))
                let neutral = try XCTUnwrap(tracking.position(at: 1))
                XCTAssertEqual(neutral.right, 0, accuracy: 1e-10)
                XCTAssertEqual(neutral.up, 0, accuracy: 1e-10)
                let target = try measured(yaw: yaw + .pi / 6, elevation: .pi / 6, landscape: !landscape)
                tracking.observe(target, seconds: 1.25)
                let result = try XCTUnwrap(tracking.position(at: 1.25))
                XCTAssertEqual(result.right, sqrt(3.0) / 4, accuracy: 1e-10)
                XCTAssertEqual(result.up, 0.5, accuracy: 1e-10)
            }
        }
    }

    func testLossStaleAndRecalibrationCannotReuseAPreviewReference() throws {
        var tracker = PointingCalibration()
        let neutral = try XCTUnwrap(PointingDirection(x: 0, y: 1, z: 0))
        tracker.observe(neutral, seconds: 2)
        XCTAssertTrue(tracker.setNeutral(at: 2))
        let original = try XCTUnwrap(tracker.position(at: 2)).reference
        // A duplicate leaves the last accepted reading alone.
        tracker.observe(nil, seconds: 1.9)
        XCTAssertEqual(tracker.position(at: 2.1)?.reference, original)
        XCTAssertNil(tracker.position(at: 2.501))
        tracker.observe(neutral, seconds: 2.6)
        XCTAssertFalse(tracker.status(at: 2.6).canPreview)
        XCTAssertTrue(tracker.setNeutral(at: 2.6))
        XCTAssertNotEqual(tracker.position(at: 2.6)?.reference, original)
        tracker.observe(nil, seconds: 2.7)
        XCTAssertNil(tracker.status(at: 2.7).reference)
        let vertical = try XCTUnwrap(PointingDirection(x: 0, y: 0, z: 1))
        tracker.observe(vertical, seconds: 2.8)
        XCTAssertFalse(tracker.setNeutral(at: 2.8))
        tracker.observe(neutral, seconds: 3.0)
        XCTAssertTrue(tracker.setNeutral(at: 3.0))
        tracker.observe(try XCTUnwrap(PointingDirection(x: 0, y: -1, z: 0)), seconds: 3.2)
        XCTAssertFalse(tracker.status(at: 3.2).canPreview)
        tracker.observe(neutral, seconds: 4.0)
        XCTAssertNil(tracker.status(at: 4).reference)
        XCTAssertNil(PointingDirection(zRow: .zero, zColumn: .zero, gravity: SIMD3(0, 0, -1)))
        XCTAssertNil(PointingDirection(x: .nan, y: 1, z: 0))
    }

    func testCapturedPositionPreviewsSameEditsAndUndoRestoresSavedProject() async throws {
        try await MainActor.run {
            var tracker = PointingCalibration()
            tracker.observe(try XCTUnwrap(PointingDirection(x: 0, y: 1, z: 0)), seconds: 5)
            XCTAssertTrue(tracker.setNeutral(at: 5))
            tracker.observe(try XCTUnwrap(PointingDirection(x: 0.5, y: sqrt(0.5), z: 0.5)), seconds: 5.1)
            let position = try XCTUnwrap(tracker.position(at: 5.1))
            for kind in [TrackKind.instrument, .audio] {
                var project = Project()
                let id = TrackID()
                try Command.addTrack(id: id, name: "Track", kind: kind, index: nil).apply(to: &project)
                let store = ProjectStore(project: project)
                let first = try position.preview(in: store, track: id)
                let second = try position.preview(in: store, track: id)
                XCTAssertEqual(first.detail, second.detail)
                XCTAssertEqual(store.project, project)
                XCTAssertFalse(store.canUndo)
                try second.apply(to: store)
                XCTAssertEqual(store.project.track(id)?.mixer.pan, 0.5)
                if kind == .instrument {
                    XCTAssertEqual(store.project.value(of: .init(.track(id), SynthParameter.cutoff.key)), 3_286)
                }
                XCTAssertEqual(store.undoStack.count, 1)
                store.undo()
                XCTAssertEqual(store.project, project)
            }
        }
    }
}
