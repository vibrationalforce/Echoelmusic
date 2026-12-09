import EchoelCore
import XCTest

final class PhraseContinuationTests: XCTestCase {
    private let motif = [
        Note(pitch: 60, velocity: 62, start: 5, length: 10),
        Note(pitch: 62, velocity: 81, start: 25, length: 15),
        Note(pitch: 67, velocity: 99, start: 50, length: 20)
    ]

    private func song(notes: [Note], placementStart: Tick? = nil) -> (Project, Track, Clip) {
        let clip = Clip(name: "Motif", length: 90, notes: notes)
        let other = Clip(name: "Tail", length: 24)
        let placements = placementStart.map { [Placement(clip: other.id, start: $0)] } ?? []
        let track = Track(name: "Lead", kind: .instrument, clips: [clip, other], placements: placements)
        return (Project(tracks: [track]), track, clip)
    }

    @MainActor func testCyclicPhrasePreservesPickupRhythmAndDynamicsAfterLastPlacement() async throws {
        let (project, track, clip) = song(notes: motif.reversed(), placementStart: 140)
        let store = ProjectStore(project: project)
        let preview = try PhraseContinuation.preview(track: track.id, clip: clip.id, seed: 1, in: store)
        XCTAssertEqual(store.project, project)
        XCTAssertFalse(store.canUndo)
        XCTAssertTrue(preview.detail.contains("C4 at 1.1+169 ticks"))
        try preview.apply(to: store)
        let result = try XCTUnwrap(store.project.tracks.first)
        let added = try XCTUnwrap(result.clips.last)
        XCTAssertEqual(result.placements.last?.start, 164)
        XCTAssertEqual(result.placements.last?.clip, added.id)
        XCTAssertEqual(added.length, clip.length)
        XCTAssertEqual(added.notes.map(\.pitch), motif.map(\.pitch))
        XCTAssertEqual(added.notes.map(\.start), motif.map(\.start))
        XCTAssertEqual(added.notes.map(\.length), motif.map(\.length))
        XCTAssertEqual(added.notes.map(\.velocity), motif.map(\.velocity))
        XCTAssertTrue(Set(added.notes.map(\.id)).isDisjoint(with: motif.map(\.id)))
        XCTAssertEqual(store.undoStack.count, 1)
        XCTAssertThrowsError(try preview.apply(to: store))
        store.undo()
        XCTAssertEqual(store.project, project)
    }

    @MainActor func testBranchingPitchesVaryBySeedAndStayInsideTheLearnedTransitions() async throws {
        let pitches = [60, 62, 60, 67, 60, 64]
        let training = pitches.enumerated().map { Note(pitch: $0.element, start: Tick($0.offset * 10), length: 8) }
        let (project, track, clip) = song(notes: training)
        func render(_ seed: UInt64) throws -> [Int] {
            let store = ProjectStore(project: project)
            try PhraseContinuation.preview(track: track.id, clip: clip.id, seed: seed, in: store).apply(to: store)
            let result = try XCTUnwrap(store.project.tracks.first)
            XCTAssertEqual(result.placements.last?.start, 0)
            let output = try XCTUnwrap(result.clips.last).notes
            for (note, next) in zip(output, output.dropFirst()) {
                XCTAssertLessThanOrEqual(note.start + note.length, next.start)
                XCTAssertTrue(note.pitch == 60 ? [62, 67, 64].contains(next.pitch) : next.pitch == 60)
            }
            return output.map(\.pitch)
        }
        let first = try render(0)
        XCTAssertEqual(first, try render(0))
        var variants = Set<[Int]>()
        for seed in UInt64(0)..<16 { variants.insert(try render(seed)) }
        XCTAssertGreaterThan(variants.count, 1)
    }

    @MainActor func testInvalidSourcesAndPlacementOverflowHaveNoSideEffects() async throws {
        var overlapping = motif
        overlapping[1].start = 8
        var overflowing = motif
        overflowing[2].length = .max
        for (project, track, clip) in [song(notes: overlapping), song(notes: overflowing),
                                      song(notes: Array(motif.prefix(2))),
                                      song(notes: motif, placementStart: MusicalTime.maximumTick - 25)] {
            let store = ProjectStore(project: project)
            XCTAssertThrowsError(try PhraseContinuation.preview(track: track.id, clip: clip.id, seed: 1, in: store))
            XCTAssertEqual(store.project, project)
            XCTAssertFalse(store.canUndo)
        }
    }
}
