import Foundation
import XCTest
@testable import EchoelCore

final class TuningFileTests: XCTestCase {
    private let third = "! test\r\nThirds\r\n3\r\n5/4 E\r\n700.0 cents\r\n2\r\n"

    func testRatiosPeriodsAndNegativeDegrees() throws {
        let scale = try TuningFile(scl: third)
        XCTAssertEqual(scale.system.degreesCents.count, 3)
        XCTAssertEqual(try XCTUnwrap(scale.frequency(midi: 70)), 550, accuracy: 1e-8)
        XCTAssertEqual(try XCTUnwrap(scale.frequency(midi: 67)), 275, accuracy: 1e-8)
        XCTAssertEqual(try XCTUnwrap(scale.frequency(degree: -3)), 220, accuracy: 1e-8)
        XCTAssertNil(scale.frequency(midi: -1))
        XCTAssertNil(scale.frequency(midi: 128))
        XCTAssertNil(scale.frequency(degree: .min))
        XCTAssertNil(scale.frequency(degree: .max))
        let tritave = try TuningFile(system: TuningSystem.named("bohlen-pierce"))
        XCTAssertEqual(try XCTUnwrap(tritave.frequency(midi: 82)), 1320, accuracy: 1e-8)
        let emptyName = try TuningFile(scl: "\n1\n2/1")
        XCTAssertEqual(emptyName.frequency(midi: 70), 880)
    }

    func testKBMHolesPartialRangeNegativeDegreesAndNonzeroReference() throws {
        let map = "! map\n4\n50\n86\n60\n62\n500\n3\n0\nx\n1\n2"
        let scale = try TuningFile(scl: third, kbm: map)
        XCTAssertEqual(scale.middleNote, 60)
        XCTAssertEqual(scale.referenceNote, 62)
        XCTAssertEqual(scale.referenceHz, 500)
        XCTAssertNil(scale.degree(midi: 57))
        XCTAssertNil(scale.frequency(midi: 61))
        XCTAssertNil(scale.frequency(midi: 87))
        XCTAssertEqual(scale.degree(midi: 58), -2)
        XCTAssertEqual(try XCTUnwrap(scale.frequency(midi: 58)), 250, accuracy: 1e-8)
        XCTAssertEqual(try XCTUnwrap(scale.frequency(degree: 0)), 400, accuracy: 1e-8)
        XCTAssertNil(scale.ascl)
        let read = try TuningFile(scl: scale.scl, kbm: scale.kbm)
        for key in 0...127 { XCTAssertEqual(scale.frequency(midi: key), read.frequency(midi: key)) }
        let linear = try TuningFile(scl: third, kbm: "0\n0\n127\n60\n69\n400.0\n0")
        XCTAssertEqual(linear.frequency(midi: 60), 50)
    }

    func testBuiltInsRoundTripIndependentlyOfConcertPitch() throws {
        for system in TuningSystem.library {
            let origin = try TuningFile(system: system, referenceHz: 431.123, referenceNote: 63)
            let read = try TuningFile(scl: origin.scl, kbm: origin.kbm)
            let ableton = try TuningFile(scl: XCTUnwrap(origin.ascl))
            for key in 0...127 {
                let hz = try XCTUnwrap(origin.frequency(midi: key))
                let precision = max(1e-9, hz * 1e-10)
                XCTAssertEqual(try XCTUnwrap(read.frequency(midi: key)), hz, accuracy: precision)
                if hz <= 21_000 {
                    XCTAssertEqual(try XCTUnwrap(ableton.frequency(midi: key)), hz, accuracy: precision)
                } else {
                    XCTAssertNil(ableton.frequency(midi: key))
                }
            }
        }
    }

