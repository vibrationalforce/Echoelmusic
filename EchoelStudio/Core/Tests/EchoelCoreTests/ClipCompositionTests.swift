import EchoelCore
import XCTest

final class ClipCompositionTests: XCTestCase {
    @MainActor func testStyleChordUsesSongRootInExistingSecondClipAndUndoesAtomically() async throws {
        let second = Clip(name: "Verse", length: 1100, notes: [Note(pitch: 62, start: 0, length: 120)])
        let first = Clip(name: "Intro", length: 250)
        let track = Track(name: "Keys", kind: .instrument, clips: [first, second])
        let store = ProjectStore(project: Project(tracks: [track], context: MusicalContext(root: 2)))
        let original = store.project
        let style = try XCTUnwrap(StyleLibrary.standard.guide("house"))
        let target = ClipComposition.Target(track: track.id, clip: second.id, in: store)
        let proposed = try ClipComposition.preview(.nextChord(variation: 0), style: style, target: target, in: store)
        XCTAssertEqual(store.project, original)
        XCTAssertEqual(proposed.notes.count, 3)
        XCTAssertTrue(proposed.notes.allSatisfy { MusicalContext(root: 2, scale: .minor).contains($0.pitch)
            && $0.start == 120 && $0.length == 980 })
        try proposed.edit.apply(to: store)
        XCTAssertEqual(store.project.clip(first.id), first)
        XCTAssertEqual(store.project.clip(second.id)?.notes.count, 4)
        XCTAssertEqual(store.project.context, original.context)
        XCTAssertEqual(store.undoStack.count, 1)
        XCTAssertThrowsError(try proposed.edit.apply(to: store))
        XCTAssertThrowsError(try ClipComposition.preview(.nextChord(variation: 0), style: style, target: target, in: store))
        store.undo()
        XCTAssertEqual(store.project, original)
    }

    @MainActor func testPitchVariationUsesOnlyRollSelectionAndPreservesNoteExpression() async throws {
        let note = Note(pitch: 63, velocity: 87, start: 71, length: 490, pitchBends: [.init(offset: 100, value: 123456)])
        let untouched = Note(pitch: 99, start: 644, length: 30)
        let clip = Clip(name: "Lead", length: 1300, notes: [note, untouched])
        let track = Track(name: "Lead", kind: .instrument, clips: [clip])
        let store = ProjectStore(project: Project(tracks: [track], context: MusicalContext(root: 5, scale: .major)))
        let target = ClipComposition.Target(track: track.id, clip: clip.id, selection: [note.id], in: store)
        let preview = try ClipComposition.preview(.pitches(seed: 4), style: nil, target: target, in: store)
        let changed = try XCTUnwrap(preview.notes.first)
        XCTAssertEqual(preview.notes.count, 1)
        XCTAssertNotEqual(note.pitch, changed.pitch)
        var expected = note
        expected.pitch = changed.pitch
        XCTAssertEqual(changed, expected)
        XCTAssertTrue(store.project.context.contains(changed.pitch))
        try preview.edit.apply(to: store)
        XCTAssertTrue(store.project.clip(clip.id)?.notes.contains(untouched) == true)
        store.undo()
        XCTAssertEqual(store.project.clip(clip.id), clip)
        try store.perform(.removeNotes(clip.id, [note.id]))
        XCTAssertThrowsError(try ClipComposition.preview(.pitches(seed: 5), style: nil, target: target, in: store))
    }

