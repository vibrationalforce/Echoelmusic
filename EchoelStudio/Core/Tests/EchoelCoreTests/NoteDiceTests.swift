import XCTest
@testable import EchoelCore

/// The note editor's dice (Idea): new pitches from the scale, a new rhythm on the magnet's steps,
/// the same result for the same seed, the notes themselves kept.
final class NoteDiceTests: XCTestCase {
    private let quarter = MusicalTime.ticksPerQuarter
    private let cMajor = MusicalContext(root: 0, scale: .major)

    private func clip(_ notes: [Note], bars: Tick = 2) -> Clip {
        Clip(name: "Notes", length: bars * 4 * MusicalTime.ticksPerQuarter, notes: notes)
    }

    private var phrase: [Note] {
        [Note(pitch: 60, velocity: 80, start: 0, length: quarter / 2),
         Note(pitch: 64, velocity: 90, start: quarter, length: quarter / 2),
         Note(pitch: 67, velocity: 100, start: 2 * quarter, length: quarter / 2),
         Note(pitch: 65, velocity: 110, start: 3 * quarter, length: quarter / 2)]
    }

    /// New pitches: each from the scale, inside the chosen range widened to an octave around its
    /// middle (60…67 spans seven, so 57…69); time, length, velocity and the notes themselves stay.
    func testNewPitchesComeFromTheScaleInsideTheRange() throws {
        let notes = phrase
        var results: Set<[Int]> = []
        for seed: UInt64 in 0..<40 {
            let rolled = try XCTUnwrap(NoteDice.rolled(notes, part: .pitch, seed: seed, context: cMajor,
                                                       step: quarter / 2, in: clip(notes)))
            XCTAssertEqual(rolled.map(\.id), notes.map(\.id), "the same notes")
            XCTAssertEqual(rolled.map(\.start), notes.map(\.start))
            XCTAssertEqual(rolled.map(\.length), notes.map(\.length))
            XCTAssertEqual(rolled.map(\.velocity), notes.map(\.velocity))
            for note in rolled {
                XCTAssertTrue(cMajor.contains(note.pitch), "\(note.pitch) is in C major")
                XCTAssertTrue((57...69).contains(note.pitch), "\(note.pitch) is inside the range")
            }
            results.insert(rolled.map(\.pitch))
        }
        XCTAssertGreaterThan(results.count, 20, "the seed decides")
        XCTAssertEqual(NoteDice.pitchRange(of: notes, context: cMajor), [57, 59, 60, 62, 64, 65, 67, 69])
        XCTAssertEqual(NoteDice.pitchRange(of: [Note(pitch: 126, start: 0, length: 1)], context: MusicalContext()),
                       Array(115...127), "an octave kept inside the keyboard")
        XCTAssertEqual(NoteDice.pitchRange(of: [Note(pitch: 40, start: 0, length: 1), Note(pitch: 70, start: 0, length: 1)],
                                           context: MusicalContext()).count, 31, "a wide phrase keeps its own range")
    }

    /// The same seed on the same notes is the same idea; Again, the next seed, is another.
    func testTheSameSeedIsTheSameIdea() {
        let notes = phrase
        for part in NoteDice.Part.allCases {
            let once = NoteDice.rolled(notes, part: part, seed: 12, context: cMajor, step: quarter / 2, in: clip(notes))
            let again = NoteDice.rolled(notes, part: part, seed: 12, context: cMajor, step: quarter / 2, in: clip(notes))
            XCTAssertNotNil(once)
            XCTAssertEqual(once, again, "\(part)")
            let next = NoteDice.rolled(notes, part: part, seed: 13, context: cMajor, step: quarter / 2, in: clip(notes))
            XCTAssertNotEqual(once, next, "\(part): the next seed is another idea")
        }
    }

    /// Notes that start together keep distinct pitches.
    func testAChordKeepsDistinctPitches() throws {
        let chord = [Note(pitch: 60, start: 0, length: quarter), Note(pitch: 64, start: 0, length: quarter),
                     Note(pitch: 67, start: 0, length: quarter)]
        for seed: UInt64 in 0..<60 {
            let rolled = try XCTUnwrap(NoteDice.rolled(chord, part: .pitch, seed: seed, context: cMajor,
                                                       step: quarter, in: clip(chord)))
            XCTAssertEqual(Set(rolled.map(\.pitch)).count, 3, "seed \(seed): \(rolled.map(\.pitch))")
        }
    }

