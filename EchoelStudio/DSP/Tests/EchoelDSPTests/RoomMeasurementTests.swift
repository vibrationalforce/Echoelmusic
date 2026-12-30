import Foundation
import XCTest
@testable import EchoelDSP

final class RoomMeasurementTests: XCTestCase {
    private let rate = 48_000.0
    private let flatMic = "* Sens Factor = -0.5dB\r\n20 0 0\r\n20000 0 0"

    private func capture(gain: Double = 0, lag: Double = 0.5) -> [Float] {
        let probe = RoomMeasurement.sweep(sampleRate: rate)
        var bell = Biquad.make(.bell, hz: 160, gain: gain, q: 4, sampleRate: rate)
        var result = [Float](repeating: 0, count: Int(4.25 * rate))
        for index in probe.indices {
            result[index + Int(lag * rate)] = bell.process(probe[index])
        }
        return result
    }

    func testSweepBoundsAndSilence() {
        for sampleRate in [32_000.0, 44_100, 48_000, 96_000, 192_000] {
            let probe = RoomMeasurement.sweep(sampleRate: sampleRate)
            XCTAssertEqual(probe.count, Int(sampleRate * 3.5))
            XCTAssertTrue(probe.allSatisfy { abs($0) <= 0.015 })
            XCTAssertTrue(probe.contains { $0 > 0.014 })
            XCTAssertTrue(probe.prefix(Int(sampleRate / 4)).allSatisfy { $0 == 0 })
            XCTAssertTrue(probe.suffix(Int(sampleRate / 4)).allSatisfy { $0 == 0 })
        }
        XCTAssertTrue(RoomMeasurement.sweep(sampleRate: .infinity).isEmpty)
        XCTAssertTrue(RoomMeasurement.sweep(sampleRate: .nan).isEmpty)
    }

    func testLateInvertedFlatSignalHasNoCuts() throws {
        let recording = capture().map { $0 * -0.2 }
        let response = try RoomMeasurement.analyze(recording, sampleRate: rate, calibration: nil)
        XCTAssertFalse(response.calibrated)
        XCTAssertGreaterThan(response.snrDB, 18)
        XCTAssertTrue(response.levelsDB.allSatisfy { abs($0) < 0.1 })
        XCTAssertTrue(RoomMeasurement.corrections([response]).isEmpty)
    }

    func testCommonPeaksAreCutAndNullsAreNeverBoosted() throws {
        let a = try RoomMeasurement.analyze(capture(gain: 12), sampleRate: rate, calibration: flatMic)
        let b = try RoomMeasurement.analyze(capture(gain: 10, lag: 0), sampleRate: rate, calibration: flatMic)
        let dip = try RoomMeasurement.analyze(capture(gain: -12), sampleRate: rate, calibration: flatMic)
        let unknown = try RoomMeasurement.analyze(capture(gain: 12), sampleRate: rate, calibration: nil)
        let cuts = RoomMeasurement.corrections([a, b])
        XCTAssertEqual(cuts.count, 1)
        let peak = try XCTUnwrap(cuts.first)
        XCTAssertEqual(peak.hz, 160, accuracy: 1)
        XCTAssertTrue((-6.0 ..< -3.0).contains(peak.gainDB))
        XCTAssertEqual(RoomMeasurement.corrections([a]).first?.gainDB, -3)
        XCTAssertEqual(RoomMeasurement.corrections([a, a]).first?.gainDB, -3)
        XCTAssertEqual(RoomMeasurement.corrections([unknown, unknown]).first?.gainDB, -3)
        XCTAssertTrue(RoomMeasurement.corrections([a, unknown]).isEmpty)
        XCTAssertTrue(RoomMeasurement.corrections([a, b, dip]).isEmpty)
        XCTAssertTrue(RoomMeasurement.corrections([dip]).isEmpty)
        XCTAssertTrue(RoomMeasurement.corrections([]).isEmpty)
    }

    func testCalibrationSubtractsTheMicrophoneResponseAndRejectsBadCurves() throws {
        let recording = capture()
        let file = "# Relative response\n40 0\n80 0\n160 4\n320 0\n1280 0"
        let response = try RoomMeasurement.analyze(recording, sampleRate: rate, calibration: file)
        XCTAssertTrue(response.calibrated)
        let index = try XCTUnwrap(response.frequencies.firstIndex(where: { abs($0 - 160) < 0.01 }))
        XCTAssertEqual(response.levelsDB[index], -4, accuracy: 0.1)
        XCTAssertEqual(response.levelsDB[index - 6], -2, accuracy: 0.1)
        for invalid in ["", "20 0", "50 0\n20000 0", "20 0\n20 1\n20000 0", "20 nan\n20000 0",
                        "20 0\n160 2\n80 0\n20000 0", "20 0\n20000 0 inf"] {
            XCTAssertThrowsError(try RoomMeasurement.analyze(recording, sampleRate: rate, calibration: invalid))
        }
    }

    func testSilenceClippingShortCapturesNoiseAndUnrelatedToneAreRefused() {
        var samples = [Float](repeating: 0, count: Int(4.25 * rate))
        XCTAssertThrowsError(try RoomMeasurement.analyze(samples, sampleRate: rate, calibration: nil))
        XCTAssertThrowsError(try RoomMeasurement.analyze([], sampleRate: .nan, calibration: nil))
        XCTAssertThrowsError(try RoomMeasurement.analyze(RoomMeasurement.sweep(sampleRate: rate),
                                                       sampleRate: rate, calibration: nil))
        for index in samples.indices {
            samples[index] = Float(0.1 * sin(2 * Double.pi * 160 * Double(index) / rate))
        }
        XCTAssertThrowsError(try RoomMeasurement.analyze(samples, sampleRate: rate, calibration: nil))
        for index in 0..<12_000 { samples[index] = 0 }
        XCTAssertThrowsError(try RoomMeasurement.analyze(samples, sampleRate: rate, calibration: nil))
        samples = capture()
        for bad in [Float.nan, Float.infinity, 1, -1] {
            samples[20_000] = bad
            XCTAssertThrowsError(try RoomMeasurement.analyze(samples, sampleRate: rate, calibration: nil))
        }
    }
}