    @MainActor func testBassReadsInvertedTriadsAtSelectedOnsetsAndSkipsDyadsAndDoubles() async throws {
        let triad = [64, 67, 72].map { Note(pitch: $0, velocity: $0, start: 15, length: 300) }
        let dyad = [65, 69].map { Note(pitch: $0, start: 198, length: 50) }
        let later = [62, 65, 69].map { Note(pitch: $0, start: 400, length: 90) }
        let clip = Clip(name: "Chords", length: 1500, notes: triad + dyad + later)
        let track = Track(name: "Keys", kind: .instrument, clips: [clip])
        let store = ProjectStore(project: Project(tracks: [track], context: MusicalContext(scale: .major)))
        let chosen = try XCTUnwrap(triad.first)
        let target = ClipComposition.Target(track: track.id, clip: clip.id, selection: [chosen.id], in: store)
        let bass = try ClipComposition.preview(.chordBass, style: nil, target: target, in: store)
        XCTAssertEqual(bass.notes.count, 1)
        let note = try XCTUnwrap(bass.notes.first)
        XCTAssertEqual(note.pitch, 36)
        XCTAssertEqual(note.start, 15)
        XCTAssertEqual(note.length, 183)
        XCTAssertEqual(note.velocity, 72)
        try bass.edit.apply(to: store)
        XCTAssertThrowsError(try ClipComposition.preview(.chordBass, style: nil, target: target, in: store))
        let all = ClipComposition.Target(track: track.id, clip: clip.id, in: store)
        let remaining = try ClipComposition.preview(.chordBass, style: nil, target: all, in: store)
        XCTAssertEqual(remaining.notes.map(\.pitch), [38])
        XCTAssertEqual(remaining.notes.map(\.start), [400])
        store.undo()
        XCTAssertEqual(store.project.clip(clip.id), clip)
    }

    @MainActor func testStyleLaneUsesSelectedStepPitchAndOffsetPreservesOccupiedHitsAndTruncatesAtClipEnd() async throws {
        let offGrid = Note(pitch: 70, velocity: 77, start: 1150, length: 200)
        let elsewhere = Note(pitch: 36, start: 0, length: 600)
        let clip = Clip(name: "Rhythm", length: 2200, notes: [offGrid, elsewhere])
        let track = Track(name: "Beat", kind: .instrument, clips: [clip])
        let store = ProjectStore(project: Project(tracks: [track]))
        let target = ClipComposition.Target(track: track.id, clip: clip.id, cell: .init(pitch: 70, index: 1),
                                            step: 240, in: store)
        let style = try XCTUnwrap(StyleLibrary.standard.guide("house"))
        let draft = try ClipComposition.preview(.drumLane(index: 0), style: style, target: target, in: store)
        XCTAssertEqual(draft.notes.map(\.start), [240, 2160])
        XCTAssertEqual(draft.notes.map(\.pitch), [70, 70])
        XCTAssertEqual(draft.notes.map(\.length), [240, 40])
        try draft.edit.apply(to: store)
        let notes = try XCTUnwrap(store.project.clip(clip.id)).notes
        XCTAssertTrue(notes.contains(offGrid) && notes.contains(elsewhere))
        XCTAssertThrowsError(try ClipComposition.preview(.drumLane(index: 0), style: style, target: target, in: store))
        store.undo()
        XCTAssertEqual(store.project.clip(clip.id), clip)
    }

    @MainActor func testStyleTripletsAreExactAndMeterMismatchFailsWithoutWriting() async throws {
        let clip = Clip(name: "Kit", length: 3840)
        let track = Track(name: "Kit", kind: .instrument, clips: [clip])
        let style = try XCTUnwrap(StyleLibrary.standard.guide("blues"))
        let store = ProjectStore(project: Project(tracks: [track]))
        let target = ClipComposition.Target(track: track.id, clip: clip.id, in: store)
        let swing = try ClipComposition.preview(.drumLane(index: 0), style: style, target: target, in: store)
        XCTAssertEqual(swing.notes.map(\.start), [0, 640, 960, 1600, 1920, 2560, 2880, 3520])
        XCTAssertTrue(swing.notes.allSatisfy { $0.pitch == 51 && $0.length == 320 })
        let other = ProjectStore(project: Project(timeSignature: TimeSignature(3, 4), tracks: [track]))
        let otherTarget = ClipComposition.Target(track: track.id, clip: clip.id, in: other)
        XCTAssertThrowsError(try ClipComposition.preview(.drumLane(index: 0), style: style, target: otherTarget, in: other))
        XCTAssertFalse(other.canUndo)
    }

