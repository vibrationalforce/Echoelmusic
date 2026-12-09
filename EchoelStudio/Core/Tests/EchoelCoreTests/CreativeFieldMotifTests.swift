import XCTest
@testable import EchoelCore

final class CreativeFieldMotifTests: XCTestCase {
    private let chords = [[0,4,7], [5,9,0], [7,11,2], [0,4,7]]
    private let scale = [0,2,4,5,7,9,11]
    func testKeepsRhythmHarmonyAndConvergesDeterministically() throws {
        let phrase = try XCTUnwrap(CreativePhrase.make(chords: chords, scale: scale, meter: .common, seed: 2, feel: .driving))
        let result = try XCTUnwrap(CreativeFieldMotif.refine(phrase.melody, chords: chords, scale: scale, meter: .common, seed: 17, targetInterval: 5))
        XCTAssertEqual(result, CreativeFieldMotif.refine(phrase.melody, chords: chords, scale: scale, meter: .common, seed: 17, targetInterval: 5))
        XCTAssertEqual(result.evaluations, 17)
        XCTAssertEqual(result.notes.map(\.start), phrase.melody.map(\.start))
        XCTAssertEqual(result.notes.map(\.length), phrase.melody.map(\.length))
        XCTAssertEqual(result.notes.map(\.velocity), phrase.melody.map(\.velocity))
        XCTAssertTrue(zip(result.errors, result.errors.dropFirst()).allSatisfy { $0 >= $1 })
        XCTAssertLessThan(try XCTUnwrap(result.errors.last), try XCTUnwrap(result.errors.first))
        for note in result.notes {
            XCTAssertTrue(scale.contains(note.pitch % 12))
            if note.start % 3840 == 0 { XCTAssertTrue(chords[Int(note.start/3840)].contains(note.pitch % 12)) }
        }
    }
    func testRejectsUnvalidatedNotesAndTargets() throws {
        let phrase = try XCTUnwrap(CreativePhrase.make(chords: chords, scale: scale, meter: .common, seed: 0, feel: .balanced))
        for target in [Double.nan, .infinity, -1, 13] {
            XCTAssertNil(CreativeFieldMotif.refine(phrase.melody, chords: chords, scale: scale, meter: .common, seed: 0, targetInterval: target))
        }
        XCTAssertNil(CreativeFieldMotif.refine(phrase.melody.reversed(), chords: chords, scale: scale, meter: .common, seed: 0, targetInterval: 5))
        XCTAssertNil(CreativeFieldMotif.refine(phrase.melody, chords: chords, scale: scale, meter: .init(4,0), seed: 0, targetInterval: 5))
    }
    func testAllValidMetersAndFeelsPreserveNoteBoundaries() throws {
        for meter in [TimeSignature(1,32), .init(7,8), .init(5,4), .init(32,1)] {
            for feel in CreativePhrase.Feel.allCases {
                let phrase = try XCTUnwrap(CreativePhrase.make(chords: chords, scale: scale, meter: meter, seed: .max, feel: feel))
                let result = try XCTUnwrap(CreativeFieldMotif.refine(phrase.melody, chords: chords, scale: scale, meter: meter, seed: .max, targetInterval: 4))
                XCTAssertEqual(result.notes.count, phrase.melody.count)
                XCTAssertTrue(result.notes.allSatisfy { $0.start + $0.length <= phrase.length })
                XCTAssertTrue(zip(result.errors, result.errors.dropFirst()).allSatisfy { $0 >= $1 })
            }
        }
    }
}
