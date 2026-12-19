import Foundation
import XCTest
@testable import EchoelCore

final class BossaNovaSessionTests: XCTestCase {
    func testSessionAndArrangementShareAllSixteenEditableClips() throws {
        let song = try BossaNovaSession.project()
        XCTAssertEqual(song.name, "Bossa Nova")
        XCTAssertEqual(song.tempo, 120)
        XCTAssertEqual(song.timeSignature, TimeSignature(2, 4))
        XCTAssertEqual(song.context.root, 5)
        XCTAssertEqual(song.context.scale, .major)
        XCTAssertEqual(song.master.volumeDB, StarterProject.masterVolumeDB)
        XCTAssertEqual(song.tracks.map(\.name), ["Keys", "Nylon", "Bass", "Drums"])
        XCTAssertTrue(song.media.isEmpty)
        XCTAssertEqual(song.scenes.count, 4)
        XCTAssertEqual(song.markers.map(\.name), song.scenes.map(\.name))
        XCTAssertEqual(Arranging.songBars(of: song), 32)
        XCTAssertTrue(song.arrangementHasSound)
        let length = 8 * MusicalTime.ticksPerBar(song.timeSignature)
        for track in song.tracks {
            XCTAssertNil(track.instrument.plugin)
            XCTAssertEqual(track.clips.count, 4)
            XCTAssertEqual(track.slots.count, 4)
            XCTAssertEqual(track.placements.count, 4)
            for (index, scene) in song.scenes.enumerated() {
                let start = Tick(index) * length
                let slot = try XCTUnwrap(track.slots.first { $0.scene == scene.id })
                let clip = try XCTUnwrap(track.clips.first { $0.id == slot.clip })
                XCTAssertEqual(track.placements.first { $0.start == start }?.clip, slot.clip)
                XCTAssertEqual(song.markers.first { $0.tick == start }?.name, scene.name)
                XCTAssertEqual(clip.length, length)
                XCTAssertFalse(clip.notes.isEmpty)
                XCTAssertTrue(clip.notes.allSatisfy { $0.start >= 0 && $0.length > 0 && $0.start + $0.length <= length })
            }
        }
        XCTAssertEqual(try ProjectCodec.decode(ProjectCodec.encode(song)), song)
    }

    func testTheTwoBarRimPhraseUsesTheKitAndNoSilentShaker() throws {
        let song = try BossaNovaSession.project()
        let drums = try XCTUnwrap(song.tracks.first { $0.instrument.device == .drums })
        XCTAssertEqual(drums.instrument.values["drums.sideStick"], 1)
        let clip = try XCTUnwrap(drums.clips.first)
        let step = MusicalTime.ticksPerQuarter / 4
        let phrase = clip.notes.filter { $0.start < step * 16 }
        let rim = phrase.filter { $0.pitch == 37 }.map { $0.start / step }
        XCTAssertEqual(rim, [0, 3, 6, 10, 13])
        XCTAssertTrue(drums.clips.flatMap(\.notes).allSatisfy { [36, 37, 42].contains($0.pitch) })
    }

    func testASecondBossaCannotReplaceTheFirstSavedSong() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = ProjectLibrary(directory: directory)
        let first = try BossaNovaSession.project()
        let firstURL = library.newURL(for: first.name)
        try library.write(first, to: firstURL)
        let second = try BossaNovaSession.project()
        let secondURL = library.newURL(for: second.name)
        XCTAssertNotEqual(firstURL, secondURL)
        try library.write(second, to: secondURL)
        XCTAssertEqual(try library.list().count, 2)
        XCTAssertEqual(try library.read(firstURL), first)
        XCTAssertEqual(try library.read(secondURL), second)
    }

    func testRepeatedStartsHaveIndependentIdentitiesAndBlankStartersStayBlank() throws {
        let first = try BossaNovaSession.project()
        let second = try BossaNovaSession.project()
        XCTAssertTrue(Set(first.tracks.map(\.id)).isDisjoint(with: second.tracks.map(\.id)))
        XCTAssertTrue(Set(first.scenes.map(\.id)).isDisjoint(with: second.scenes.map(\.id)))
        let clips = first.tracks.flatMap(\.clips)
        let next = second.tracks.flatMap(\.clips)
        XCTAssertTrue(Set(clips.map(\.id)).isDisjoint(with: next.map(\.id)))
        XCTAssertTrue(Set(clips.flatMap(\.notes).map(\.id)).isDisjoint(with: next.flatMap(\.notes).map(\.id)))
        for starter in StarterProject.allCases {
            XCTAssertFalse(try starter.project().arrangementHasSound)
        }
    }
}