    @MainActor func testInterferenceAccentsUseMeterAndSeedAndChangeOnlySelectedVelocities() async throws {
        let notes = [0, 720, 1440, 2160, 2880].map { tick in
            Note(pitch: 63, velocity: 127, start: Tick(tick), length: 250,
                 pitchBends: [.init(offset: 30, value: 0xff00_0000)])
        }
        let clip = Clip(name: "Accent", length: 3200, notes: notes)
        let track = Track(name: "Lead", kind: .instrument, clips: [clip])
        let song = Project(timeSignature: TimeSignature(3, 4), tracks: [track])
        let store = ProjectStore(project: song)
        let target = ClipComposition.Target(track: track.id, clip: clip.id, selection: Set(notes.prefix(4).map(\.id)), in: store)
        let action = ClipComposition.Action.interferenceAccents(seed: 7)
        let first = try ClipComposition.preview(action, style: nil, target: target, in: store)
        let second = try ClipComposition.preview(action, style: nil, target: target, in: store)
        XCTAssertEqual(first.notes, second.notes)
        XCTAssertEqual(first.notes.count, 4)
        XCTAssertGreaterThan(Set(first.notes.map(\.velocity)).count, 1)
        let next = try ClipComposition.preview(.interferenceAccents(seed: 8), style: nil, target: target, in: store)
        XCTAssertNotEqual(first.notes.map(\.velocity), next.notes.map(\.velocity))
        for (source, changed) in zip(notes, first.notes) {
            var expected = source
            expected.velocity = changed.velocity
            XCTAssertEqual(expected, changed)
            XCTAssertTrue((48...108).contains(changed.velocity))
        }
        let cell = ClipComposition.Target(track: track.id, clip: clip.id, cell: .init(pitch: 63, index: 2), step: 720, in: store)
        let step = try ClipComposition.preview(action, style: nil, target: cell, in: store)
        XCTAssertEqual(step.notes, [first.notes[2]])
        let empty = ClipComposition.Target(track: track.id, clip: clip.id, cell: .init(pitch: 64, index: 2), step: 720, in: store)
        XCTAssertThrowsError(try ClipComposition.preview(action, style: nil, target: empty, in: store))
        try first.edit.apply(to: store)
        XCTAssertTrue(store.project.clip(clip.id)?.notes.contains(notes[4]) == true)
        XCTAssertEqual(store.undoStack.count, 1)
        store.undo()
        XCTAssertEqual(store.project, song)
    }

    @MainActor func testContinuationLearnsFromAddressedClipAndAddsOneUndoableClipToItsTrack() async throws {
        let first = Clip(name: "Intro", length: 100, notes: [Note(pitch: 99, start: 0, length: 30)])
        let phrase = Clip(name: "Motif", length: 600, notes: [60, 62, 64, 60].enumerated().map { index, pitch in
            Note(pitch: pitch, velocity: 80 + index, start: Tick(index * 100), length: 70)
        })
        let track = Track(name: "Solo", kind: .instrument, clips: [first, phrase],
                          placements: [Placement(clip: phrase.id, start: 100)])
        let decoy = Track(name: "Neighbor", kind: .instrument, clips: [])
        let original = Project(tracks: [decoy, track])
        let store = ProjectStore(project: original)
        let target = ClipComposition.Target(track: track.id, clip: phrase.id, in: store)
        let draft = try ClipComposition.preview(.continuation(seed: 9), style: nil, target: target, in: store)
        XCTAssertTrue(draft.addsClip)
        XCTAssertEqual(store.project, original)
        XCTAssertTrue(draft.notes.allSatisfy { [60, 62, 64].contains($0.pitch) })
        try draft.edit.apply(to: store)
        let updated = try XCTUnwrap(store.project.track(track.id))
        XCTAssertEqual(store.project.track(decoy.id), decoy)
        XCTAssertEqual(updated.clips.prefix(2), [first, phrase])
        XCTAssertEqual(updated.clips.last?.notes, draft.notes)
        XCTAssertEqual(updated.placements.last?.start, 700)
        XCTAssertEqual(store.undoStack.count, 1)
        store.undo()
        XCTAssertEqual(store.project, original)
        XCTAssertThrowsError(try draft.edit.apply(to: ProjectStore(project: original)))
    }

