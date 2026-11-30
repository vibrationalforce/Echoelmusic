import XCTest
@testable import EchoelCore

final class StepEditingTests: XCTestCase {
    private let step = NoteEditing.Grid.sixteenth.rawValue
    private let kick = 36

    private func project() throws -> (Project, ClipID) {
        var project = Project()
        let track = TrackID(), clip = ClipID()
        try Command.addTrack(id: track, name: "Drums", kind: .instrument, index: nil).apply(to: &project)
        try Command.createClip(track: track, id: clip, name: "Beat",
                               length: MusicalTime.ticksPerBar(.common)).apply(to: &project)
        return (project, clip)
    }

    private func clip(_ p: Project, _ id: ClipID) throws -> Clip { try XCTUnwrap(p.clip(id)) }

    func testStepRepeatsAtOddLengthEndAndLeavesOtherVoicesIntact() throws {
        var (project, id) = try project()
        let length = try clip(project, id).length
        let hit = Note(pitch: kick, velocity: 56, start: length - 40, length: 1)
        let snare = Note(pitch: 38, velocity: 99, start: length - 40, length: 3)
        try Command.addNotes(id, [hit, snare]).apply(to: &project)
        let cell = StepEditing.Cell(pitch: kick, index: Int((length - 1) / 100))
        let original = try clip(project, id)
        XCTAssertNil(StepEditing.pitch(38, of: cell, in: original, step: 100))
        let commands = try XCTUnwrap(StepEditing.repeated(cell, count: 3, in: original, step: 100))
        for command in commands { try command.apply(to: &project) }
        let edited = try clip(project, id)
        let hits = cell.hits(in: edited, step: 100)
        XCTAssertEqual(hits.map(\.start), [length - 40, length - 27, length - 14])
        XCTAssertEqual(hits.map(\.length), [13, 13, 14])
        XCTAssertEqual(hits.first?.id, hit.id)
        XCTAssertEqual(hits.map(\.velocity), [56, 56, 56])
        XCTAssertTrue(edited.notes.contains(snare))
        XCTAssertNil(StepEditing.repeated(cell, count: 3, in: edited, step: 100))
        try XCTUnwrap(StepEditing.velocity(72, of: cell, in: edited, step: 100)).apply(to: &project)
        try XCTUnwrap(StepEditing.gate(50, of: cell, in: try clip(project, id), step: 100)).apply(to: &project)
        let gated = cell.hits(in: try clip(project, id), step: 100)
        XCTAssertEqual(gated.map(\.length), [6, 6, 7])
        let louder = try clip(project, id)
        try XCTUnwrap(StepEditing.pitch(41, of: cell, in: louder, step: 100)).apply(to: &project)
        let moved = try clip(project, id).notes.filter { $0.pitch == 41 }.sorted { $0.start < $1.start }
        XCTAssertEqual(moved.map(\.velocity), [72, 72, 72])
        XCTAssertEqual(moved.map(\.id), hits.map(\.id))
        XCTAssertEqual(moved.map(\.start), hits.map(\.start))
        XCTAssertNil(StepEditing.Cell(pitch: kick, index: .max).range(in: edited, step: 100))
    }

    func testNoteRepeatsKeepItsOffGridStartAndExactEnd() throws {
        var (project, id) = try project()
        let note = Note(pitch: 59, velocity: 78, start: 17, length: 8)
        try Command.addNotes(id, [note]).apply(to: &project)
        let original = try clip(project, id)
        XCTAssertNil(StepEditing.repeated(note, count: 9, in: original))
        for command in try XCTUnwrap(StepEditing.repeated(note, count: 3, in: original)) {
            try command.apply(to: &project)
        }
        let notes = try clip(project, id).notes.sorted { $0.start < $1.start }
        XCTAssertEqual(notes.map(\.start), [17, 19, 22])
        XCTAssertEqual(notes.map(\.length), [2, 3, 3])
        XCTAssertEqual(notes.map(\.velocity), [78, 78, 78])
    }

    func testBeatLabelsFollowTheClipMeterAtEachStepStart() {
        let quarter = MusicalTime.ticksPerQuarter
        let meter = MeterMap(signature: .common, changes: [
            TimeSignatureChange(tick: 4 * quarter, signature: TimeSignature(7, 8))
        ])
        XCTAssertEqual(StepEditing.beatLabel(at: 0, meter: meter), "1.1")
        XCTAssertEqual(StepEditing.beatLabel(at: quarter * 3, meter: meter), "1.4")
        XCTAssertNil(StepEditing.beatLabel(at: quarter * 2 / 3, meter: meter))
        XCTAssertNil(StepEditing.beatLabel(at: -1, meter: meter))
        XCTAssertEqual(StepEditing.beatLabel(at: quarter * 4, meter: meter), "2.1")
        XCTAssertEqual(StepEditing.beatLabel(at: quarter * 7, meter: meter), "2.7")
        XCTAssertEqual(StepEditing.beatLabel(at: quarter * 15 / 2, meter: meter), "3.1")
    }

