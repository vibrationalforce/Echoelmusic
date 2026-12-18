import Foundation
import XCTest
@testable import EchoelDSP

final class LiveFeedbackGuardTests: XCTestCase {
    func testOneGrowingRoomModeFallsInASimulatedLoop() {
        // A single resonant return, 20 ms per trip. Project the monitor output back onto
        // the mode and feed that into the next trip with +2.3 dB of excess loop gain.
        let rate = 48_000.0
        let cycle = 960
        let mode = (0..<cycle).map { (i: Int) -> Double in sin(2 * Double.pi * Double(i) / 48) }
        var guardDSP = LiveFeedbackGuard(sampleRate: rate)
        var amplitude = 0.02
        var peak = 0.0
        for trip in 0..<18 {
            var returned = 0.0
            for sample in mode {
                let output = guardDSP.process(Float(amplitude * sample))
                returned += Double(output) * sample
            }
            amplitude = 1.3 * 2 * returned / Double(cycle)
            peak = Swift.max(peak, abs(amplitude))
            if trip == 1 { XCTAssertEqual(guardDSP.frequency, 0) }
            if trip == 2 { XCTAssertEqual(guardDSP.frequency, 1_000, accuracy: 1) }
        }
        XCTAssertGreaterThan(peak, 0.04)
        XCTAssertLessThan(peak, 0.08)
        XCTAssertLessThan(abs(amplitude), 0.001)
        XCTAssertGreaterThan(guardDSP.frequency, 0)
        for _ in 0..<115_200 { _ = guardDSP.process(0) }
        XCTAssertEqual(guardDSP.frequency, 0)
    }

    func testOffBinToneGetsOnlyOneBoundedCutAcrossSampleRates() {
        for rate in [44_100.0, 48_000.0, 96_000.0] {
            var guardDSP = LiveFeedbackGuard(sampleRate: rate)
            let hz = 1_733.4
            var dry = 0.0, wet = 0.0
            for i in 0..<Int(rate / 4) {
                let t = Double(i) / rate
                let envelope = Swift.min(0.25, 0.03 * exp(19 * t))
                let input = Float(envelope * sin(2 * Double.pi * hz * t))
                let output = guardDSP.process(input)
                if t > 0.16 {
                    dry += Double(input * input)
                    wet += Double(output * output)
                }
            }
            XCTAssertEqual(guardDSP.frequency, hz, accuracy: 1)
            XCTAssertEqual(10 * log10(wet / dry), -9, accuracy: 0.3)
            for _ in 0..<Int(rate / 100) { _ = guardDSP.bypass(0.1) }
            XCTAssertEqual(guardDSP.frequency, 0)
            XCTAssertEqual(guardDSP.process(0.1), 0.1)
        }
    }

    func testSteadyNotesChordsVibratoAndQuietTonesStayDry() {
        let rate = 48_000.0
        var steady = LiveFeedbackGuard(sampleRate: rate)
        var chord = steady, vibrato = steady, quiet = steady
        for i in 0..<24_000 {
            let time = Double(i) / rate
            let phase = 2 * Double.pi * 440 * time
            let gain = Swift.min(0.3, 0.02 * exp(19 * time))
            let note = Float(0.3 * sin(phase))
            let pair = Float(gain * (sin(phase) + sin(1.5 * phase)))
            let bent = Float(gain * sin(phase + 4 * sin(2 * Double.pi * 5 * time)))
            let distant = Float(0.01 * gain * sin(phase))
            if steady.process(note) != note || chord.process(pair) != pair
                || vibrato.process(bent) != bent || quiet.process(distant) != distant {
                XCTFail("Unwanted cut at frame \(i)")
                return
            }
        }
    }

    func testInvalidRateAndSamplesAreContained() {
        for rate in [Double.nan, .infinity, -1, 0, 48_000] {
            var guardDSP = LiveFeedbackGuard(sampleRate: rate)
            XCTAssertEqual(guardDSP.process(.nan), 0)
            XCTAssertEqual(guardDSP.process(.infinity), 0)
            XCTAssertEqual(guardDSP.process(0.25), 0.25)
            XCTAssertEqual(guardDSP.frequency, 0)
        }
    }
}
