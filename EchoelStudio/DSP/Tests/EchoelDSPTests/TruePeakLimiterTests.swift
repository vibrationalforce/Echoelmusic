import XCTest
@testable import EchoelDSP

/// The numbers here come from the C++ original (Deepmaster `Engine.h`, its limiter steps driven
/// alone, 48 kHz, ceiling −1 dB, lookahead 5 ms, release 120 ms), built with
/// `-ffp-contract=off`. The Swift port takes the same steps in the same order, so the outputs
/// agree to rounding of the kernel's sin and cos.
final class TruePeakLimiterTests: XCTestCase {
    private let rate = 48_000.0

    private func run(_ limiter: TruePeakLimiter, _ input: (Int) -> Double, count: Int) -> [Double] {
        var out: [Double] = []
        out.reserveCapacity(count)
        for n in 0..<count {
            let x = input(n)
            out.append(limiter.tick(x, x).0)
        }
        return out
    }

    /// An independent 16× Lanczos reconstruction, the measure the original's own tests use.
    private func truePeak(_ samples: [Double]) -> Double {
        let half = 64
        var taps = [[Double]](repeating: [Double](repeating: 0, count: 2 * half + 1), count: 16)
        func sinc(_ x: Double) -> Double { Swift.abs(x) < 1e-12 ? 1 : Foundation.sin(Double.pi * x) / (Double.pi * x) }
        for phase in 0..<16 {
            var sum = 0.0
            for i in 0...(2 * half) {
                let x = Double(i - half) + Double(phase) / 16
                taps[phase][i] = Swift.abs(x) < Double(half) ? sinc(x) * sinc(x / Double(half)) : 0
                sum += taps[phase][i]
            }
            for i in 0...(2 * half) { taps[phase][i] /= sum }
        }
        var peak = 0.0
        for n in 0..<samples.count {
            peak = Swift.max(peak, Swift.abs(samples[n]))
            for phase in taps {
                var sum = 0.0
                for i in 0...(2 * half) where n - i >= 0 { sum += phase[i] * samples[n - i] }
                peak = Swift.max(peak, Swift.abs(sum))
            }
        }
        return peak
    }

    func testTheLatencyIsTwelveMillisecondsPlusTheInterpolationWindow() {
        XCTAssertEqual(TruePeakLimiter(sampleRate: rate).latency, 642)
    }

    func testAnImpulseComesOutAtTheLatencyScaledToTheOriginalsValue() {
        let limiter = TruePeakLimiter(sampleRate: rate)
        let out = run(limiter, { $0 == 0 ? 1 : 0 }, count: 642 + 200)
        XCTAssertTrue(out[0..<642].allSatisfy { $0 == 0 })
        XCTAssertEqual(out[642], 0.84668839122704753, accuracy: 1e-12)
        XCTAssertTrue(out[643...].allSatisfy { $0 == 0 })
    }

    func testALoudSineMatchesTheOriginalSampleForSample() {
        let limiter = TruePeakLimiter(sampleRate: rate)
        let plus6 = TruePeakLimiter.gain(6)
        let out = run(limiter, { (n: Int) -> Double in
            n < 2048 ? plus6 * Foundation.sin(2 * Double.pi * 1000 * Double(n) / 48_000) : 0
        }, count: 2048 + 642 + 256)
        let expected: [Double] = [
            0, 0.11050915158090523, 0.21912746093933597, 0.32399643868748479,
            0.42332174754090723, 0.51540390392694313, 0.5986673566198305, 0.67168744485900345,
            0.73321477468969676, 0.7821965964399088, 0.8177948175591665, 0.83940034261442797,
            0.84664349508181458, 0.83940034261442809, 0.8177948175591665, 0.78219659643990891,
        ]
        for (i, value) in expected.enumerated() {
            XCTAssertEqual(out[642 + i], value, accuracy: 1e-12, "output \(642 + i)")
        }
        XCTAssertEqual(out[642 + 44], -0.42332174755714475, accuracy: 1e-12)
        XCTAssertEqual(out[642 + 63], 0.78219660273344727, accuracy: 1e-12)
        let samplePeak = out.map { Swift.abs($0) }.max() ?? 0
        XCTAssertEqual(samplePeak, 0.84665438087334877, accuracy: 1e-12)
    }

