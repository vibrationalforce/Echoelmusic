import Foundation
import XCTest
@testable import EchoelDSP

final class LoudnessMeterTests: XCTestCase {
    func testFinalInterSamplePeakDoesNotDependOnPaddingOrAPreviousRead() {
        for left in [true, false] {
            var meter = LoudnessMeter(sampleRate: 48_000)
            let sound: [Float] = [0.5, 0.5]
            let silence = [Float](repeating: 0, count: 12)
            meter.process(left: left ? sound : silence, right: left ? silence : sound, count: 2)
            let atEnd = meter.truePeak
            XCTAssertEqual(atEnd, -4.02, accuracy: 0.1)
            XCTAssertEqual(meter.truePeak, atEnd)
            meter.process(left: silence, right: silence, count: silence.count)
            XCTAssertEqual(meter.truePeak, atEnd, accuracy: 1e-6)
        }

        // Reading an unfinished stream must not insert actual silence.
        var chunked = LoudnessMeter(sampleRate: 48_000)
        var whole = LoudnessMeter(sampleRate: 48_000)
        let pair: [Float] = [0.5, 0.5]
        for _ in 0..<4 {
            chunked.process(left: pair, right: pair, count: 2)
            _ = chunked.truePeak
        }
        let eight = [Float](repeating: 0.5, count: 8)
        whole.process(left: eight, right: eight, count: 8)
        XCTAssertEqual(chunked.truePeak, whole.truePeak, accuracy: 1e-6)
    }

    private let rate = 48_000.0

    private func measure(seconds: Double, rate: Double = 48_000, _ sample: (Int) -> (Float, Float)) -> LoudnessMeter {
        var meter = LoudnessMeter(sampleRate: rate)
        let frames = Int(seconds * rate)
        var left = [Float](repeating: 0, count: 1_000), right = left
        var done = 0
        while done < frames {
            let n = Swift.min(1_000, frames - done)
            for i in 0..<n { (left[i], right[i]) = sample(done + i) }
            left.withUnsafeBufferPointer { l in
                right.withUnsafeBufferPointer { r in
                    guard let lp = l.baseAddress, let rp = r.baseAddress else { return }
                    meter.process(left: lp, right: rp, count: n)
                }
            }
            done += n
        }
        return meter
    }

    private func sine(amplitude: Float, frequency: Double, rate: Double = 48_000) -> (Int) -> (Float, Float) {
        { i in
            let value = amplitude * Float(sin(2 * Double.pi * frequency * Double(i) / rate))
            return (value, value)
        }
    }

    /// EBU Tech 3341 case 1: a stereo 1 kHz sine at −23 dBFS reads −23 LUFS.
    func testAStereoSineAtMinus23DBFSReadsMinus23LUFS() {
        let meter = measure(seconds: 10, sine(amplitude: Float(pow(10, -23.0 / 20)), frequency: 1_000))
        XCTAssertEqual(meter.integratedLoudness, -23, accuracy: 0.1)
    }

    func testTheReadingHoldsAtAnotherSampleRate() {
        let meter = measure(seconds: 10, rate: 44_100,
                            sine(amplitude: Float(pow(10, -23.0 / 20)), frequency: 1_000, rate: 44_100))
        XCTAssertEqual(meter.integratedLoudness, -23, accuracy: 0.1)
    }

    /// EBU Tech 3341 case 3 shape: quiet passages below the relative gate do not pull the
    /// reading down.
    func testTheRelativeGateIgnoresQuietPassages() {
        let loud = sine(amplitude: Float(pow(10, -20.0 / 20)), frequency: 1_000)
        let quiet = sine(amplitude: Float(pow(10, -40.0 / 20)), frequency: 1_000)
        let meter = measure(seconds: 20) { i in i < 480_000 ? quiet(i) : loud(i) }
        XCTAssertEqual(meter.integratedLoudness, -20, accuracy: 0.2)
    }

    func testSilenceHasNoLoudnessAndNoPeak() {
        let meter = measure(seconds: 2) { _ in (0, 0) }
        XCTAssertEqual(meter.integratedLoudness, LoudnessMeter.silent)
        XCTAssertEqual(meter.truePeak, LoudnessMeter.silent)
    }

    func testTheTruePeakFindsThePeakBetweenSamples() {
        // A quarter-rate sine at 45° lands every sample at ±0.707 of its true peak.
        let meter = measure(seconds: 1) { i in
            let value = Float(sin(Double.pi / 2 * Double(i) + Double.pi / 4))
            return (value * 0.5, 0)
        }
        XCTAssertEqual(meter.truePeak, 20 * Foundation.log10(0.5), accuracy: 0.3)
    }

