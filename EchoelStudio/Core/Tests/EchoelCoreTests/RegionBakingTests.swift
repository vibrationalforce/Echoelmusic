import Foundation
import XCTest
@testable import EchoelCore

/// W3: a region baked with pitch correction or a granular texture plays a new file, keeps its
/// original and its settings, reverts to the same stretch, and all of it is one undo step.
final class RegionBakingTests: XCTestCase {
    private let original = MediaFile(name: "Voice", path: "Media/voice.wav", frameCount: 96_000, sampleRate: 48_000)

    private func song() throws -> (Project, TrackID, RegionID) {
        var p = Project(tempo: 120)
        let audio = TrackID(), region = RegionID()
        try Command.addTrack(id: audio, name: "Voice", kind: .audio, index: nil).apply(to: &p)
        try Command.addMedia(original).apply(to: &p)
        try Command.placeAudio(track: audio, id: region, media: original.id, start: 960).apply(to: &p)
        // The region plays frames 12 000 … 60 000 of its file.
        try Command.trimRegion(track: audio, region, offset: 12_000, length: 48_000).apply(to: &p)
        return (p, audio, region)
    }

    private func baked(frames: Int = 48_000) -> MediaFile {
        MediaFile(name: "Voice (tuned)", path: "Media/\(UUID()).wav", frameCount: frames, sampleRate: 48_000)
    }

    private let tuning = RegionBaking.PitchCorrection(strength: 0.8, retune: 0.02)

    func testABakePointsTheRegionAtItsFileAndRevertRestoresTheOriginal() throws {
        var (p, audio, region) = try song()
        let plain = try XCTUnwrap(p.track(audio)?.regions.first)
        let file = baked()
        let bake = RegionBaking(source: original.id, sourceOffset: 12_000, pitchCorrection: tuning)
        try Command.bakeRegion(track: audio, region, media: file, bake: bake).apply(to: &p)
        let after = try XCTUnwrap(p.track(audio)?.regions.first)
        XCTAssertEqual(after.media, file.id)
        XCTAssertEqual(after.offset, 0)
        XCTAssertEqual(after.length, 48_000)
        XCTAssertEqual(after.start, 960)
        XCTAssertEqual(after.bake, bake)
        XCTAssertNotNil(p.mediaFile(original.id), "the original stays in the song")
        XCTAssertNotNil(p.mediaFile(file.id))
        try p.validate()

        try Command.revertRegionBake(track: audio, region).apply(to: &p)
        XCTAssertEqual(p.track(audio)?.regions.first, plain, "Revert gives back the region as it was")
        XCTAssertThrowsError(try Command.revertRegionBake(track: audio, region).apply(to: &p), "nothing left to revert")
    }

    func testABakedRegionIsBakedAgainFromItsOriginalAndATrimRevertsToTheSameStretch() throws {
        var (p, audio, region) = try song()
        try Command.bakeRegion(track: audio, region, media: baked(),
                               bake: RegionBaking(source: original.id, sourceOffset: 12_000, pitchCorrection: tuning)).apply(to: &p)
        // A trim inside the baked file: 6 000 frames in, 20 000 long.
        try Command.trimRegion(track: audio, region, offset: 6_000, length: 20_000).apply(to: &p)
        XCTAssertEqual(p.track(audio)?.regions.first?.original.offset, 18_000)
        // Baked again, with a texture, from the original — never from the first bake's file.
        let second = baked(frames: 20_000)
        let texture = RegionBaking.GrainTexture(size: 0.05, density: 0.7, scatter: 0.1, pitch: 7, seed: 99)
        XCTAssertThrowsError(try Command.bakeRegion(track: audio, region, media: second,
                                                    bake: RegionBaking(source: try XCTUnwrap(p.track(audio)?.regions.first?.media),
                                                                       sourceOffset: 0, texture: texture)).apply(to: &p))
        try Command.bakeRegion(track: audio, region, media: second,
                               bake: RegionBaking(source: original.id, sourceOffset: 18_000, pitchCorrection: tuning,
                                                  texture: texture)).apply(to: &p)
        XCTAssertEqual(p.track(audio)?.regions.first?.offset, 0)
        try Command.revertRegionBake(track: audio, region).apply(to: &p)
        let reverted = try XCTUnwrap(p.track(audio)?.regions.first)
        XCTAssertEqual(reverted.media, original.id)
        XCTAssertEqual(reverted.offset, 18_000)
        XCTAssertEqual(reverted.length, 20_000)
        XCTAssertNil(reverted.bake)
    }

