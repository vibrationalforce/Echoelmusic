import Foundation
import XCTest
@testable import EchoelCore

final class PerformanceTuningTests: XCTestCase {
    private let proposal = #"{"kind":"echoel.tuning.v1","tuning":"edo24","concertPitch":432.12,"mapping":"degrees","adaptive":true,"jam":false}"#

    func testReadAcceptsOnlyTheLocalProposalAndRoundTrips() throws {
        let request = try TuningRequest.read(Data(proposal.utf8))
        XCTAssertEqual(request, try TuningRequest(tuning: "edo24", concertPitch: 432.12, adaptive: true))
        let encoded = try JSONEncoder().encode(request)
        XCTAssertEqual(try TuningRequest.read(encoded), request)
        XCTAssertEqual(try PerformanceTuning(request).request, request)
        let extra = proposal.dropLast() + #","device":"microphone"}"#
        let duplicate = proposal.dropLast() + #","jam":true}"#
        for text in [String(extra), String(duplicate),
                     proposal.replacingOccurrences(of: "v1", with: "v2"),
                     proposal.replacingOccurrences(of: "432.12", with: "432.123"),
                     proposal.replacingOccurrences(of: "edo24", with: "unknown"),
                     proposal.replacingOccurrences(of: "degrees", with: "auto"),
                     proposal.replacingOccurrences(of: "jam", with: #"\u006aam"#),
                     String(repeating: " ", count: EchoelAIWire.maximumRequestBytes) + proposal] {
            XCTAssertThrowsError(try TuningRequest.read(Data(text.utf8)))
        }
        for hz in [Double.nan, .infinity, 399.99, 480.01] {
            XCTAssertThrowsError(try TuningRequest(tuning: "edo12", concertPitch: hz))
        }
    }

    func testEveryDegreeIsReachedWhileKeysKeepTwelvePositions() throws {
        for n in [12, 19, 24, 31] {
            let name = "edo\(n)"
            let linear = try PerformanceTuning(TuningRequest(tuning: name, concertPitch: 440, mapping: .degrees))
            let keys = try PerformanceTuning(TuningRequest(tuning: name, concertPitch: 440, mapping: .keys))
            for step in -n...n {
                let actual = try XCTUnwrap(linear.pitch(key: 69 + step))
                XCTAssertEqual(actual, 69 + 12 * Double(step) / Double(n), accuracy: 1e-10)
            }
            let legacy = MusicalContext(root: 9, tuning: name).centsTable()
            for key in 57...81 {
                let expected = Double(key) + legacy[key % 12] / 100
                XCTAssertEqual(try XCTUnwrap(keys.pitch(key: key)), expected, accuracy: 1e-10)
            }
        }
    }

    func testAdaptiveThirdUsesTheHeldPitchButLeavesQuarterTonesAlone() throws {
        let tuning = try PerformanceTuning(TuningRequest(tuning: "edo24", concertPitch: 440, adaptive: true))
        let root = try XCTUnwrap(tuning.pitch(key: 69))
        let third = try XCTUnwrap(tuning.pitch(key: 77, anchor: root))
        XCTAssertEqual(440 * exp2((third - 69) / 12), 550, accuracy: 1e-8)
        XCTAssertEqual(try XCTUnwrap(tuning.pitch(key: 70, anchor: root)), 69.5, accuracy: 1e-10)
        XCTAssertEqual(try XCTUnwrap(tuning.pitch(key: 68, anchor: root)), 68.5, accuracy: 1e-10)
        XCTAssertEqual(try XCTUnwrap(tuning.pitch(key: 77)), 73, accuracy: 1e-10)
        XCTAssertEqual(tuning.pitch(key: 77, anchor: .nan), tuning.pitch(key: 77))
        let fixed = try PerformanceTuning(TuningRequest(tuning: "edo24", concertPitch: 440))
        XCTAssertEqual(fixed.pitch(key: 77, anchor: root), fixed.pitch(key: 77))
    }

    func testSparseKBMAndRangeStaySilentEvenWithAnAnchor() throws {
        let scale = try TuningFile(system: .equalTemperament)
        let map = "4\n61\n81\n69\n69\n440.0\n4\n0\nx\n2\n3"
        let file = try TuningFile(scl: scale.scl, kbm: map)
        let tuning = try PerformanceTuning(importing: file, adaptive: true)
        XCTAssertNil(tuning.request)
        for key in [Int.min, -1, 60, 66, 70, 74, 82, 128, Int.max] {
            XCTAssertNil(tuning.pitch(key: key, anchor: 69))
        }
        XCTAssertEqual(try XCTUnwrap(tuning.pitch(key: 71)), 71, accuracy: 1e-10)
    }

    func testTritaveUsesItsOwnPeriodAndRejectsOctaveOnlyModes() throws {
        let tuning = try PerformanceTuning(TuningRequest(tuning: "bohlen-pierce", concertPitch: 440))
        let next = try XCTUnwrap(tuning.pitch(key: 82))
        XCTAssertEqual(440 * exp2((next - 69) / 12), 1320, accuracy: 1e-8)
        XCTAssertThrowsError(try TuningRequest(tuning: "bohlen-pierce", concertPitch: 440, mapping: .keys))
        XCTAssertThrowsError(try TuningRequest(tuning: "bohlen-pierce", concertPitch: 440, adaptive: true))
        XCTAssertThrowsError(try PerformanceTuning(importing: tuning.file, adaptive: true))
    }

    func testOnlyPitchedBuiltInsCanPlayDegrees() {
        XCTAssertTrue(InstrumentSettings(device: .synth).canPlayDegrees)
        var sampler = InstrumentSettings(device: .sampler)
        XCTAssertTrue(sampler.canPlayDegrees)
        sampler.slices = [SampleSlice(start: 0), SampleSlice(start: 100)]
        XCTAssertFalse(sampler.canPlayDegrees)
        XCTAssertFalse(InstrumentSettings(device: .drums).canPlayDegrees)
        XCTAssertFalse(InstrumentSettings(device: .plugin).canPlayDegrees)
    }
}
