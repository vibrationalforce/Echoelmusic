import XCTest
@testable import EchoelCore

final class ScoreReadingTests: XCTestCase {
    private func song(_ notes: [Note], device: InstrumentDevice = .synth) -> Project {
        let clip = Clip(name: "Line", length: 7680, notes: notes)
        var track = Track(name: "Line", kind: .instrument, clips: [clip], placements: [Placement(clip: clip.id, start: 0)])
        track.instrument.device = device
        return Project(name: "Song", tracks: [track], context: MusicalContext(root: 0, scale: .minor))
    }

    private func note(_ pitch: Int, _ start: Tick, _ length: Tick) -> Note { Note(pitch: pitch, start: start, length: length) }

    func testABarIsReadAloudAsItIsWritten() throws {
        let score = try Score(song([note(72, 0, 320), note(75, 320, 640), note(75, 960, 1440), note(79, 960, 1440), note(72, 2880, 1920)]))
        XCTAssertEqual(score.spoken(bar: 0, part: 0),
                       "Bar 1, 4/4. C5 triplet eighth, E♭5 triplet quarter, E♭5 and G5 dotted quarter, eighth rest, C5 quarter, tied.")
        XCTAssertEqual(score.spoken(bar: 1, part: 0), "Bar 2. C5 quarter, quarter rest, half rest.")
        XCTAssertEqual(score.spoken(bar: 9, part: 0), "")
        let drums = try Score(song([note(38, 3840, 40), note(42, 3840, 40)], device: .drums))
        XCTAssertEqual(drums.spoken(bar: 0, part: 0), "Bar 1, 4/4. rest.")
        XCTAssertEqual(drums.spoken(bar: 1, part: 0), "Bar 2. Snare Drum and Closed Hi-Hat quarter, quarter rest, half rest.")
    }

    func testAFingerFindsTheNearestHeadAndNothingFarAway() throws {
        let project = song([note(72, 0, 960), note(74, 960, 960)])
        let pages = try ScorePages(Score(project), of: project)
        let second = try XCTUnwrap(pages.pages[0].heads.last)
        XCTAssertEqual(second.note, project.tracks[0].clips[0].notes[1].id)
        XCTAssertEqual(pages.pages[0].head(nearX: second.x + 4, y: second.y - 5, within: 22), second)
        XCTAssertNil(pages.pages[0].head(nearX: second.x, y: second.y + 80, within: 22))
        XCTAssertNil(pages.pages[0].head(nearX: .nan, y: 0, within: 22))
        let bars = pages.pages[0].bars(of: try Score(project))
        XCTAssertEqual(bars.map(\.bar), [0])
        XCTAssertTrue(bars[0].x <= second.x && second.x <= bars[0].x + bars[0].width)
    }

    func testEveryNamedTranspositionCanBeStored() {
        for choice in PartNotation.transpositions { XCTAssertNil(PartNotation(transposition: choice.semitones).problem) }
        XCTAssertEqual(Set(PartNotation.transpositions.map(\.semitones)).count, PartNotation.transpositions.count)
    }
}