    func testAbletonRangeAndMIDIAnchor() throws {
        let file = try TuningFile(system: TuningSystem.named("edo24"))
        let text = file.scl + "! @ABL REFERENCE_PITCH 4 0 432.0\n! @ABL NOTE_RANGE_BY_INDEX 1 3 4 1\n"
        let anchor = try TuningFile(scaleData: Data(text.utf8))
        XCTAssertEqual(anchor.frequency(midi: 69), 432)
        XCTAssertEqual(try XCTUnwrap(anchor.frequency(midi: 70)), 432 * exp2(1 / 24.0), accuracy: 1e-8)
        XCTAssertNil(anchor.frequency(midi: 71))
        let band = try TuningFile(scl: third + "! @ABL REFERENCE_PITCH 4 1 550\n! @ABL NOTE_RANGE_BY_FREQUENCY 440 550\n")
        XCTAssertEqual(try XCTUnwrap(band.frequency(midi: 0)), 440, accuracy: 1e-8)
        XCTAssertEqual(try XCTUnwrap(band.frequency(midi: 1)), 550, accuracy: 1e-8)
        XCTAssertNil(band.frequency(midi: 2))
        let conventional = try TuningFile(system: .equalTemperament)
        let automatic = try TuningFile(scl: conventional.scl + "! @ABL REFERENCE_PITCH 4 9 440.0\n")
        XCTAssertEqual(automatic.frequency(midi: 69), 440)
        XCTAssertEqual(automatic.frequency(midi: 57), 220)
    }

    func testAnnotationsSurviveConversionAndStayInert() throws {
        let file = try TuningFile(scl: third + "! @ABL SOURCE Studio Test\n! @ABL NOTE_NAMES A B C")
        XCTAssertTrue(file.scl.contains("! SOURCE Studio Test"))
        XCTAssertTrue(try XCTUnwrap(file.ascl).contains("! @ABL SOURCE Studio Test"))
        let map = "! Origin of keyboard map\n" + file.kbm
        let separate = try TuningFile(scl: file.scl, kbm: map)
        XCTAssertTrue(separate.kbm.contains("! Origin of keyboard map"))
        XCTAssertThrowsError(try TuningFile(scl: XCTUnwrap(file.ascl), kbm: map))
    }

    func testInvalidFilesFailBeforePlayback() throws {
        for bad in ["", "X\n0", "X\n1\n0/1", "X\n2\n3/2\n1/1", "X\n1\n2/-1",
                    "X\n1\n3/0", "X\n1\n1/2/3", "X\n2\n3/2", "X\n1\n2\n3", "X\n1\n1.0e999",
                    "X\n9999999999999999999", String(repeating: "!", count: 131_073)] {
            XCTAssertThrowsError(try TuningFile(scl: bad))
        }
        for bad in ["1\n0\n127\n60\n60\n440\n1\nx", "1\n0\n127\n60\n60\ninf\n1\n0",
                    "0\n0\n128\n60\n60\n440\n0", "0\n0\n127\n60\n60\n440\n0\n2",
                    "1\n0\n127\n60\n60\n440\n1\n9223372036854775807"] {
            XCTAssertThrowsError(try TuningFile(scl: third, kbm: bad))
        }
        let reference = "! @ABL REFERENCE_PITCH 3 1 440\n"
        for bad in ["! @ABL REFERENCE_PITCH 0 3 440", "! @ABL REFERENCE_PITCH 1 0 nan",
                    "! @ABL NOTE_RANGE_BY_INDEX 0 0", reference + reference,
                    reference + "! @ABL NOTE_RANGE_BY_FREQUENCY 30\n! @ABL NOTE_RANGE_BY_INDEX 0 0",
                    reference + "! @ABL NOTE_RANGE_BY_INDEX 4 0 3 1"] {
            XCTAssertThrowsError(try TuningFile(scl: third + bad))
        }
        XCTAssertThrowsError(try TuningFile(system: .equalTemperament, referenceHz: .nan))
        XCTAssertThrowsError(try TuningFile(system: .equalTemperament, referenceNote: Int.min))
        let latin = Data([0xC4, 10, 49, 10, 50, 10])
        XCTAssertEqual(try TuningFile(scaleData: latin).system.name, "Ä")
        XCTAssertThrowsError(try TuningFile(scaleData: latin + Data(reference.utf8)))
    }
}
