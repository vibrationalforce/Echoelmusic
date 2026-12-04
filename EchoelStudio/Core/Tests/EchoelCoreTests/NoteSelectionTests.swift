import XCTest
@testable import EchoelCore

/// The note editor's edits of the chosen notes: transpose, duplicate, legato — whole or not at all.
final class NoteSelectionTests: XCTestCase {
    private let quarter = MusicalTime.ticksPerQuarter

    private func clip(_ notes: [Note], bars: Tick = 2) -> Clip {
        Clip(name: "Notes", length: bars * 4 * MusicalTime.ticksPerQuarter, notes: notes)
    }

    func testLassoSelectsEnclosedAndCrossingNotesInBothDirections() {
        let chord = [Note(pitch: 60, start: 5, length: 1), Note(pitch: 61, start: 0, length: 13)]
        let outside = Note(pitch: 66, start: 8, length: 1)
        let notes = chord + [outside]
        let vertices = [NoteLasso.Point(x: 4, y: 1), NoteLasso.Point(x: 10, y: 1), NoteLasso.Point(x: 7, y: 11)]
        for path in [vertices, Array(vertices.reversed())] {
            var lasso = NoteLasso()
            for point in path { lasso.append(point) }
            let ids = lasso.selection(in: notes) { note in
                NoteLasso.Bounds(x: Double(note.start), y: Double(note.pitch - 56), width: Double(note.length), height: 1)
            }
            XCTAssertEqual(ids, Set(chord.map(\.id)))
        }
    }

    func testLassoIgnoresTapsInvalidCoordinatesAndStraightDrags() {
        var lasso = NoteLasso()
        lasso.append(NoteLasso.Point(x: .nan, y: 0))
        for x in 0..<1200 { lasso.append(NoteLasso.Point(x: Double(x), y: Double(x))) }
        XCTAssertLessThanOrEqual(lasso.points.count, 512)
        XCTAssertNil(lasso.selection(in: []) { _ in .init(x: 0, y: 0, width: 0, height: 0) })
    }

    @MainActor func testGroupVelocityAndRepeatUseOneUndoEach() throws {
        let notes = [Note(pitch: 60, velocity: 52, start: 0, length: 240),
                     Note(pitch: 64, velocity: 77, start: 0, length: 240),
                     Note(pitch: 67, velocity: 91, start: quarter, length: 120)]
        let made = clip(notes)
        var project = Project()
        let track = TrackID()
        try Command.addTrack(id: track, name: "Keys", kind: .instrument, index: nil).apply(to: &project)
        try Command.createClip(track: track, id: made.id, name: "Chord", length: made.length).apply(to: &project)
        try Command.addNotes(made.id, notes).apply(to: &project)
        let store = ProjectStore(project: project)
        let ids = Set(notes.prefix(2).map(\.id))
        XCTAssertNil(NoteSelection.velocity(0, ids: ids, in: made))
        XCTAssertNil(NoteSelection.velocity(128, ids: ids, in: made))
        for value in [1, 127] {
            let current = try XCTUnwrap(store.project.clip(made.id))
            try store.perform(try XCTUnwrap(NoteSelection.velocity(value, ids: ids, in: current)), coalescingKey: "velocity")
        }
        store.endGesture()
        XCTAssertEqual(store.project.clip(made.id)?.notes.map(\.velocity), [127, 127, 91])
        store.undo()
        XCTAssertEqual(store.project, project)
        XCTAssertFalse(store.canUndo)
        store.redo()
        let current = try XCTUnwrap(store.project.clip(made.id))
        let edit = try XCTUnwrap(NoteSelection.repeated(current.notes.filter { ids.contains($0.id) }, count: 3, in: current))
        try store.perform(edit, title: "Repeat Notes")
        XCTAssertEqual(store.project.clip(made.id)?.notes.count, 7)
        XCTAssertEqual(store.project.clip(made.id)?.notes.filter { $0.pitch == 64 }.map(\.length), [80, 80, 80])
        XCTAssertTrue(store.project.clip(made.id)?.notes.contains(notes[2]) == true)
        store.undo()
        XCTAssertEqual(store.project.clip(made.id), current)
    }

    func testTransposingMovesEveryNoteOrNone() throws {
        let notes = [Note(pitch: 60, start: 0, length: quarter), Note(pitch: 64, velocity: 90, start: quarter, length: quarter)]
        let up = try XCTUnwrap(NoteSelection.transposed(notes, by: 12))
        XCTAssertEqual(up.map(\.pitch), [72, 76])
        XCTAssertEqual(up.map(\.start), notes.map(\.start), "the time stays")
        XCTAssertEqual(up.map(\.velocity), notes.map(\.velocity))
        XCTAssertEqual(up.map(\.id), notes.map(\.id), "the same notes, moved")
        XCTAssertEqual(NoteSelection.transposed(notes, by: -1)?.map(\.pitch), [59, 63])
        XCTAssertNil(NoteSelection.transposed([Note(pitch: 120, start: 0, length: quarter)], by: 12), "off the keyboard: nothing moves")
        XCTAssertNil(NoteSelection.transposed([], by: 1))
        XCTAssertNil(NoteSelection.transposed(notes, by: 0))
    }

