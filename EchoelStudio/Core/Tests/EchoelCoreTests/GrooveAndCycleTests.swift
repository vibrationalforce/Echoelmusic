import XCTest
@testable import EchoelCore

/// Musician outcomes: copy a pad's timing/dynamics, repeat a lane in its own meter,
/// and retrigger a sixteenth without introducing a second pattern document.
final class GrooveAndCycleTests: XCTestCase {
    private let step = NoteEditing.Grid.sixteenth.rawValue

    private func song() throws -> (Project, ClipID) {
        var project = Project()
        let track = TrackID(), clip = ClipID()
        try Command.addTrack(id: track, name: "Drums", kind: .instrument, index: nil).apply(to: &project)
        try Command.createClip(track: track, id: clip, name: "Beat",
                               length: MusicalTime.ticksPerBar(.common)).apply(to: &project)
        return (project, clip)
    }

    private func clip(_ project: Project, _ id: ClipID) throws -> Clip {
        try XCTUnwrap(project.clip(id))
    }

    func testExtractedGrooveTransfersTimingAndRelativeVelocityWithoutChangingSource() throws {
        var (project, id) = try song()
        let source = [
            Note(pitch: 42, velocity: 80, start: 20, length: 10),
            Note(pitch: 42, velocity: 120, start: step + 35, length: 10),
            Note(pitch: 42, velocity: 80, start: 2 * step + 50, length: 10),
            Note(pitch: 42, velocity: 120, start: 3 * step + 5, length: 10)
        ]
        let target = (0..<8).map { Note(pitch: 36, velocity: 100, start: Tick($0) * step, length: 30) }
        try Command.addNotes(id, source + target).apply(to: &project)
        let before = try clip(project, id)
        let groove = try XCTUnwrap(StepEditing.extractGroove(in: before, from: 42, step: step, cycleSteps: 4))
        let edit = try XCTUnwrap(StepEditing.applyGroove(groove, in: before, excluding: 42))
        try edit.apply(to: &project)
        let after = try clip(project, id)
        XCTAssertEqual(after.notes.filter { $0.pitch == 42 }, before.notes.filter { $0.pitch == 42 })
        let kicks = after.notes.filter { $0.pitch == 36 }.sorted { $0.start < $1.start }
        XCTAssertEqual(kicks.map(\.start), [20, step + 35, 2 * step + 50, 3 * step + 5,
                                             4 * step + 20, 5 * step + 35, 6 * step + 50, 7 * step + 5])
        XCTAssertEqual(kicks.map(\.velocity), [80, 120, 80, 120, 80, 120, 80, 120])
        XCTAssertEqual(Set(kicks.map(\.id)), Set(target.map(\.id)), "a groove must keep note identity")
        XCTAssertNil(StepEditing.applyGroove(groove, in: after, excluding: 42), "reapplying should be a no-op")
    }

    func testHalfGrooveStrengthInterpolatesTimingAndDynamics() throws {
        var (project, id) = try song()
        try Command.addNotes(id, [
            Note(pitch: 42, velocity: 120, start: 20, length: 10),
            Note(pitch: 42, velocity: 80, start: step + 40, length: 10),
            Note(pitch: 36, velocity: 100, start: 0, length: 10),
            Note(pitch: 36, velocity: 100, start: step, length: 10)
        ]).apply(to: &project)
        let before = try clip(project, id)
        let groove = try XCTUnwrap(StepEditing.extractGroove(in: before, from: 42, step: step, cycleSteps: 2))
        XCTAssertNil(StepEditing.applyGroove(groove, in: before, excluding: 42, amount: 0))
        XCTAssertNil(StepEditing.applyGroove(groove, in: before, excluding: 42, amount: -.infinity))
        let edit = try XCTUnwrap(StepEditing.applyGroove(groove, in: before, excluding: 42, amount: 0.5))
        try edit.apply(to: &project)
        let kicks = try clip(project, id).notes.filter { $0.pitch == 36 }.sorted { $0.start < $1.start }
        XCTAssertEqual(kicks.map(\.start), [10, step + 20])
        XCTAssertEqual(kicks.map(\.velocity), [110, 90])
    }

    func testGrooveLeavesEmptyStepsAndDenseRepeatsUntouched() throws {
        var (project, id) = try song()
        let notes = [
            Note(pitch: 42, velocity: 100, start: 24, length: 12),
            Note(pitch: 36, velocity: 80, start: 0, length: 10),
            Note(pitch: 36, velocity: 80, start: 60, length: 10),
            Note(pitch: 38, velocity: 110, start: step, length: 10)
        ]
        try Command.addNotes(id, notes).apply(to: &project)
        let before = try clip(project, id)
        let groove = try XCTUnwrap(StepEditing.extractGroove(in: before, from: 42, step: step, cycleSteps: 4))
        XCTAssertNil(StepEditing.applyGroove(groove, in: before, excluding: 42),
                     "repeater notes and steps not in the source groove must not be collapsed")
        XCTAssertNil(StepEditing.extractGroove(in: before, from: 39, step: step, cycleSteps: 4))
        XCTAssertNil(StepEditing.extractGroove(in: before, from: 42, step: 0, cycleSteps: 4))
    }

