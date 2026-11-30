import Foundation
import XCTest
@testable import EchoelCore

final class ClipNoteOverviewTests: XCTestCase {
    func testChordAndFinalHitHaveRealPositionsAndLengths() {
        let notes = [Note(pitch: 48, start: 0, length: 240), Note(pitch: 72, start: 0, length: 480),
                     Note(pitch: 36, start: 959, length: .max)]
        let picture = ClipNoteOverview(notes: notes, length: 960)
        XCTAssertEqual(picture.marks.count, 3)
        XCTAssertEqual(picture.marks[0].minX, 0)
        XCTAssertEqual(picture.marks[0].width, 0.25)
        XCTAssertEqual(picture.marks[1].width, 0.5)
        XCTAssertLessThan(picture.marks[1].minY, picture.marks[0].minY)
        XCTAssertEqual(picture.marks[2].maxX, 1, accuracy: 1e-10)
    }

    func testSinglePitchIsCenteredAndOutOfClipNotesAreInvisible() {
        let notes = [Note(pitch: 38, start: 0, length: 1), Note(pitch: 60, start: 96, length: 4)]
        let picture = ClipNoteOverview(notes: notes, length: 96)
        XCTAssertEqual(picture.marks.count, 1)
        XCTAssertEqual(picture.marks.first?.midY, 0.5)
        XCTAssertTrue(ClipNoteOverview(notes: notes, length: 0).marks.isEmpty)
        XCTAssertTrue(ClipNoteOverview(notes: [], length: 96).marks.isEmpty)
    }
}