    func testASplitBakedRegionRevertsEachHalfToItsOwnStretch() throws {
        var (p, audio, region) = try song()
        try Command.bakeRegion(track: audio, region, media: baked(),
                               bake: RegionBaking(source: original.id, sourceOffset: 12_000, pitchCorrection: tuning)).apply(to: &p)
        let tail = RegionID()
        // 120 BPM: one beat is 24 000 frames; cut one beat in.
        try Command.splitRegion(track: audio, region, at: 960 + 960, newID: tail).apply(to: &p)
        try Command.revertRegionBake(track: audio, tail).apply(to: &p)
        let back = try XCTUnwrap(p.track(audio)?.regions.first { $0.id == tail })
        XCTAssertEqual(back.media, original.id)
        XCTAssertEqual(back.offset, 36_000)
        XCTAssertEqual(back.length, 24_000)
    }

    func testMovingANoteAcrossASplitSurvivesSaveReopenAndUndo() async throws {
        let (project, track, region) = try song()
        let file = baked()
        let edit = RegionBaking.NoteMove(start: 32_000, length: 8_000, cents: 175)
        let bake = RegionBaking(source: original.id, sourceOffset: 12_000, pitchCorrection: .init(strength: 0, notes: [edit]))
        try await MainActor.run {
            let store = ProjectStore(project: project)
            try store.perform(.bakeRegion(track: track, region, media: file, bake: bake))
            let saved = try ProjectCodec.decode(ProjectCodec.encode(store.project))
            XCTAssertEqual(saved.track(track)?.regions.first?.bake?.pitchCorrection?.notes, [edit])
            let tail = RegionID()
            try store.perform(.splitRegion(track: track, region, at: 1_920, newID: tail))
            let split = try ProjectCodec.decode(ProjectCodec.encode(store.project))
            let regions = try XCTUnwrap(split.track(track)?.regions)
            let visible = regions.flatMap { region in
                let start = region.original.offset
                return (region.bake?.pitchCorrection?.notes ?? []).compactMap { $0.intersection(with: start..<(start + region.length)) }
            }
            XCTAssertEqual(visible, [.init(start: 32_000, length: 4_000, cents: 175), .init(start: 36_000, length: 4_000, cents: 175)])
            XCTAssertNil(edit.intersection(with: 0..<12_000))
            store.undo()
            XCTAssertEqual(store.project, saved)
            store.undo()
            XCTAssertEqual(store.project, project)
        }
    }

    func testABakeAndItsRevertAreOneUndoStepEach() async throws {
        let (p, audio, region) = try song()
        let file = baked()
        let bake = RegionBaking(source: original.id, sourceOffset: 12_000, pitchCorrection: tuning)
        let source = original.id
        try await MainActor.run {
            let store = ProjectStore(project: p)
            try store.perform(.bakeRegion(track: audio, region, media: file, bake: bake))
            try store.perform(.revertRegionBake(track: audio, region))
            XCTAssertEqual(store.project.track(audio)?.regions.first?.media, source)
            store.undo()
            XCTAssertEqual(store.project.track(audio)?.regions.first?.media, file.id)
            store.undo()
            XCTAssertEqual(store.project, p, "one undo takes the whole bake back, the file's record with it")
        }
    }