    func testNoTruePeakPassesTheCeiling() {
        let ceiling = TruePeakLimiter.gain(-1)
        let signals: [(String, (Int) -> Double)] = [
            ("sine", { (n: Int) -> Double in
                n < 2048 ? TruePeakLimiter.gain(6) * Foundation.sin(2 * Double.pi * 1000 * Double(n) / 48_000) : 0
            }),
            ("square burst", { (n: Int) -> Double in
                guard n >= 256, n < 1280 else { return 0 }
                return (n - 256) % 48 < 24 ? 1 : -1
            }),
            ("near Nyquist", { (n: Int) -> Double in
                n < 2048 ? Foundation.sin(Double.pi * 0.5 * Double(n) + Double.pi / 4) * 1.4 : 0
            }),
        ]
        for (name, signal) in signals {
            let out = run(TruePeakLimiter(sampleRate: rate), signal, count: 2048 + 642 + 256)
            XCTAssertLessThanOrEqual(truePeak(out), ceiling, name)
        }
    }

    func testTheSquareBurstMatchesTheOriginalsPeaks() {
        let out = run(TruePeakLimiter(sampleRate: rate), { (n: Int) -> Double in
            guard n >= 256, n < 1280 else { return 0 }
            return (n - 256) % 48 < 24 ? 1 : -1
        }, count: 2048 + 642 + 256)
        XCTAssertEqual(out.firstIndex { $0 != 0 }, 898)
        XCTAssertEqual(out.map { Swift.abs($0) }.max() ?? 0, 0.66179788542599693, accuracy: 1e-12)
    }

    func testQuietMaterialPassesUntouchedButDelayed() {
        let limiter = TruePeakLimiter(sampleRate: rate)
        let input = { (n: Int) -> Double in 0.25 * Foundation.sin(2 * Double.pi * 440 * Double(n) / 48_000) }
        let out = run(limiter, input, count: 4000)
        for n in 642..<4000 {
            XCTAssertEqual(out[n], input(n - 642), accuracy: 1e-15)
        }
        XCTAssertEqual(limiter.reduction, 0, accuracy: 1e-12)
    }

    func testNonFiniteInputEntersAsSilenceAndLeavesTheStateFinite() {
        let limiter = TruePeakLimiter(sampleRate: rate)
        var left: [Float] = [.nan, .infinity, -.infinity, 0.5]
        var right: [Float] = [0.5, .nan, 0.5, .nan]
        left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                if let lb = l.baseAddress, let rb = r.baseAddress { limiter.process(left: lb, right: rb, frames: 4) }
            }
        }
        XCTAssertTrue(limiter.reduction.isFinite)
        let out = run(limiter, { _ in 0.1 }, count: 1000)
        XCTAssertTrue(out.allSatisfy { $0.isFinite })
    }

    func testSettingsAreClampedAndNonFiniteValuesTakeTheDefault() {
        let wild = TruePeakLimiter.Settings(drive: 99, ceiling: .nan, lookahead: -3, release: .infinity).clamped
        XCTAssertEqual(wild, TruePeakLimiter.Settings(drive: 24, ceiling: -1, lookahead: 0.5, release: 120))
        let long = TruePeakLimiter.Settings(drive: 0, ceiling: -1, lookahead: 12, release: 1).clamped
        XCTAssertEqual(long.lookahead, 12, "Deepmaster's longest lookahead fits the delay")
        XCTAssertEqual(long.release, 5)
    }

    func testChangingTheLookaheadMidStreamKeepsTheCeiling() {
        let limiter = TruePeakLimiter(sampleRate: rate)
        let plus6 = TruePeakLimiter.gain(6)
        var out: [Double] = []
        for n in 0..<6000 {
            if n == 1500 { limiter.settings.lookahead = 1 }
            if n == 3000 { limiter.settings.lookahead = 12 }
            if n == 4500 { limiter.settings.lookahead = 0.5 }
            let x = plus6 * Foundation.sin(2 * Double.pi * 997 * Double(n) / 48_000)
            out.append(limiter.tick(x, x).0)
        }
        XCTAssertLessThanOrEqual(truePeak(out), TruePeakLimiter.gain(-1))
    }
}
