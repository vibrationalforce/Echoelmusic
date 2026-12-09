import EchoelCore
import Foundation
import XCTest

final class NativeDocumentTests: XCTestCase {
    @MainActor func testSixSceneTargetsSaveTheCorrectADMPositionAndRetainTimedMoves() async throws {
        let files = FileManager.default
        let package = files.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".echoel")
        defer { try? files.removeItem(at: package) }
        let track = Track(name: "Object", kind: .audio)
        let store = ProjectStore(project: Project(tracks: [track]))
        let initial = SpatialPosition(azimuth: -13, elevation: 17, distance: 0.65)
        try store.perform(.setSpatialPosition(track: track.id, position: initial))
        try ProjectLibrary(directory: package.deletingLastPathComponent()).write(store.project, to: package)
        let expected: [SpatialPlacement: SIMD3<Float>] = [
            .front: [0, 0, -1], .left: [-1, 0, 0], .back: [0, 0, 1],
            .right: [1, 0, 0], .above: [0, 1, 0], .below: [0, -1, 0],
        ]
        for direction in SpatialPlacement.allCases {
            let old = try NativeSongFile.open(package)
            try store.perform(direction.commands(in: old, for: XCTUnwrap(old.track(track.id))), title: "Place object")
            try NativeSongFile.save(store.project, replacing: old, at: package)
            let fromFile = try NativeSongFile.open(package)
            let pose = try XCTUnwrap(fromFile.track(track.id)?.spatialObject?.position)
            XCTAssertEqual(pose.distance, 0.65)
            let actual = SpatialPlacement.point(for: pose)
            let reference = try XCTUnwrap(expected[direction]) * 0.65
            for axis in 0..<3 { XCTAssertEqual(actual[axis], reference[axis], accuracy: 1e-6) }
        }
        let old = store.project
        let later = SpatialPosition(azimuth: -37, elevation: 29, distance: 0.3)
        try store.perform(old.spatialCommands(track: track.id, position: later, at: 960), title: "Later move")
        let animated = store.project
        try store.perform(SpatialPlacement.left.commands(in: animated, for: XCTUnwrap(animated.track(track.id))), title: "Move start")
        try NativeSongFile.save(store.project, replacing: old, at: package)
        let result = try NativeSongFile.open(package), channel = try XCTUnwrap(result.track(track.id))
        XCTAssertEqual(result.spatialPosition(of: channel, at: 0), SpatialPlacement.left.position(distance: 0.65))
        XCTAssertEqual(result.spatialPosition(of: channel, at: 960), later)
        XCTAssertThrowsError(try NativeSongFile.save(old, replacing: old, at: package))
        XCTAssertEqual(try NativeSongFile.open(package), result)
    }
}