    func testABakeOutsideItsRangesOrItsOriginalIsRefusedAndChangesNothing() throws {
        var (p, audio, region) = try song()
        let before = p
        let refused: [(MediaFile, RegionBaking)] = [
            (baked(), RegionBaking(source: original.id, sourceOffset: 12_000)),
            (baked(), RegionBaking(source: original.id, sourceOffset: 12_000, pitchCorrection: .init(strength: .nan))),
            (baked(), RegionBaking(source: original.id, sourceOffset: 12_000, pitchCorrection: .init(strength: 1.5))),
            (baked(), RegionBaking(source: original.id, sourceOffset: 12_000, pitchCorrection: .init(retune: -1))),
            (baked(), RegionBaking(source: original.id, sourceOffset: 12_000, texture: .init(size: 2))),
            (baked(), RegionBaking(source: original.id, sourceOffset: 12_000, texture: .init(pitch: .infinity))),
            (baked(), RegionBaking(source: original.id, sourceOffset: 12_000, texture: .init(seed: -1))),
            (baked(), RegionBaking(source: MediaID(), sourceOffset: 12_000, pitchCorrection: tuning)),
            (baked(), RegionBaking(source: original.id, sourceOffset: -1, pitchCorrection: tuning)),
            (baked(), RegionBaking(source: original.id, sourceOffset: 20_000, pitchCorrection: tuning)),
            (baked(frames: 40_000), RegionBaking(source: original.id, sourceOffset: 12_000, pitchCorrection: tuning)),
            (MediaFile(name: "x", path: "Media/x.wav", frameCount: 48_000, sampleRate: 44_100),
             RegionBaking(source: original.id, sourceOffset: 12_000, pitchCorrection: tuning)),
            (MediaFile(name: "x", path: "/etc/x.wav", frameCount: 48_000, sampleRate: 48_000),
             RegionBaking(source: original.id, sourceOffset: 12_000, pitchCorrection: tuning)),
            (original, RegionBaking(source: original.id, sourceOffset: 12_000, pitchCorrection: tuning)),
        ]
        for (file, bake) in refused {
            XCTAssertThrowsError(try Command.bakeRegion(track: audio, region, media: file, bake: bake).apply(to: &p), "\(bake)")
        }
        XCTAssertThrowsError(try Command.bakeRegion(track: audio, RegionID(), media: baked(),
                                                    bake: RegionBaking(source: original.id, sourceOffset: 12_000,
                                                                       pitchCorrection: tuning)).apply(to: &p))
        XCTAssertEqual(p, before)
    }

    private func moving(_ notes: [RegionBaking.NoteMove], strength: Double = 0) -> RegionBaking {
        RegionBaking(source: original.id, sourceOffset: 12_000, pitchCorrection: .init(strength: strength, notes: notes))
    }