    func testDuplicatingRepeatsThePhraseRightAfterIt() throws {
        // A phrase of one bar: two quarters, then a half note.
        let notes = [Note(pitch: 60, start: 0, length: quarter), Note(pitch: 62, start: quarter, length: quarter),
                     Note(pitch: 64, start: 2 * quarter, length: 2 * quarter)]
        var ids = 0
        let copies = try XCTUnwrap(NoteSelection.duplicated(notes, in: clip(notes), newID: { ids += 1; return NoteID() }))
        XCTAssertEqual(copies.map(\.start), [4 * quarter, 5 * quarter, 6 * quarter], "one bar later")
        XCTAssertEqual(copies.map(\.pitch), [60, 62, 64])
        XCTAssertEqual(ids, 3, "each copy a new note")
        XCTAssertTrue(Set(copies.map(\.id)).isDisjoint(with: Set(notes.map(\.id))))
        // In a one-bar clip there is no room for the copy.
        XCTAssertNil(NoteSelection.duplicated(notes, in: clip(notes, bars: 1)))
        XCTAssertNil(NoteSelection.duplicated([], in: clip([])))
        // The door takes the copies.
        var project = Project()
        let track = TrackID()
        try Command.addTrack(id: track, name: "Keys", kind: .instrument, index: nil).apply(to: &project)
        let made = clip(notes)
        try Command.createClip(track: track, id: made.id, name: "Notes", length: made.length).apply(to: &project)
        try Command.addNotes(made.id, notes).apply(to: &project)
        try Command.addNotes(made.id, copies).apply(to: &project)
        XCTAssertEqual(project.track(track)?.clips.first?.notes.count, 6)
    }

    func testLegatoJoinsEachNoteToTheNextStart() throws {
        // A chord on beat 1, a short note on beat 3, the last note on beat 4.
        let chord = [Note(pitch: 60, start: 0, length: 120), Note(pitch: 64, start: 0, length: 240)]
        let middle = Note(pitch: 67, start: 2 * quarter, length: 120)
        let last = Note(pitch: 72, start: 3 * quarter, length: 100)
        let joined = try XCTUnwrap(NoteSelection.legato(chord + [middle, last]))
        let lengths = Dictionary(uniqueKeysWithValues: joined.map { ($0.id, $0.length) })
        XCTAssertEqual(lengths[chord[0].id], 2 * quarter, "the chord ends together, where the next note starts")
        XCTAssertEqual(lengths[chord[1].id], 2 * quarter)
        XCTAssertEqual(lengths[middle.id], quarter)
        XCTAssertNil(lengths[last.id], "the last note keeps its length")
        XCTAssertNil(NoteSelection.legato([last]), "nothing to join")
        let already = [Note(pitch: 60, start: 0, length: quarter), Note(pitch: 62, start: quarter, length: quarter)]
        XCTAssertNil(NoteSelection.legato(already), "already legato: no change")
    }

    /// The arrow keys: every chosen note a step later or earlier, keeping its pitch, length and
    /// velocity — or none, when one would start before the clip or, moving later, end past it.
    func testMovingShiftsEveryNoteInTimeOrNone() throws {
        let notes = [Note(pitch: 60, start: quarter, length: quarter), Note(pitch: 64, velocity: 90, start: 2 * quarter, length: 3)]
        let made = clip(notes, bars: 1)
        let later = try XCTUnwrap(NoteSelection.moved(notes, by: quarter, in: made))
        XCTAssertEqual(later.map(\.start), [2 * quarter, 3 * quarter])
        XCTAssertEqual(later.map(\.pitch), notes.map(\.pitch), "the pitch stays")
        XCTAssertEqual(later.map(\.length), notes.map(\.length))
        XCTAssertEqual(later.map(\.velocity), notes.map(\.velocity))
        XCTAssertEqual(later.map(\.id), notes.map(\.id), "the same notes, moved")
        XCTAssertEqual(NoteSelection.moved(notes, by: -quarter, in: made)?.map(\.start), [0, quarter])
        XCTAssertNil(NoteSelection.moved(notes, by: -2 * quarter, in: made), "one would start before the clip: none moves")
        XCTAssertNil(NoteSelection.moved(notes, by: 2 * quarter, in: made), "one would start at the clip's end: none moves")
        let last = [Note(pitch: 67, start: 3 * quarter, length: quarter)]
        XCTAssertNil(NoteSelection.moved(last, by: 1, in: made), "it would end past the clip, where playback cuts it")
        let sticksOut = [Note(pitch: 67, start: 3 * quarter, length: 3 * quarter)]
        XCTAssertEqual(NoteSelection.moved(sticksOut, by: -quarter, in: made)?.map(\.start), [2 * quarter],
                       "a note past the end still moves earlier, though it still ends past it")
        XCTAssertNil(NoteSelection.moved(sticksOut, by: 1, in: made))
        XCTAssertNil(NoteSelection.moved(notes, by: .max, in: made), "an overflow moves nothing")
        XCTAssertNil(NoteSelection.moved(notes, by: 0, in: made))
        XCTAssertNil(NoteSelection.moved([], by: quarter, in: made))
    }