    /// A stereo 1 kHz sine whose level in dBFS changes at the given seconds, as in EBU Tech 3342.
    private func steps(_ levels: [(Double, Double)], rate: Double) -> (Int) -> (Float, Float) {
        var bounds: [(end: Int, amplitude: Float)] = []
        var end = 0
        for level in levels {
            end += Int(level.1 * rate)
            bounds.append((end: end, amplitude: Float(pow(10, level.0 / 20))))
        }
        let table = bounds
        return { (index: Int) -> (Float, Float) in
            let amplitude = table.first(where: { index < $0.end })?.amplitude ?? 0
            let phase = 2 * Double.pi * 1_000 * Double(index) / rate
            let value = amplitude * Float(sin(phase))
            return (value, value)
        }
    }

    /// EBU Tech 3342 test cases 1 to 4: the loudness range of level steps reads 10, 5, 20 and
    /// 15 LU within the standard's ±1 LU.
    func testTheLoudnessRangeReadsTheFourEBUTech3342Steps() throws {
        let rate = 16_000.0
        let cases: [([(Double, Double)], Double)] = [
            ([(-20, 20), (-30, 20)], 10),
            ([(-20, 20), (-15, 20)], 5),
            ([(-40, 20), (-20, 20)], 20),
            ([(-50, 20), (-35, 20), (-20, 20), (-35, 20), (-50, 20)], 15),
        ]
        for item in cases {
            let levels: [(Double, Double)] = item.0
            let seconds = levels.reduce(0.0) { (sum: Double, level: (Double, Double)) -> Double in sum + level.1 }
            let meter = measure(seconds: seconds, rate: rate, steps(levels, rate: rate))
            let range = try XCTUnwrap(meter.loudnessRange)
            XCTAssertEqual(range, item.1, accuracy: 1, "levels \(levels.map { $0.0 })")
        }
    }

    /// One value every 100 ms: momentary from the first full 400 ms, short-term from the first
    /// full 3 s, and a steady −23 dBFS sine reads −23 LUFS in both.
    func testMomentaryAndShortTermReadASteadySineEveryHundredMilliseconds() {
        let rate = 16_000.0
        let meter = measure(seconds: 5, rate: rate,
                            sine(amplitude: Float(pow(10, -23.0 / 20)), frequency: 1_000, rate: rate))
        XCTAssertEqual(meter.momentaryLoudness.count, 47)
        XCTAssertEqual(meter.shortTermLoudness.count, 21)
        for value in meter.momentaryLoudness.dropFirst(5) { XCTAssertEqual(value, -23, accuracy: 0.1) }
        for value in meter.shortTermLoudness { XCTAssertEqual(value, -23, accuracy: 0.1) }
        XCTAssertEqual(meter.loudnessRange ?? -1, 0, accuracy: 0.1)
    }

    /// Short-term follows a step within its 3 s window: the window that ends 3 s after the step
    /// reads the new level.
    func testShortTermFollowsALevelStepAfterThreeSeconds() {
        let rate = 16_000.0
        let meter = measure(seconds: 8, rate: rate, steps([(-20, 4), (-30, 4)], rate: rate))
        let values = meter.shortTermLoudness
        XCTAssertEqual(values.count, 51)
        // Index k is the window ending at 3 s + k × 100 ms.
        XCTAssertEqual(values[10], -20, accuracy: 0.1)
        XCTAssertEqual(values[40], -30, accuracy: 0.1)
        XCTAssertLessThan(values[25], -20.5)
        XCTAssertGreaterThan(values[25], -29.5)
    }

    func testTooShortOrSilentFilesHaveNoRange() {
        let rate = 16_000.0
        let brief = measure(seconds: 2.9, rate: rate,
                            sine(amplitude: 0.5, frequency: 1_000, rate: rate))
        XCTAssertTrue(brief.shortTermLoudness.isEmpty)
        XCTAssertNil(brief.loudnessRange)
        XCTAssertTrue(measure(seconds: 0.3, rate: rate) { _ in (0.5, 0.5) }.momentaryLoudness.isEmpty)
        let silence = measure(seconds: 4, rate: rate) { _ in (0, 0) }
        XCTAssertEqual(silence.shortTermLoudness.count, 11)
        XCTAssertTrue(silence.shortTermLoudness.allSatisfy { $0 == LoudnessMeter.silent })
        XCTAssertNil(silence.loudnessRange)
    }

    func testNonFiniteSamplesCountAsSilence() {
        let meter = measure(seconds: 1) { _ in (.nan, .infinity) }
        XCTAssertEqual(meter.truePeak, LoudnessMeter.silent)
    }
}
