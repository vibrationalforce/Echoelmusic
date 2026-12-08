import Foundation
import XCTest
@testable import EchoelCore

final class RoomTriangulationTests: XCTestCase {
    private static func direction(_ vector: SIMD3<Double>) throws -> PointingDirection {
        try XCTUnwrap(PointingDirection(x: vector.x, y: vector.y, z: vector.z))
    }

    func testTwoCalibratedSightingsRecoverTheSameTargetFromDifferentBaselines() async throws {
        try await MainActor.run {
            var project = Project()
            let id = TrackID()
            try Command.addTrack(id: id, name: "Room", kind: .audio, index: nil).apply(to: &project)
            let store = ProjectStore(project: project)
            for heading in [0.0, 1.4] {
                let forward = SIMD3(sin(heading), cos(heading), 0.0)
                let right = SIMD3(cos(heading), -sin(heading), 0.0)
                let target = 2 * forward - right + SIMD3(0, 0, 2)
                for baseline in [0.5, 1.25] {
                    var tracking = PointingCalibration()
                    tracking.observe(try Self.direction(forward), seconds: 0)
                    XCTAssertTrue(tracking.setNeutral(at: 0))
                    tracking.observe(try Self.direction(target), seconds: 0.1)
                    let first = try XCTUnwrap(tracking.roomBearing(at: 0.1))
                    tracking.observe(try Self.direction(target - baseline * right), seconds: 0.2)
                    let second = try XCTUnwrap(tracking.roomBearing(at: 0.2))
                    let preview = try first.target(sightedFromRight: second, baselineMetres: baseline, radiusMetres: 4)
                    XCTAssertEqual(preview, try first.target(sightedFromRight: second, baselineMetres: baseline, radiusMetres: 4))
                    XCTAssertEqual(preview.rangeMetres, 3, accuracy: 1e-10)
                    XCTAssertEqual(preview.position.azimuth, 26.5650511771, accuracy: 1e-8)
                    XCTAssertEqual(preview.position.elevation, 41.8103148958, accuracy: 1e-8)
                    XCTAssertEqual(preview.position.distance, 0.75, accuracy: 1e-10)
                    XCTAssertEqual(store.project, project)
                    let edits = store.project.spatialCommands(track: id, position: preview.position, at: 240)
                    try store.perform(edits, title: "Write 3D Position")
                    let track = try XCTUnwrap(store.project.track(id))
                    XCTAssertEqual(store.project.spatialPosition(of: track, at: 240), preview.position)
                    store.undo()
                    XCTAssertEqual(store.project, project)
                }
            }
        }
    }

    func testRejectsParallelDivergingSkewUnscaledAndStaleSightings() throws {
        var tracking = PointingCalibration()
        let front = try Self.direction(SIMD3(0, 1, 0))
        tracking.observe(front, seconds: 1)
        XCTAssertTrue(tracking.setNeutral(at: 1))
        let first = try XCTUnwrap(tracking.roomBearing(at: 1))
        func check(_ ray: SIMD3<Double>, time: Double, radius: Double = 3, baseline: Double = 1,
                   _ error: RoomBearing.Failure) throws {
            tracking.observe(try Self.direction(ray), seconds: time)
            let second = try XCTUnwrap(tracking.roomBearing(at: time))
            XCTAssertThrowsError(try first.target(sightedFromRight: second, baselineMetres: baseline,
                                                  radiusMetres: radius)) { XCTAssertEqual($0 as? RoomBearing.Failure, error) }
        }
        try check(SIMD3(0, 1, 0), time: 1.1, .poorAngle)
        try check(SIMD3(-0.01, 1, 0), time: 1.2, .poorAngle)
        try check(SIMD3(1, 1, 0), time: 1.3, .behindPhone)
        try check(SIMD3(-1, 1, 1), time: 1.4, .missedTarget)
        try check(SIMD3(-1, 2, 0), time: 1.5, radius: 1, .outsideRadius)
        try check(SIMD3(-1, 2, 0), time: 1.6, baseline: .nan, .invalidScale)
        try check(SIMD3(-1, 2, 0), time: 1.7, radius: .infinity, .invalidScale)
        XCTAssertNil(tracking.roomBearing(at: 2.3))
        tracking.observe(front, seconds: 2.4)
        XCTAssertTrue(tracking.setNeutral(at: 2.4))
        try check(SIMD3(-1, 2, 0), time: 2.5, .newReference)
    }
}
