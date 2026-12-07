import Foundation
import XCTest
@testable import EchoelCore

final class MPEPointEditTests: XCTestCase {
    private func recording(_ rows: [(UInt8, UInt8, UInt8)]) throws -> Data {
        var take = MPEPerformance()
        for (i, row) in rows.enumerated() {
            take.receive(source: 26, frame: Int64(i * 240), status: row.0, row.1, row.2)
        }
        return try XCTUnwrap(take.file(from: 0, until: Int64(rows.count * 240), sampleRate: 48_000))
    }

    func testUnisonUsesMemberAndStrikeIdentityAndOnlyItsOwnDataBytesChange() throws {
        let original = try recording([(0x91,60,100), (0x92,60,100), (0xe1,0,64), (0xe2,1,65),
                                      (0xd1,60,0), (0xd2,65,0), (0xb1,74,55), (0xb2,74,70),
                                      (0x81,60,0), (0x82,60,0)])
        let edit = try MPEPointEdit(original)
        XCTAssertEqual(edit.voices.map(\.pitch), [60,60])
        XCTAssertEqual(edit.voices.map(\.channel), [2,3])
        XCTAssertNotEqual(edit.voices[0].id, edit.voices[1].id)
        for (kind, target) in [(MPEPointEdit.Dimension.bend, 12_287), (.pressure, 12), (.slide, 13)] {
            let voice = edit.voices[1], point = try XCTUnwrap(voice.points.first { $0.dimension == kind })
            let data = try edit.edited(voiceID: voice.id, pointID: point.id, value: target)
            let changes = Set(data.indices.filter { data[$0] != original[$0] })
            let locations = kind == .bend ? [point.id + 1, point.id + 2] : [point.id + (kind == .pressure ? 1 : 2)]
            XCTAssertEqual(changes, Set(locations))
            let read = try MPEPointEdit(data)
            XCTAssertEqual(read.voices[0].points.map(\.value), edit.voices[0].points.map(\.value))
            XCTAssertEqual(read.voices[1].points.first(where: { $0.dimension == kind })?.value, target)
            XCTAssertThrowsError(try edit.edited(voiceID: edit.voices[0].id, pointID: point.id, value: target))
        }
    }

    func testInheritedSetupMasterHeldPedalAndAmbiguousPointsStayProtected() throws {
        let data = try recording([(0xe1,0,65), (0x91,60,100), (0xd0,45,0), (0xd1,30,0),
                                  (0x81,60,0), (0x91,63,90), (0xb0,64,127), (0xb1,74,50),
                                  (0xb0,64,0), (0x91,63,80), (0xe1,0,67), (0x81,63,0), (0xe1,0,68),
                                  (0x81,63,0), (0x91,65,90), (0xd1,124,0), (0x81,65,0)])
        let edit = try MPEPointEdit(data)
        XCTAssertEqual(edit.voices.map(\.pitch), [65])
        XCTAssertEqual(edit.voices[0].points.map(\.value), [124])
        XCTAssertEqual(edit.protectedPointCount, 6)
    }

    @MainActor func testOwnVariationOneUndoReopenExportAndFailedSavesPreserveOriginal() throws {
        let file = try recording([(0x91,60,100),(0x92,60,105),(0xd1,63,0),(0xd2,96,0),
                                  (0x81,60,0),(0x82,60,0)])
        let edit = try MPEPointEdit(file), voice = try XCTUnwrap(edit.voices.last), point = try XCTUnwrap(voice.points.first)
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        let library = ProjectLibrary(directory: temp), package = library.newURL(for: "Recorded")
        let clip = Clip(name: "Take", length: 960, notes: [Note(pitch: 60, start: 0, length: 480)],
                        controls: [.init(kind: .pitchBend, start: 0, value: 8192)])
        let track = Track(name: "Keys", kind: .instrument, clips: [clip])
        let song = Project(name: "Session", tracks: [track])
        let store = ProjectStore(project: song)
        try library.write(song, to: package)
        try MPEPerformance.save(file, for: clip.id, in: package)
        let id = try edit.saveVariation(voiceID: voice.id, pointID: point.id, value: 55, track: track.id, source: clip, in: package, store: store)
        let variant = try XCTUnwrap(store.project.clip(id))
        XCTAssertNotEqual(variant.notes[0].id, clip.notes[0].id)
        XCTAssertNotEqual(variant.controls[0].id, clip.controls[0].id)
        XCTAssertTrue(try XCTUnwrap(store.project.track(track.id)).placements.isEmpty)
        let expected = try edit.edited(voiceID: voice.id, pointID: point.id, value: 55)
        let link = try XCTUnwrap(MPEPerformance.url(for: id, in: package))
        XCTAssertEqual(try Data(contentsOf: link), expected)
        store.undo()
        XCTAssertEqual(store.project, song)
        XCTAssertFalse(store.canUndo)
        XCTAssertEqual(MPEPerformance.savedClips(in: store.project, package: package), [clip.id])
        store.redo()
        try library.write(store.project, to: package)
        let reopened = try library.read(package)
        let shared = library.newURL(for: "Shared")
        _ = try ProjectLibrary.shareableCopy(of: reopened, mediaIn: package, at: shared)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(MPEPerformance.url(for: id, in: shared))), expected)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(MPEPerformance.url(for: clip.id, in: shared))), file)
        let occupied = ClipID()
        try MPEPerformance.save(file, for: occupied, in: package)
        XCTAssertThrowsError(try edit.saveVariation(voiceID: voice.id, pointID: point.id, value: 56, track: track.id,
                                                     source: clip, in: package, store: store, id: occupied))
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(MPEPerformance.url(for: occupied, in: package))), file)
        try MPEPerformance.save(expected, for: clip.id, in: package)
        XCTAssertThrowsError(try edit.saveVariation(voiceID: voice.id, pointID: point.id, value: 56, track: track.id,
                                                     source: clip, in: package, store: store))
        XCTAssertEqual(store.project, reopened)
    }
}