    /// Shift with the arrow keys: every chosen note a step longer or shorter from its start — or
    /// none, when one would be left with no length or end past the clip.
    func testLengtheningChangesEveryNoteFromItsStartOrNone() throws {
        let notes = [Note(pitch: 60, start: quarter, length: 2 * quarter), Note(pitch: 64, start: 0, length: quarter)]
        let made = clip(notes, bars: 1)
        let longer = try XCTUnwrap(NoteSelection.lengthened(notes, by: quarter, in: made))
        XCTAssertEqual(longer.map(\.length), [3 * quarter, 2 * quarter], "the first now ends at the clip's end")
        XCTAssertEqual(longer.map(\.start), notes.map(\.start), "the start stays")
        XCTAssertEqual(longer.map(\.id), notes.map(\.id))
        XCTAssertNil(NoteSelection.lengthened(notes, by: quarter + 1, in: made), "one would end past the clip: none changes")
        XCTAssertEqual(NoteSelection.lengthened(notes, by: -quarter + 1, in: made)?.map(\.length), [quarter + 1, 1])
        XCTAssertNil(NoteSelection.lengthened(notes, by: -quarter, in: made), "one would have no length: none changes")
        let sticksOut = [Note(pitch: 67, start: 3 * quarter, length: 3 * quarter)]
        XCTAssertEqual(NoteSelection.lengthened(sticksOut, by: -quarter, in: made)?.map(\.length), [2 * quarter],
                       "a note past the end can still be shortened, though it still ends past it")
        XCTAssertNil(NoteSelection.lengthened(notes, by: 0, in: made))
        XCTAssertNil(NoteSelection.lengthened([], by: quarter, in: made))
    }

    /// Paste: into the clip the notes came from they land right after themselves, as Duplicate
    /// does; into another clip at the same places, each a new note, its length kept inside the clip.
    func testPastingPlacesCopiesAfterThemselvesOrAtTheirPlaces() throws {
        let notes = [Note(pitch: 62, start: 3 * quarter, length: 2 * quarter), Note(pitch: 60, start: quarter, length: quarter)]
        let source = clip(notes)
        let again = try XCTUnwrap(NoteSelection.pasted(notes, from: source.id, in: source))
        XCTAssertEqual(again.map(\.start), [5 * quarter, 7 * quarter], "after the copied phrase, which spans four quarters")
        let other = clip([], bars: 1)
        var made = 0
        let copies = try XCTUnwrap(NoteSelection.pasted(notes, from: source.id, in: other, newID: { made += 1; return NoteID() }))
        XCTAssertEqual(copies.map(\.start), [quarter, 3 * quarter], "the same places, in time order")
        XCTAssertEqual(copies.map(\.pitch), [60, 62])
        XCTAssertEqual(copies.map(\.length), [quarter, quarter], "the last one kept inside the one-bar clip")
        XCTAssertEqual(made, 2, "each copy a new note")
        XCTAssertTrue(Set(copies.map(\.id)).isDisjoint(with: Set(notes.map(\.id))))
        let short = Clip(name: "Short", length: 2 * quarter, notes: [])
        XCTAssertNil(NoteSelection.pasted(notes, from: source.id, in: short), "one would start past its end: none")
        XCTAssertNil(NoteSelection.pasted([], from: source.id, in: other))
        // The door takes the copies in the other clip.
        var project = Project()
        let track = TrackID()
        try Command.addTrack(id: track, name: "Keys", kind: .instrument, index: nil).apply(to: &project)
        try Command.createClip(track: track, id: other.id, name: "Notes", length: other.length).apply(to: &project)
        try Command.addNotes(other.id, copies).apply(to: &project)
        XCTAssertEqual(project.track(track)?.clips.first?.notes.count, 2)
    }
}
