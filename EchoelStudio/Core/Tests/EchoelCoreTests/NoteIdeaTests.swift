import XCTest
@testable import EchoelCore

/// Again in the note editor's Idea menu belongs to the notes the idea was rolled on.
final class NoteIdeaTests: XCTestCase {
    private let quarter = MusicalTime.ticksPerQuarter

    private func notes() -> [Note] {
        [Note(pitch: 60, start: 0, length: quarter / 2), Note(pitch: 64, start: quarter, length: quarter / 2),
         Note(pitch: 67, start: 2 * quarter, length: quarter / 2)]
    }

    private func rolledIdea(on chosen: [Note], in clip: inout Clip) throws -> NoteIdea {
        var idea = NoteIdea(part: .pitch, seed: 3, original: chosen, undoKey: "k")
        let rolled = try XCTUnwrap(NoteDice.rolled(chosen, part: .pitch, seed: 3, context: MusicalContext(root: 0, scale: .major),
                                                   step: quarter / 2, in: clip))
        idea.result = rolled
        for note in rolled {
            if let at = clip.notes.firstIndex(where: { $0.id == note.id }) { clip.notes[at] = note }
        }
        return idea
    }

    func testAgainStandsForTheSameChoiceAndNotForAnotherOne() throws {
        let all = notes()
        var clip = Clip(name: "Notes", length: 8 * quarter, notes: all)
        let chosen = Array(all[0..<2])
        let idea = try rolledIdea(on: chosen, in: &clip)
        XCTAssertTrue(idea.stands(in: clip, selection: chosen), "the notes it was rolled on")
        XCTAssertTrue(idea.stands(in: clip, selection: Array(chosen.reversed())), "the order of the choice does not matter")
        XCTAssertFalse(idea.stands(in: clip, selection: [all[2]]), "another note chosen")
        XCTAssertFalse(idea.stands(in: clip, selection: Array(all)), "a wider choice")
        XCTAssertFalse(idea.stands(in: clip, selection: []), "nothing chosen")
    }

    func testAgainFallsAwayWhenTheClipChanged() throws {
        let all = notes()
        var clip = Clip(name: "Notes", length: 8 * quarter, notes: all)
        let idea = try rolledIdea(on: all, in: &clip)
        XCTAssertTrue(idea.stands(in: clip, selection: all))
        clip.notes[0].pitch += 1
        XCTAssertFalse(idea.stands(in: clip, selection: all), "an edit after the roll")
        XCTAssertFalse(NoteIdea(part: .pitch, seed: 1, original: all, undoKey: "k").stands(in: clip, selection: all), "nothing rolled yet")
    }
}