    /// A new rhythm: the starts move to distinct steps of the magnet between the first start and
    /// the last end, in the notes' time order; pitch, velocity and length stay.
    func testANewRhythmTakesDistinctStepsInsideTheSpan() throws {
        let notes = phrase
        let step = quarter / 2
        // From 0 to the last end at 3½ quarters: seven eighth-note steps.
        var placements: Set<[Tick]> = []
        for seed: UInt64 in 0..<40 {
            let rolled = try XCTUnwrap(NoteDice.rolled(notes, part: .rhythm, seed: seed, context: cMajor,
                                                       step: step, in: clip(notes)))
            XCTAssertEqual(rolled.map(\.id), notes.map(\.id))
            XCTAssertEqual(rolled.map(\.pitch), notes.map(\.pitch), "the pitches stay")
            XCTAssertEqual(rolled.map(\.velocity), notes.map(\.velocity))
            XCTAssertEqual(rolled.map(\.length), notes.map(\.length))
            let starts = rolled.map(\.start)
            XCTAssertEqual(Set(starts).count, 4, "distinct steps")
            XCTAssertEqual(starts, starts.sorted(), "the time order stays")
            for start in starts {
                XCTAssertEqual(start % step, 0, "on the magnet's step")
                XCTAssertTrue((0..<(3 * quarter + step)).contains(start), "inside the span")
            }
            placements.insert(starts)
        }
        XCTAssertGreaterThan(placements.count, 10, "the seed decides")
    }

    /// Notes that were recorded or placed freely start off the grid: a new rhythm still lands on the
    /// magnet's steps, never on the old offset plus a step.
    func testANewRhythmOfOffGridNotesLandsOnTheMagnet() throws {
        let step = quarter / 2
        let notes = [Note(pitch: 60, start: 10, length: quarter / 2),
                     Note(pitch: 64, start: quarter + 10, length: quarter / 2),
                     Note(pitch: 67, start: 2 * quarter + 10, length: quarter / 2)]
        var placements: Set<[Tick]> = []
        for seed: UInt64 in 0..<40 {
            let rolled = try XCTUnwrap(NoteDice.rolled(notes, part: .rhythm, seed: seed, context: cMajor,
                                                       step: step, in: clip(notes)))
            let starts = rolled.map(\.start)
            for start in starts {
                XCTAssertEqual(start % step, 0, "seed \(seed): \(start) is off the magnet")
                XCTAssertGreaterThanOrEqual(start, 10, "not before the first note")
            }
            placements.insert(starts)
        }
        XCTAssertGreaterThan(placements.count, 3, "the seed still decides")
    }

    /// A chord moves as one: its notes keep one start.
    func testAChordMovesTogether() throws {
        let notes = [Note(pitch: 60, start: 0, length: quarter / 2), Note(pitch: 64, start: 0, length: quarter / 2),
                     Note(pitch: 67, start: 2 * quarter, length: quarter / 2)]
        for seed: UInt64 in 0..<30 {
            let rolled = try XCTUnwrap(NoteDice.rolled(notes, part: .rhythm, seed: seed, context: cMajor,
                                                       step: quarter / 2, in: clip(notes)))
            XCTAssertEqual(rolled[0].start, rolled[1].start, "seed \(seed)")
            XCTAssertLessThan(rolled[0].start, rolled[2].start)
        }
    }

    /// Both: the rhythm and the pitches change from one seed; a length that would reach past the
    /// clip stops at its end.
    func testBothChangesTimeAndPitchAndKeepsNotesInsideTheClip() throws {
        let long = [Note(pitch: 60, start: 0, length: quarter), Note(pitch: 62, start: 3 * quarter, length: 4 * quarter)]
        let small = clip(long, bars: 1)
        for seed: UInt64 in 0..<30 {
            let rolled = try XCTUnwrap(NoteDice.rolled(long, part: .both, seed: seed, context: cMajor,
                                                       step: quarter, in: small))
            for note in rolled {
                XCTAssertLessThanOrEqual(note.start + note.length, small.length, "seed \(seed)")
                XCTAssertGreaterThan(note.length, 0)
                XCTAssertTrue(cMajor.contains(note.pitch))
            }
        }
    }

    /// Nothing to roll: no notes, no step, fewer steps than starts, or a roll that changes nothing.
    func testNothingToRollGivesNoEdit() {
        let notes = phrase
        XCTAssertNil(NoteDice.rolled([], part: .pitch, seed: 1, context: cMajor, step: quarter, in: clip([])))
        XCTAssertNil(NoteDice.rolled(notes, part: .rhythm, seed: 1, context: cMajor, step: 0, in: clip(notes)))
        let close = [Note(pitch: 60, start: 0, length: 10), Note(pitch: 62, start: 5, length: 5)]
        XCTAssertNil(NoteDice.rolled(close, part: .rhythm, seed: 1, context: cMajor, step: quarter, in: clip(close)),
                     "two starts, one step in their span")
        let lone = [Note(pitch: 60, start: 0, length: quarter)]
        XCTAssertNil(NoteDice.rolled(lone, part: .rhythm, seed: 1, context: cMajor, step: quarter, in: clip(lone)),
                     "one step, one note: nothing moves")
    }
}
