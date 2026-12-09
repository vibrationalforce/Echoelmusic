import XCTest
@testable import EchoelCore

final class CreativePhraseTests: XCTestCase {
    private let chords = [[0, 4, 7], [5, 9, 0], [9, 0, 4], [7, 11, 2]]
    private let scale = [0, 2, 4, 5, 7, 9, 11]

    func testEveryMeterAndFeelProducesBoundedEditableNotesAndBassFollowsKick() throws {
        for numerator in 1...32 {
            for denominator in [1, 2, 4, 8, 16, 32] {
                let meter = TimeSignature(numerator, denominator)
                let bar = MusicalTime.ticksPerBar(meter)
                for feel in CreativePhrase.Feel.allCases {
                    let p = try XCTUnwrap(CreativePhrase.make(chords: chords, scale: scale, meter: meter, seed: 13, feel: feel))
                    XCTAssertEqual(p.length, 4 * bar)
                    let kicks = p.drums.filter { $0.pitch == 36 }
                    XCTAssertEqual(p.bass.map(\.start), kicks.map(\.start))
                    XCTAssertEqual(p.bass.map(\.velocity), kicks.map(\.velocity))
                    for event in p.bass + p.melody + p.drums {
                        XCTAssertTrue((0...127).contains(event.pitch))
                        XCTAssertTrue((1...127).contains(event.velocity))
                        XCTAssertGreaterThan(event.length, 0)
                        XCTAssertGreaterThanOrEqual(event.start, 0)
                        XCTAssertLessThanOrEqual(event.start + event.length, p.length)
                        XCTAssertEqual(event.start / bar, (event.start + event.length - 1) / bar)
                    }
                    for event in p.melody {
                        XCTAssertTrue(scale.contains(event.pitch % 12))
                        if event.start % bar == 0 { XCTAssertTrue(chords[Int(event.start / bar)].contains(event.pitch % 12)) }
                    }
                    for (left, right) in zip(p.melody, p.melody.dropFirst()) {
                        XCTAssertLessThanOrEqual(left.start + left.length, right.start)
                    }
                }
            }
        }
    }

    func testSeedsAndFeelsAreDeterministicAndMusicallyDifferent() throws {
        func make(_ seed: UInt64, _ feel: CreativePhrase.Feel) throws -> CreativePhrase.Parts {
            try XCTUnwrap(CreativePhrase.make(chords: chords, scale: scale, meter: .common, seed: seed, feel: feel))
        }
        XCTAssertEqual(try make(.max, .driving), try make(.max, .driving))
        XCTAssertNotEqual(try make(1, .driving).melody, try make(2, .driving).melody)
        XCTAssertLessThan(try make(1, .sparse).drums.count, try make(1, .balanced).drums.count)
        XCTAssertLessThan(try make(1, .balanced).drums.count, try make(1, .driving).drums.count)
    }

    func testInvalidAndOversizedInputsAreRejected() {
        XCTAssertNil(CreativePhrase.make(chords: chords, scale: scale, meter: TimeSignature(4, 0), seed: 0, feel: .balanced))
        XCTAssertNil(CreativePhrase.make(chords: [[]], scale: scale, meter: .common, seed: 0, feel: .balanced))
        XCTAssertNil(CreativePhrase.make(chords: [[1]], scale: scale, meter: .common, seed: 0, feel: .balanced))
        XCTAssertNil(CreativePhrase.make(chords: Array(repeating: [0], count: 17), scale: scale, meter: .common, seed: 0, feel: .balanced))
        XCTAssertNil(CreativePhrase.make(chords: chords, scale: [Int.max], meter: .common, seed: 0, feel: .balanced))
    }

    func testMaximumPhraseAndSinglePitchClassRemainBounded() throws {
        let p = try XCTUnwrap(CreativePhrase.make(chords: Array(repeating: [0], count: 16), scale: [0],
                                                 meter: TimeSignature(32, 1), seed: .max, feel: .driving))
        XCTAssertEqual(p.bass.count, 512)
        XCTAssertLessThanOrEqual(p.melody.count, 1024)
        XCTAssertLessThanOrEqual(p.drums.count, 2048)
        XCTAssertTrue(p.melody.allSatisfy { $0.pitch % 12 == 0 })
    }
}
