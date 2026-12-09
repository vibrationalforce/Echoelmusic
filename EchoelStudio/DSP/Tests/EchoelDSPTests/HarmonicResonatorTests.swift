import XCTest
@testable import EchoelDSP

final class HarmonicResonatorTests: XCTestCase {
    private func amplitude(_ input: Double, tune: Double, rate: Double) throws -> Double {
        let tuning = try XCTUnwrap(HarmonicResonator.prepare(frequencies: [tune], sampleRate: rate, decay: 0.25, spread: 0))
        let unit = HarmonicResonator(tuning: tuning, mix: 1)
        var squared = 0.0
        let frames = Int(rate / 2)
        for i in 0..<frames {
            let x = Float(0.25 * sin(2 * Double.pi * input * Double(i) / rate))
            let (y, _) = unit.process(x, x)
            XCTAssertTrue(y.isFinite)
            if i >= frames / 2 { squared += Double(y) * Double(y) }
        }
        return sqrt(squared / Double(frames - frames / 2))
    }

    func testResonanceSelectivityAcrossRatesAndMicrotuning() throws {
        for rate in [44_100.0, 48_000, 96_000, 192_000] {
            let at = try amplitude(437.2, tune: 437.2, rate: rate)
            let away = try amplitude(623, tune: 437.2, rate: rate)
            XCTAssertGreaterThan(at, 0.05)
            XCTAssertGreaterThan(at, 12 * away)
        }
    }

    func testImpulseRingDecaysAndResetReturnsSilence() throws {
        let rate = 48_000.0, decay = 0.2
        let tuning = try XCTUnwrap(HarmonicResonator.prepare(frequencies: [600], sampleRate: rate, decay: decay))
        let unit = HarmonicResonator(tuning: tuning, mix: 1, drive: 8)
        var early = 0.0, late = 0.0
        let period = 80
        for i in 0..<(Int(rate * decay) + period) {
            let x: Float = i == 0 ? 1 : 0
            let (y, _) = unit.process(x, x)
            if i < period { early = max(early, abs(Double(y))) }
            if i >= Int(rate * decay) { late = max(late, abs(Double(y))) }
        }
        XCTAssertGreaterThan(early, 0)
        XCTAssertEqual(late / early, 0.001, accuracy: 0.000_03)
        unit.reset()
        XCTAssertEqual(unit.process(0, 0).0, 0)
    }

    func testDryIsExactInvalidInputAndRetuneAreBounded() throws {
        let a = try XCTUnwrap(HarmonicResonator.prepare(frequencies: [100, 150, 200], sampleRate: 48_000, decay: 0.7))
        let b = try XCTUnwrap(HarmonicResonator.prepare(frequencies: [110, 165, 220], sampleRate: 48_000, decay: 0.2))
        let c = try XCTUnwrap(HarmonicResonator.prepare(frequencies: [220, 330, 440], sampleRate: 48_000, decay: 8))
        let unit = HarmonicResonator(tuning: a, mix: 0)
        for i in 0..<1024 {
            let x = Float(i - 512) / 512
            let (l, r) = unit.process(x, -x)
            XCTAssertEqual(l, x); XCTAssertEqual(r, -x)
        }
        unit.setMix(1); unit.setDrive(16)
        XCTAssertTrue(unit.retune(b)); XCTAssertTrue(unit.retune(c))
        for i in 0..<20_000 {
            let x = i == 200 ? Float.nan : Float(sin(Double(i) * 0.04))
            let (l, r) = unit.process(x, -x)
            XCTAssertTrue(l.isFinite && r.isFinite)
            XCTAssertLessThanOrEqual(abs(l), 1.000001)
            XCTAssertLessThanOrEqual(abs(r), 1.000001)
        }
        let wrongRate = try XCTUnwrap(HarmonicResonator.prepare(frequencies: [100], sampleRate: 44_100, decay: 0.2))
        XCTAssertFalse(unit.retune(wrongRate))
    }

    func testRejectsUnstableAndInvalidTuning() {
        for values in [[], [Double.nan], [Double.infinity], [0], [24_000], [440, 440], Array(repeating: 100, count: 9)] {
            XCTAssertNil(HarmonicResonator.prepare(frequencies: values, sampleRate: 48_000, decay: 0.3))
        }
        XCTAssertNil(HarmonicResonator.prepare(frequencies: [440], sampleRate: 48_000, decay: .infinity))
        XCTAssertNil(HarmonicResonator.prepare(frequencies: [440], sampleRate: 0, decay: 1))
    }

    func testBlockPartitionAndStereoAreDeterministic() throws {
        let tuning = try XCTUnwrap(HarmonicResonator.prepare(frequencies: [220, 330, 440, 660], sampleRate: 48_000, decay: 0.5, spread: 1))
        let a = HarmonicResonator(tuning: tuning, mix: 1), b = HarmonicResonator(tuning: tuning, mix: 1)
        var left = (0..<4096).map { Float(sin(Double($0) * 0.03)) }
        var right = left.map { -$0 }
        let expected = zip(left, right).map { a.process($0, $1) }
        left.withUnsafeMutableBufferPointer { l in
            right.withUnsafeMutableBufferPointer { r in
                guard let lp = l.baseAddress, let rp = r.baseAddress else { return }
                for i in stride(from: 0, to: l.count, by: 64) { b.process(left: lp + i, right: rp + i, frames: 64) }
            }
        }
        XCTAssertEqual(left, expected.map { $0.0 }); XCTAssertEqual(right, expected.map { $0.1 })
        XCTAssertTrue(left.contains { abs($0) > 0.001 })
        XCTAssertNotEqual(left, right)
    }
}
