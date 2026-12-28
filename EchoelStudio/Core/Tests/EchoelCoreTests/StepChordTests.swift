import EchoelCore
import XCTest

final class StepChordTests: XCTestCase {
    @MainActor private func fixture(_ notes: [Note], length: Tick = 480,
                                    instrument: InstrumentSettings = InstrumentSettings(),
                                    pitch: Int = 60, index: Int = 0, step: Tick = 240)
        -> (ProjectStore, ClipComposition.Target) {
        let clip = Clip(name: "Step", length: length, notes: notes)
        let track = Track(name: "Keys", kind: .instrument, clips: [clip], instrument: instrument)
        let store = ProjectStore(project: Project(tracks: [track]))
        let target = ClipComposition.Target(track: track.id, clip: clip.id, cell: .init(pitch: pitch, index: index),
                                            step: step, in: store)
        return (store, target)
    }

    @MainActor func testEveryQualityUsesThePlayedRootAndExistingChordVocabulary() async throws {
        let root = Note(pitch: 58, velocity: 69, start: 17, length: 60)
        let (store, target) = fixture([root], pitch: 58)
        let original = store.project
        for quality in ChordSuggest.Quality.allCases {
            let draft = try StepChord.preview(quality, target: target, in: store)
            XCTAssertEqual(draft.pitches, quality.intervals.map { root.pitch + $0 })
            XCTAssertEqual(draft.additions.map(\.pitch), Array(draft.pitches.dropFirst()))
            XCTAssertTrue(draft.additions.allSatisfy {
                $0.velocity == root.velocity && $0.start == root.start && $0.length == root.length
            })
        }
        XCTAssertEqual(store.project, original)
        XCTAssertFalse(store.canUndo)
    }

    @MainActor func testOpenAndDropTwoUseExistingVoicingRulesWithoutDoublingTheRoot() async throws {
        let root = Note(pitch: 60, start: 17, length: 60)
        let (store, target) = fixture([root])
        let spread = try StepChord.preview(.minorSeventh, voicing: .open, target: target, in: store)
        XCTAssertEqual(spread.pitches, [60, 67, 70, 75])
        let low = try StepChord.preview(.minorSeventh, voicing: .dropTwo, target: target, in: store)
        XCTAssertEqual(low.pitches, [55, 60, 63, 70])
        XCTAssertEqual(low.additions.map(\.pitch), [55, 63, 70])
        let (bass, bottom) = fixture([Note(pitch: 0, start: 0, length: 20)], pitch: 0)
        XCTAssertThrowsError(try StepChord.preview(.minor, voicing: .dropTwo, target: bottom, in: bass))
        XCTAssertFalse(bass.canUndo)
    }

    @MainActor func testRetriggersRespectOccupiedVoicesAndPitchBendsThenUndoTogether() async throws {
        let bends = [Note.PitchBend(offset: 0, value: 1234), Note.PitchBend(offset: 40, value: 2345)]
        let held = Note(pitch: 63, start: 0, length: 120)
        let root = Note(pitch: 60, velocity: 93, start: 12, length: 127, pitchBends: bends)
        let later = Note(pitch: 67, start: 52, length: 33)
        let retrigger = Note(pitch: 60, velocity: 72, start: 120, length: 180)
        let (store, target) = fixture([held, root, later, retrigger], length: 213)
        let before = store.project
        let draft = try StepChord.preview(.minorSeventh, target: target, in: store)
        XCTAssertEqual(draft.additions.count, 5)
        let first = draft.additions.filter { $0.start == 12 }
        XCTAssertEqual(first.map(\.pitch), [67, 70])
        XCTAssertEqual(first.map(\.length), [40, 108])
        XCTAssertEqual(first.first?.pitchBends, [bends[0]])
        XCTAssertEqual(first.last?.pitchBends, bends)
        let rest = draft.additions.filter { $0.start == 120 }
        XCTAssertEqual(rest.map(\.pitch), [63, 67, 70])
        XCTAssertTrue(rest.allSatisfy { $0.length == 93 && $0.velocity == 72 })
        try draft.edit.apply(to: store)
        let updated = store.project
        let clip = try XCTUnwrap(updated.clip(target.clip))
        XCTAssertEqual(Set(clip.notes.map(\.id)).count, 9)
        for note in [held, root, later, retrigger] { XCTAssertTrue(clip.notes.contains(note)) }
        XCTAssertThrowsError(try StepChord.preview(.minorSeventh, target: target, in: store))
        XCTAssertEqual(store.undoStack.count, 1)
        XCTAssertEqual(try ProjectCodec.decode(ProjectCodec.encode(updated)), updated)
        store.undo()
        XCTAssertEqual(store.project, before)
        store.redo()
        XCTAssertEqual(store.project, updated)
    }

    @MainActor func testDraftRejectsOtherWindowsReopenedDocumentsAndInterveningEdits() async throws {
        let (store, target) = fixture([Note(pitch: 60, start: 0, length: 120)])
        let before = store.project
        let draft = try StepChord.preview(.major, target: target, in: store)
        XCTAssertThrowsError(try draft.edit.apply(to: ProjectStore(project: before)))
        try store.perform(.setTempo(bpm: 137))
        XCTAssertThrowsError(try draft.edit.apply(to: store))
        store.open(before)
        XCTAssertThrowsError(try draft.edit.apply(to: store))
        XCTAssertThrowsError(try StepChord.preview(.major, target: target, in: store))
        XCTAssertFalse(store.canUndo)
        XCTAssertEqual(store.project, before)
    }

    @MainActor func testUnsupportedTargetsAndInvalidCellsNeverWriteAPartialChord() async throws {
        let roots = [Note(pitch: 60, start: 0, length: 120)]
        var slices = InstrumentSettings(device: .sampler)
        slices.slices = [SampleSlice(start: 0)]
        let dense = (0..<17).map { Note(pitch: 60, start: Tick($0), length: 1) }
        let cases = [
            fixture(roots, instrument: .init(device: .drums)), fixture(roots, instrument: slices),
            fixture(roots, step: 0), fixture(roots, index: .max), fixture([]), fixture(dense),
            fixture([Note(pitch: 121, start: 0, length: 120)], pitch: 121)
        ]
        for (store, target) in cases {
            XCTAssertThrowsError(try StepChord.preview(.major, target: target, in: store))
            XCTAssertFalse(store.canUndo)
        }
    }
}