    /// The pitch editor's bake: notes moved by hand are part of the pitch correction, so at
    /// strength 0 they alone are the edit. They are frames of the original, so a bake made again
    /// from it and a revert keep them meaningful; they are saved and read back, and each one
    /// outside its range, out of order, overlapping or past the original's end is refused, by the
    /// command and in a song file.
    func testMovedNotesArePartOfThePitchCorrectionAndOnlyNotesInTheirRangesAreKept() throws {
        var (p, audio, region) = try song()
        let fresh = p
        let notes = [RegionBaking.NoteMove(start: 12_000, length: 9_000, cents: 200),
                     RegionBaking.NoteMove(start: 21_000, length: 30_000, cents: -1_200)]
        let bake = moving(notes)
        XCTAssertTrue(bake.isValid)
        try Command.bakeRegion(track: audio, region, media: baked(), bake: bake).apply(to: &p)
        XCTAssertEqual(p.track(audio)?.regions.first?.bake?.pitchCorrection?.notes, notes)
        XCTAssertEqual(try ProjectCodec.decode(ProjectCodec.encode(p)), p)

        let refused: [[RegionBaking.NoteMove]] = [
            [.init(start: 12_000, length: 9_000, cents: 0)],
            [.init(start: 12_000, length: 9_000, cents: .nan)],
            [.init(start: 12_000, length: 9_000, cents: 1_200.5)],
            [.init(start: 12_000, length: 9_000, cents: -1_201)],
            [.init(start: 12_000, length: 0, cents: 100)],
            [.init(start: -1, length: 9_000, cents: 100)],
            [.init(start: .max, length: 1, cents: 100)],
            [.init(start: 30_000, length: 1_000, cents: 100), .init(start: 12_000, length: 1_000, cents: 100)],
            [.init(start: 12_000, length: 2_000, cents: 100), .init(start: 13_999, length: 1_000, cents: 100)],
            [.init(start: 90_000, length: 6_001, cents: 100)],
            // One note more than the most a bake keeps, each rising and apart: only the count fails.
            (0...RegionBaking.NoteMove.maximum).map { .init(start: 12_000 + $0, length: 1, cents: 100) },
        ]
        for moved in refused {
            for strength in [0.0, 1] {
                var q = fresh
                XCTAssertThrowsError(try Command.bakeRegion(track: audio, region, media: baked(),
                                                            bake: moving(moved, strength: strength)).apply(to: &q),
                                     "\(moved.prefix(2)) at strength \(strength)")
                XCTAssertEqual(q, fresh)
            }
        }
        let edge = [RegionBaking.NoteMove(start: 12_000, length: 2_000, cents: 100),
                    RegionBaking.NoteMove(start: 14_000, length: 82_000, cents: -1_200)]
        var q = fresh
        try Command.bakeRegion(track: audio, region, media: baked(), bake: moving(edge)).apply(to: &q)
        XCTAssertEqual(q.track(audio)?.regions.first?.bake?.pitchCorrection?.notes, edge,
                       "notes touching end to start, the last to the file's end")
        XCTAssertTrue(moving([], strength: 0.8).isValid, "an empty list is no notes")
        let most = (0..<RegionBaking.NoteMove.maximum).map { RegionBaking.NoteMove(start: 12_000 + $0, length: 1, cents: 100) }
        XCTAssertTrue(moving(most).isValid, "the most a bake keeps")

        // A song file that holds a broken note refuses to open, as any value out of range, and so
        // does one whose last note ends past its original.
        let text = String(decoding: try ProjectCodec.encode(p), as: UTF8.self)
        for (needle, wrong) in [("\"cents\" : -1200", "\"cents\" : -2400"), ("\"length\" : 30000", "\"length\" : 75001")] {
            let broken = text.replacingOccurrences(of: needle, with: wrong)
            XCTAssertNotEqual(broken, text, "the replacement must land: \(needle)")
            XCTAssertThrowsError(try ProjectCodec.decode(Data(broken.utf8)), wrong)
        }
    }

    /// The pitch editor's list becomes notes a bake keeps: unmoved ones left out, the rest in order,
    /// shortened where they overlap or pass the original's end, cents held to an octave.
    func testTheEditorsListBecomesNotesABakeKeeps() throws {
        let list = [RegionBaking.NoteMove(start: 30_000, length: 10_000, cents: 300),
                    RegionBaking.NoteMove(start: 10_000, length: 5_000, cents: 0),
                    RegionBaking.NoteMove(start: 12_000, length: 20_000, cents: -150),
                    RegionBaking.NoteMove(start: 50_000, length: 4_000, cents: .nan),
                    RegionBaking.NoteMove(start: 35_000, length: 2_000, cents: 100),
                    RegionBaking.NoteMove(start: 90_000, length: 9_000, cents: 5_000),
                    RegionBaking.NoteMove(start: -400, length: 900, cents: 50),
                    RegionBaking.NoteMove(start: 95_000, length: .max, cents: 20)]
        let notes = try XCTUnwrap(RegionBaking.NoteMove.fitted(list, within: 96_000))
        XCTAssertEqual(notes, [.init(start: 0, length: 500, cents: 50),
                               .init(start: 12_000, length: 20_000, cents: -150),
                               .init(start: 32_000, length: 8_000, cents: 300),
                               .init(start: 90_000, length: 6_000, cents: 1_200)])
        XCTAssertTrue(RegionBaking.NoteMove.fit(notes))
        XCTAssertTrue(RegionBaking.PitchCorrection(notes: notes).notesEnd(within: 96_000))
        XCTAssertNil(RegionBaking.NoteMove.fitted([.init(start: 0, length: 9, cents: 0)], within: 96_000), "nothing moves")
        XCTAssertNil(RegionBaking.NoteMove.fitted([.init(start: 96_000, length: 9, cents: 100)], within: 96_000))
        let many = (0..<(RegionBaking.NoteMove.maximum + 5)).map { RegionBaking.NoteMove(start: $0, length: 1, cents: 100) }
        XCTAssertEqual(RegionBaking.NoteMove.fitted(many, within: 96_000)?.count, RegionBaking.NoteMove.maximum)
    }