    func testAOneBarClipHasSixteenSixteenths() throws {
        let (p, id) = try project()
        XCTAssertEqual(StepEditing.stepCount(of: try clip(p, id), step: step), 16)
        XCTAssertEqual(StepEditing.stepCount(of: try clip(p, id), step: 0), 1)
    }

    func testTogglingAStepOnAddsOneStepLongHitAndOffRemovesIt() throws {
        var (p, id) = try project()
        try XCTUnwrap(StepEditing.toggle(in: try clip(p, id), pitch: kick, step: 4, step: step)).apply(to: &p)
        let note = try XCTUnwrap(try clip(p, id).notes.first)
        XCTAssertEqual(note.pitch, kick)
        XCTAssertEqual(note.start, 4 * step)
        XCTAssertEqual(note.length, step)
        XCTAssertEqual(note.velocity, StepEditing.normalVelocity)
        XCTAssertNotNil(StepEditing.hit(in: try clip(p, id), pitch: kick, step: 4, step: step))
        XCTAssertNil(StepEditing.hit(in: try clip(p, id), pitch: 38, step: 4, step: step), "other lanes stay off")

        try XCTUnwrap(StepEditing.toggle(in: try clip(p, id), pitch: kick, step: 4, step: step)).apply(to: &p)
        XCTAssertTrue(try clip(p, id).notes.isEmpty)
    }

    func testAnOffGridHitShowsInItsStepAndATapClearsIt() throws {
        var (p, id) = try project()
        try Command.addNotes(id, [Note(pitch: kick, start: 2 * step + 13, length: 30)]).apply(to: &p)
        XCTAssertNotNil(StepEditing.hit(in: try clip(p, id), pitch: kick, step: 2, step: step))
        try XCTUnwrap(StepEditing.toggle(in: try clip(p, id), pitch: kick, step: 2, step: step)).apply(to: &p)
        XCTAssertTrue(try clip(p, id).notes.isEmpty)
    }

    func testStepsOutsideTheClipDoNothing() throws {
        let (p, id) = try project()
        let c = try clip(p, id)
        XCTAssertNil(StepEditing.toggle(in: c, pitch: kick, step: 16, step: step))
        XCTAssertNil(StepEditing.toggle(in: c, pitch: kick, step: -1, step: step))
        XCTAssertNil(StepEditing.toggle(in: c, pitch: 128, step: 0, step: step))
    }

    func testAccentFlipsTheVelocityBothWays() throws {
        var (p, id) = try project()
        XCTAssertNil(StepEditing.toggleAccent(in: try clip(p, id), pitch: kick, step: 0, step: step))
        try XCTUnwrap(StepEditing.toggle(in: try clip(p, id), pitch: kick, step: 0, step: step)).apply(to: &p)
        try XCTUnwrap(StepEditing.toggleAccent(in: try clip(p, id), pitch: kick, step: 0, step: step)).apply(to: &p)
        XCTAssertEqual(try clip(p, id).notes.first?.velocity, StepEditing.accentVelocity)
        try XCTUnwrap(StepEditing.toggleAccent(in: try clip(p, id), pitch: kick, step: 0, step: step)).apply(to: &p)
        XCTAssertEqual(try clip(p, id).notes.first?.velocity, StepEditing.normalVelocity)
    }

    func testClearingALaneLeavesTheOthers() throws {
        var (p, id) = try project()
        for (pitch, s) in [(kick, 0), (kick, 8), (38, 4)] {
            try XCTUnwrap(StepEditing.toggle(in: try clip(p, id), pitch: pitch, step: s, step: step)).apply(to: &p)
        }
        try XCTUnwrap(StepEditing.clearLane(in: try clip(p, id), pitch: kick)).apply(to: &p)
        XCTAssertEqual(try clip(p, id).notes.map(\.pitch), [38])
        XCTAssertNil(StepEditing.clearLane(in: try clip(p, id), pitch: kick))
    }

    func testTheKitIsGeneralMIDIAndHasNoDuplicates() {
        let pitches = DrumLane.standardKit.map(\.pitch)
        XCTAssertEqual(Set(pitches).count, pitches.count)
        XCTAssertEqual(DrumLane.standardKit.last?.pitch, 36, "the kick sits at the bottom")
        XCTAssertTrue(pitches.allSatisfy(Note.pitchRange.contains))
    }
}