    @MainActor func testWrongTrackReopenForeignWindowDeletedClipAndStalePreviewCannotWrite() async throws {
        let clip = Clip(name: "Clip", length: 1000)
        let track = Track(name: "Target", kind: .instrument, clips: [clip])
        let other = Track(name: "Other", kind: .instrument)
        let start = Project(tracks: [track, other], context: MusicalContext(scale: .major))
        let store = ProjectStore(project: start)
        let target = ClipComposition.Target(track: track.id, clip: clip.id, in: store)
        let wrong = ClipComposition.Target(track: other.id, clip: clip.id, in: store)
        XCTAssertNil(wrong.resolve(in: store))
        let preview = try ClipComposition.preview(.nextChord(variation: 0), style: nil, target: target, in: store)
        let foreign = ProjectStore(project: start)
        XCTAssertNil(target.resolve(in: foreign))
        XCTAssertThrowsError(try preview.edit.apply(to: foreign))
        try store.perform(.setTempo(bpm: 131))
        XCTAssertThrowsError(try preview.edit.apply(to: store))
        store.open(start)
        XCTAssertNil(target.resolve(in: store))
        XCTAssertThrowsError(try preview.edit.apply(to: store))
        XCTAssertFalse(store.canUndo)
        let fresh = ClipComposition.Target(track: track.id, clip: clip.id, in: store)
        try store.perform(.deleteClip(clip.id))
        XCTAssertNil(fresh.resolve(in: store))
    }

    @MainActor func testPhraseVariationKeepsTimingMPEAndControllersThroughSaveAndUndo() async throws {
        let bend: [Note.PitchBend] = [.init(offset: 0, value: 0x8000_0000),
                                      .init(offset: 5, value: 0xc000_0000)]
        let source = Clip(name: "Bass", length: 600, notes: [
            Note(pitch: 60, velocity: 80, start: 10, length: 40, pitchBends: bend),
            Note(pitch: 64, velocity: 100, start: 200, length: 100)
        ], controls: [ControlChange(kind: .controller(number: 1), start: 10, value: 55)])
        let track = Track(name: "Keys", kind: .instrument, clips: [source],
                          placements: [Placement(clip: source.id, start: 200)])
        let original = Project(tracks: [track])
        let store = ProjectStore(project: original)
        let target = ClipComposition.Target(track: track.id, clip: source.id, in: store)
        let preview = try ClipComposition.preview(.phraseVariation(semitones: 3, velocityPercent: 125,
                                                                   reverse: false, speed: .half),
                                                  style: nil, target: target, in: store)
        XCTAssertEqual(store.project, original)
        XCTAssertFalse(store.canUndo)
        XCTAssertEqual(preview.notes.map(\.pitch), [63, 67])
        XCTAssertEqual(preview.notes.map(\.start), [20, 400])
        XCTAssertEqual(preview.notes.map(\.velocity), [100, 125])
        XCTAssertEqual(preview.notes[0].pitchBends?.map(\.offset), [0, 10])
        try preview.edit.apply(to: store)
        let output = try XCTUnwrap(store.project.track(track.id))
        let result = try XCTUnwrap(output.clips.last)
        XCTAssertEqual(output.placements.last?.start, 800)
        XCTAssertEqual(result.length, 1200)
        XCTAssertEqual(result.notes, preview.notes)
        XCTAssertEqual(result.controls.map(\.start), [20])
        XCTAssertEqual(result.controls.map(\.value), [55])
        XCTAssertEqual(output.clips.first, source)
        XCTAssertTrue(Set(result.notes.map(\.id)).isDisjoint(with: source.notes.map(\.id)))
        XCTAssertEqual(try ProjectCodec.decode(ProjectCodec.encode(store.project)), store.project)
        // Verify the actual Standard MIDI File bytes through the independent importer,
        // not just that the export method returned nonempty Data.
        let midi = try XCTUnwrap(MIDIFile.data(forClip: result.id, in: store.project))
        let midiEvents = try MIDIFileImport.read(midi).tracks.flatMap(\.notes)
            .sorted { $0.start < $1.start }
        XCTAssertEqual(midiEvents.map(\.pitch), [63, 67])
        XCTAssertEqual(midiEvents.map(\.start), [20, 400])
        XCTAssertEqual(midiEvents.map(\.length), [80, 200])
        XCTAssertEqual(midiEvents.map(\.velocity), [100, 125])
        XCTAssertEqual(store.undoStack.count, 1)
        XCTAssertThrowsError(try preview.edit.apply(to: store))
        store.undo()
        XCTAssertEqual(store.project, original)
    }