    func testIndependentFiveStepLaneCyclePersistsAsOrdinaryNotes() throws {
        var (project, id) = try song()
        let source = [Note(pitch: 36, velocity: 93, start: 0, length: 60),
                      Note(pitch: 36, velocity: 71, start: 3 * step + 8, length: 28)]
        let snare = Note(pitch: 38, velocity: 110, start: 4 * step, length: 30)
        try Command.addNotes(id, source + [snare]).apply(to: &project)
        let before = try clip(project, id)
        let commands = try XCTUnwrap(StepEditing.repeatLaneCycle(in: before, pitch: 36, cycleSteps: 5, step: step))
        for command in commands { try command.apply(to: &project) }
        let after = try clip(project, id)
        XCTAssertTrue(after.notes.contains(snare))
        // Reopening the stored song must preserve every generated pad note exactly.
        let reopened = try ProjectCodec.decode(ProjectCodec.encode(project))
        XCTAssertEqual(try clip(reopened, id).notes, after.notes)
        XCTAssertEqual(after.notes.filter { $0.pitch == 36 }.map(\.start),
                       [0, 3 * step + 8, 5 * step, 8 * step + 8, 10 * step, 13 * step + 8, 15 * step])
        XCTAssertEqual(Set(after.notes.filter { $0.pitch == 36 }.prefix(2).map(\.id)), Set(source.map(\.id)))
        XCTAssertNil(StepEditing.repeatLaneCycle(in: after, pitch: 36, cycleSteps: 5, step: step))
        XCTAssertNil(StepEditing.repeatLaneCycle(in: before, pitch: 36, cycleSteps: 0, step: step))
    }

    func testPadAccentVariationIsSeededAndDoesNotMoveOtherPads() throws {
        var (project, id) = try song()
        let kicks = (0..<8).map { Note(pitch: 36, velocity: 100, start: Tick($0) * step, length: 20) }
        let snare = Note(pitch: 38, velocity: 127, start: 4 * step, length: 30)
        try Command.addNotes(id, kicks + [snare]).apply(to: &project)
        let before = try clip(project, id)
        let first = try XCTUnwrap(StepEditing.varyLaneAccents(in: before, pitch: 36, seed: 42, percent: 20))
        let second = try XCTUnwrap(StepEditing.varyLaneAccents(in: before, pitch: 36, seed: 42, percent: 20))
        var a = project, b = project
        try first.apply(to: &a)
        try second.apply(to: &b)
        let updated = try clip(a, id)
        XCTAssertEqual(updated, try clip(b, id), "same seed and source must replay identically")
        XCTAssertTrue(updated.notes.contains(snare))
        let changed = updated.notes.filter { $0.pitch == 36 }.sorted { $0.start < $1.start }
        XCTAssertEqual(changed.map(\.id), kicks.map(\.id))
        XCTAssertEqual(changed.map(\.start), kicks.map(\.start))
        XCTAssertEqual(changed.map(\.length), kicks.map(\.length))
        XCTAssertTrue(changed.contains { $0.velocity != 100 })
        XCTAssertTrue(changed.allSatisfy { (80...120).contains($0.velocity) })
        XCTAssertNil(StepEditing.varyLaneAccents(in: before, pitch: 36, seed: 1, percent: 51))
    }

    func testSixteenthStepCanProduceSixteenMIDIRetriggers() throws {
        var (project, id) = try song()
        let first = Note(pitch: 36, velocity: 91, start: 0, length: step)
        try Command.addNotes(id, [first]).apply(to: &project)
        let before = try clip(project, id)
        let cell = StepEditing.Cell(pitch: 36, index: 0)
        let commands = try XCTUnwrap(StepEditing.repeated(cell, count: 16, in: before, step: step))
        for command in commands { try command.apply(to: &project) }
        let hits = cell.hits(in: try clip(project, id), step: step)
        XCTAssertEqual(hits.count, 16)
        XCTAssertEqual(hits.reduce(Tick(0)) { $0 + $1.length }, step)
        XCTAssertEqual(hits.last.map { $0.start + $0.length }, step)
        XCTAssertTrue(hits.allSatisfy { $0.length > 0 && $0.velocity == 91 })
        // Verify the scheduler's compiled output independently of the editor's note array.
        let loop = try XCTUnwrap(PlaybackPlan(compiling: project).tracks.first?.clips.first)
        let noteOns = loop.events.filter { event in
            guard event.pitch == 36 else { return false }
            if case .noteOn = event.kind { return true }
            return false
        }
        XCTAssertEqual(noteOns.map(\.tick), hits.map(\.start))
    }
}
