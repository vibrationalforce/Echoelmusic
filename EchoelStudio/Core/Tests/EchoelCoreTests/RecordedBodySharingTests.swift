import Foundation
import XCTest
@testable import EchoelCore

final class RecordedBodySharingTests: XCTestCase {
    private func take(_ source: ModulationSource, enabled: Bool = true) -> BodyTake {
        BodyTake(source: source, enabled: enabled, runs: [.init(points: [
            .init(tick: 0, value: 0.25), .init(tick: 960, value: 0.75)
        ])])
    }

    private func songWithUnknownTake() throws -> Project {
        var song = Project(name: "Recorded gesture")
        let track = TrackID()
        let clip = ClipID()
        try Command.addTrack(id: track, name: "Keys", kind: .instrument, index: nil).apply(to: &song)
        try Command.createClip(track: track, id: clip, name: "Phrase", length: 3840).apply(to: &song)
        try Command.addNotes(clip, [Note(pitch: 60, start: 0, length: 960)]).apply(to: &song)
        try Command.placeClip(track: track, id: PlacementID(), clip: clip, start: 0).apply(to: &song)
        song.bodyTakes = [take(.heartRate), take(.motionTiltX), take(.motionEnergy, enabled: false)]
        let bytes = try ProjectCodec.encode(song)
        var object = try XCTUnwrap(try JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        var takes = try XCTUnwrap(object["bodyTakes"] as? [[String: Any]])
        var unknown = try XCTUnwrap(takes.first)
        unknown["source"] = "body.futureUnreviewed"
        takes.append(unknown)
        object["bodyTakes"] = takes
        return try ProjectCodec.decode(JSONSerialization.data(withJSONObject: object))
    }

    func testEveryReviewedSourceAndDefaultDeny() {
        let allowed: Set<ModulationSource> = [.motionTiltX, .motionTiltY, .motionRotation, .motionEnergy]
        for source in ModulationSource.allCases {
            XCTAssertFalse(RecordedBodySharing.omit.retains(source))
            XCTAssertEqual(RecordedBodySharing.includePhoneMotion.retains(source), allowed.contains(source))
        }
    }

    func testValueCopyDropsKnownAndFutureTakesWithoutChangingSong() throws {
        let original = try songWithUnknownTake()
        let before = try ProjectCodec.encode(original)
        XCTAssertTrue(original.hasRecordedBodyData)
        XCTAssertTrue(original.hasRecordedPhoneMotion)
        XCTAssertEqual(original.keptBodyTakeCount, 1)
        let copy = original.copyForSharing()
        XCTAssertFalse(copy.hasRecordedBodyData)
        XCTAssertEqual(copy.tracks, original.tracks)
        XCTAssertEqual(copy.modRoutes, original.modRoutes)
        XCTAssertEqual(copy.automation, original.automation)
        XCTAssertEqual(copy.context, original.context)
        XCTAssertEqual(copy.tempo, original.tempo)
        XCTAssertEqual(try ProjectCodec.encode(original), before)
        XCTAssertEqual(try ProjectCodec.decode(ProjectCodec.encode(copy)), copy)
    }

    func testExplicitMotionKeepsBothEnabledAndDisabledReviewedMotionOnly() throws {
        let original = try songWithUnknownTake()
        let copy = original.copyForSharing(recordedBodyData: .includePhoneMotion)
        XCTAssertEqual(copy.bodyTakes, original.bodyTakes.filter { [.motionTiltX, .motionEnergy].contains($0.source) })
        XCTAssertFalse(try XCTUnwrap(copy.bodyTakes.first { $0.source == .motionEnergy }).enabled)
        XCTAssertEqual(copy.keptBodyTakeCount, 0)
        XCTAssertEqual(try ProjectCodec.decode(ProjectCodec.encode(copy)), copy)
    }

    func testSharePackageAndRepeatShareCannotLeakPreviousMotion() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let library = ProjectLibrary(directory: root)
        let source = root.appendingPathComponent("Original.echoel")
        let target = root.appendingPathComponent("Shared.echoel")
        let original = try songWithUnknownTake()
        try library.write(original, to: source)
        _ = try ProjectLibrary.shareableCopy(of: original, mediaIn: source, at: target, recordedBodyData: .includePhoneMotion)
        let full = try library.read(target)
        XCTAssertTrue(full.hasRecordedPhoneMotion)
        XCTAssertEqual(full.keptBodyTakeCount, 0)
        _ = try ProjectLibrary.shareableCopy(of: original, mediaIn: source, at: target)
        let copy = try library.read(target)
        XCTAssertFalse(copy.hasRecordedBodyData)
        let raw = try Data(contentsOf: target.appendingPathComponent(ProjectLibrary.documentName))
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: raw) as? [String: Any])
        XCTAssertNil(object["bodyTakes"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: target.appendingPathComponent(ProjectLibrary.previousDocumentName).path))
        XCTAssertEqual(try library.read(source), original)
    }
}