    @MainActor func testReverseAndDoubleTimeKeepNoteEndsAndReversePitchBendSegments() async throws {
        let originalBends: [Note.PitchBend] = [.init(offset: 0, value: 0x8000_0000),
                                              .init(offset: 10, value: 0xc000_0000)]
        let source = Clip(name: "Solo", length: 101, notes: [
            Note(pitch: 60, start: 10, length: 20, pitchBends: originalBends),
            Note(pitch: 64, start: 90, length: 10)
        ])
        let track = Track(name: "Lead", kind: .instrument, clips: [source])
        let store = ProjectStore(project: Project(tracks: [track]))
        let target = ClipComposition.Target(track: track.id, clip: source.id, in: store)
        let preview = try ClipComposition.preview(.phraseVariation(semitones: 0, velocityPercent: 100,
                                                                   reverse: true, speed: .double),
                                                  style: nil, target: target, in: store)
        XCTAssertEqual(preview.notes.map(\.pitch), [64, 60])
        XCTAssertEqual(preview.notes.map(\.start), [0, 35])
        XCTAssertEqual(preview.notes.map(\.length), [6, 11])
        XCTAssertEqual(preview.notes[1].pitchBends?.map(\.offset), [0, 5])
        XCTAssertEqual(preview.notes[1].pitchBends?.map(\.value), [0xc000_0000, 0x8000_0000])
        try preview.edit.apply(to: store)
        XCTAssertEqual(store.project.track(track.id)?.clips.last?.length, 51)
    }

    @MainActor func testPhraseVariationRejectsUnsafePadsControllersAndPitchOverflow() async throws {
        let note = Note(pitch: 125, start: 0, length: 10)
        let clip = Clip(name: "Pad", length: 100, notes: [note],
                        controls: [ControlChange(kind: .controller(number: 64), start: 0, value: 127)])
        let drum = Track(name: "Drums", kind: .instrument, clips: [clip],
                         instrument: InstrumentSettings(device: .drums))
        let store = ProjectStore(project: Project(tracks: [drum]))
        let target = ClipComposition.Target(track: drum.id, clip: clip.id, in: store)
        let original = store.project
        XCTAssertThrowsError(try ClipComposition.preview(.phraseVariation(semitones: 1, velocityPercent: 100,
                                                                          reverse: false, speed: .normal),
                                                        style: nil, target: target, in: store))
        XCTAssertThrowsError(try ClipComposition.preview(.phraseVariation(semitones: 0, velocityPercent: 100,
                                                                          reverse: true, speed: .normal),
                                                        style: nil, target: target, in: store))
        let synth = Track(name: "Synth", kind: .instrument, clips: [clip])
        let ordinary = ProjectStore(project: Project(tracks: [synth]))
        let synthTarget = ClipComposition.Target(track: synth.id, clip: clip.id, in: ordinary)
        XCTAssertThrowsError(try ClipComposition.preview(.phraseVariation(semitones: 4, velocityPercent: 100,
                                                                          reverse: false, speed: .normal),
                                                        style: nil, target: synthTarget, in: ordinary))
        XCTAssertEqual(store.project, original)
        XCTAssertFalse(store.canUndo)
        XCTAssertFalse(ordinary.canUndo)
    }

    @MainActor func testPhraseVariationWithLoopCrossingNotesFailsWithoutSideEffects() async throws {
        let source = Clip(name: "Loop", length: 100, notes: [Note(pitch: 60, start: 95, length: 20)])
        let track = Track(name: "Synth", kind: .instrument, clips: [source])
        let store = ProjectStore(project: Project(tracks: [track]))
        let target = ClipComposition.Target(track: track.id, clip: source.id, in: store)
        let original = store.project
        XCTAssertThrowsError(try ClipComposition.preview(.phraseVariation(semitones: 0, velocityPercent: 100,
                                                                          reverse: false, speed: .normal),
                                                        style: nil, target: target, in: store))
        XCTAssertEqual(store.project, original)
        XCTAssertFalse(store.canUndo)
    }
}