    /// The stored form of a moved note, as a song file writes it: inside the pitch correction, so
    /// an earlier build, which knows only its strength and retune, still reads a valid correction
    /// and opens the song.
    func testAMovedNoteIsReadFromItsStoredNames() throws {
        let stored = Data("""
        { "source": "3ED10000-0000-4000-8000-000000000006", "sourceOffset": 0, "pitchCorrection": {
          "strength": 0, "retune": 0.04, "notes": [ { "start": 4800, "length": 24000, "cents": -300 } ] } }
        """.utf8)
        let bake = try JSONDecoder().decode(RegionBaking.self, from: stored)
        XCTAssertEqual(bake.pitchCorrection, .init(strength: 0, retune: 0.04,
                                                   notes: [RegionBaking.NoteMove(start: 4_800, length: 24_000, cents: -300)]))
        XCTAssertTrue(bake.isValid)
        let plain = try JSONDecoder().decode(RegionBaking.self, from: Data("""
        { "source": "3ED10000-0000-4000-8000-000000000006", "sourceOffset": 0, "pitchCorrection": {
          "strength": 0.8, "retune": 0.02 } }
        """.utf8))
        XCTAssertNil(plain.pitchCorrection?.notes, "a bake from before the pitch editor moves nothing")
        let written = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(plain)) as? [String: Any])
        let correction = try XCTUnwrap(written["pitchCorrection"] as? [String: Any])
        XCTAssertEqual(Set(correction.keys), ["strength", "retune"], "and is written back without the key")
    }

    func testRemovingTheOriginalKeepsTheBakedRegionWithoutAWayBack() throws {
        var (p, audio, region) = try song()
        let file = baked()
        try Command.bakeRegion(track: audio, region, media: file,
                               bake: RegionBaking(source: original.id, sourceOffset: 12_000, pitchCorrection: tuning)).apply(to: &p)
        try Command.removeMedia(original.id).apply(to: &p)
        let kept = try XCTUnwrap(p.track(audio)?.regions.first)
        XCTAssertEqual(kept.media, file.id)
        XCTAssertNil(kept.bake)
        try p.validate()
    }

    func testABakedRegionSurvivesTheCodecAndABrokenBakeRefusesTheSong() throws {
        var (p, audio, region) = try song()
        let bake = RegionBaking(source: original.id, sourceOffset: 12_000, pitchCorrection: tuning,
                                texture: .init(size: 0.1, density: 0.3, scatter: 0.2, pitch: -12, seed: 4_294_967_295))
        try Command.bakeRegion(track: audio, region, media: baked(), bake: bake).apply(to: &p)
        let data = try ProjectCodec.encode(p)
        XCTAssertEqual(try ProjectCodec.decode(data), p)
        let text = String(decoding: data, as: UTF8.self)
        let broken = text.replacingOccurrences(of: "\"sourceOffset\" : 12000", with: "\"sourceOffset\" : 90000")
        XCTAssertNotEqual(broken, text, "the replacement must land")
        XCTAssertThrowsError(try ProjectCodec.decode(Data(broken.utf8)), "a bake whose original cannot hold the region")
    }

    func testTheCommandsAreInTheCatalog() {
        let names = Set(CommandCatalog.all.map(\.name))
        XCTAssertTrue(names.isSuperset(of: ["audio.bake", "audio.revertBake"]))
    }
}
