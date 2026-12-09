import EchoelCore
import Foundation
import XCTest

final class VisionSongTests: XCTestCase {
    @MainActor func testDraggingASourcePersistsItsContinuousAnglesAndDistanceAndUndoRestoresTheSong() async throws {
        let files = FileManager.default
        let package = files.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".echoel")
        defer { try? files.removeItem(at: package) }
        let left = Track(name: "Keys", kind: .instrument), right = Track(name: "Voice", kind: .audio)
        let original = Project(tracks: [left, right])
        try ProjectLibrary(directory: package.deletingLastPathComponent()).write(original, to: package)
        let song = VisionSong()
        song.open(package)
        song.track = right.id
        let start = try XCTUnwrap(song.position)
        let wanted = SpatialPosition(azimuth: -41, elevation: 27, distance: 0.63)
        let point = SpatialPlacement.point(for: wanted)
        let drag = try XCTUnwrap(SpatialPlacement.position(at: point, previous: start))
        song.place(drag)
        XCTAssertTrue(song.message.isEmpty, song.message)
        let saved = try NativeSongFile.open(package)
        let object = try XCTUnwrap(saved.track(right.id)?.spatialObject?.position)
        XCTAssertEqual(object.azimuth, wanted.azimuth, accuracy: 0.0001)
        XCTAssertEqual(object.elevation, wanted.elevation, accuracy: 0.0001)
        XCTAssertEqual(object.distance, wanted.distance, accuracy: 0.0001)
        XCTAssertNil(saved.track(left.id)?.spatialObject)
        song.undo()
        XCTAssertEqual(try NativeSongFile.open(package), original)
        song.open(package)
        song.track = right.id
        XCTAssertEqual(song.position, start)
        XCTAssertEqual(SpatialPlacement.position(at: .zero, previous: wanted), .init(azimuth: -41, elevation: 27, distance: 0))
        XCTAssertEqual(SpatialPlacement.position(at: [0, 2, 0], previous: wanted), .init(azimuth: -41, elevation: 90, distance: 1))
        XCTAssertNil(SpatialPlacement.position(at: [Float.nan, 0, 0], previous: wanted))
    }

    @MainActor func testCancelledAndOverlappingGesturesKeepObjectIdentityAndProtectTheCurrentDocument() async throws {
        let files = FileManager.default
        let package = files.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".echoel")
        defer { try? files.removeItem(at: package) }
        let original = Project(tracks: [Track(name: "Voice", kind: .audio), Track(name: "Keys", kind: .instrument)])
        let selected = original.tracks[1].id
        try ProjectLibrary(directory: package.deletingLastPathComponent()).write(original, to: package)
        let file = package.appendingPathComponent(ProjectLibrary.documentName)
        let untouched = try Data(contentsOf: file)
        let song = VisionSong()
        song.open(package)
        song.track = selected

        // A preview only reads its origin. Cancelling before release must leave the file byte-identical.
        let firstWindow = try XCTUnwrap(song.placementOrigin)
        let otherWindow = try XCTUnwrap(song.placementOrigin)
        _ = SpatialPlacement.position(at: [0.1, 0.2, -0.3], previous: firstWindow.position)
        XCTAssertFalse(song.store.canUndo)
        XCTAssertEqual(try Data(contentsOf: file), untouched)

        let left = SpatialPlacement.left.position(distance: 0.7)
        song.finishPlacement(left, from: firstWindow)
        let firstSave = try Data(contentsOf: file)
        let firstObject = try XCTUnwrap(NativeSongFile.open(package).track(selected)?.spatialObject)
        XCTAssertEqual(firstObject.number, original.spatialNumbers[selected])
        song.finishPlacement(SpatialPlacement.above.position(distance: 0.9), from: otherWindow)
        XCTAssertEqual(try Data(contentsOf: file), firstSave)

        let fresh = try XCTUnwrap(song.placementOrigin)
        song.track = original.tracks[0].id
        song.finishPlacement(SpatialPlacement.front.position(distance: 0.5), from: fresh)
        XCTAssertEqual(try Data(contentsOf: file), firstSave)
        song.open(package)
        song.track = selected
        song.finishPlacement(SpatialPlacement.front.position(distance: 0.5), from: fresh)
        XCTAssertEqual(try Data(contentsOf: file), firstSave)

        let updated = try XCTUnwrap(song.placementOrigin)
        let right = SpatialPlacement.right.position(distance: 0.4)
        song.finishPlacement(right, from: updated)
        let saved = try NativeSongFile.open(package)
        XCTAssertEqual(saved.track(selected)?.spatialObject?.number, firstObject.number)
        XCTAssertEqual(saved.track(selected)?.spatialObject?.position, right)
        XCTAssertNil(saved.track(original.tracks[0].id)?.spatialObject)
    }
}
