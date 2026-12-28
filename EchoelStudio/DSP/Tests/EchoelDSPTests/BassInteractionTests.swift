import Foundation
import XCTest
@testable import EchoelDSP

final class BassInteractionTests: XCTestCase {
    private func tone(_ hz: Double = 60, rate: Double = 48_000, phase: Double = 0) -> [Float] {
        (0..<Int(rate / 2)).map { (i: Int) -> Float in
            Float(0.5 * sin(2 * Double.pi * hz * Double(i) / rate + phase))
        }
    }

    func testPolarityAndReferencePowerAtDifferentRates() throws {
        for rate in [8_000.0, 44_100, 48_000, 96_000] {
            let kick = tone(rate: rate)
            let same = try XCTUnwrap(BassInteraction.analyze(kick: kick, sub: kick, sampleRate: rate))
            XCTAssertEqual(same.correlation, 1, accuracy: 1e-6)
            XCTAssertEqual(same.sumDeltaDB, 10 * log10(2.0), accuracy: 1e-6)
            XCTAssertEqual(same.invertedDeltaDB, -120, accuracy: 1e-6)
            XCTAssertFalse(same.polarityConflict)
            let anti = try XCTUnwrap(BassInteraction.analyze(kick: kick, sub: kick.map { -$0 }, sampleRate: rate))
            XCTAssertEqual(anti.correlation, -1, accuracy: 1e-6)
            XCTAssertEqual(anti.sumDeltaDB, -120, accuracy: 1e-6)
            XCTAssertEqual(anti.invertedDeltaDB, same.sumDeltaDB, accuracy: 1e-6)
            XCTAssertTrue(anti.polarityConflict)
            XCTAssertTrue((0.3...0.5).contains(anti.overlapSeconds))
        }
    }

    func testUnequalGainsAndQuadrature() throws {
        let k = tone()
        let weak = try XCTUnwrap(BassInteraction.analyze(kick: k, sub: k.map { -0.05 * $0 }, sampleRate: 48_000))
        XCTAssertEqual(weak.correlation, -1, accuracy: 1e-6)
        XCTAssertEqual(weak.sumDeltaDB, 10 * log10(0.95 * 0.95 / 1.0025), accuracy: 1e-5)
        XCTAssertEqual(weak.invertedDeltaDB, 10 * log10(1.05 * 1.05 / 1.0025), accuracy: 1e-5)
        XCTAssertFalse(weak.polarityConflict)
        let quarter = try XCTUnwrap(BassInteraction.analyze(kick: k, sub: tone(phase: .pi / 2), sampleRate: 48_000))
        XCTAssertEqual(quarter.correlation, 0, accuracy: 1e-3)
        XCTAssertEqual(quarter.sumDeltaDB, 0, accuracy: 1e-3)
        XCTAssertFalse(quarter.polarityConflict)
    }

    func testLouderTrebleCannotHideOpposingBass() throws {
        let bass = tone(), treble = tone(3_000)
        let a = zip(treble, bass).map { $0 + 0.25 * $1 }
        let b = zip(treble, bass).map { $0 - 0.25 * $1 }
        let result = try XCTUnwrap(BassInteraction.analyze(kick: a, sub: b, sampleRate: 48_000))
        XCTAssertEqual(result.correlation, -1, accuracy: 1e-4)
        XCTAssertTrue(result.polarityConflict)
        XCTAssertNil(BassInteraction.analyze(kick: treble, sub: bass, sampleRate: 48_000))
    }

    func testOverlappingHitsAndLowFrequencyLeakage() throws {
        let sustained = tone()
        let hits = sustained.enumerated().map { i, sample in
            (i % 6_000) < 3_600 ? -sample : 0
        }
        let result = try XCTUnwrap(BassInteraction.analyze(kick: hits, sub: sustained, sampleRate: 48_000))
        XCTAssertTrue(result.polarityConflict)
        XCTAssertLessThan(result.sumDeltaDB, -1)
        XCTAssertGreaterThan(result.invertedDeltaDB, 0)
        XCTAssertNil(BassInteraction.analyze(kick: tone(5), sub: sustained, sampleRate: 48_000))
    }

    func testRejectsUnavailableDamagedOrNonOverlappingAudio() {
        let k = tone(), empty = [Float](repeating: 0, count: k.count)
        XCTAssertNil(BassInteraction.analyze(kick: k, sub: empty, sampleRate: 48_000))
        XCTAssertNil(BassInteraction.analyze(kick: k, sub: [Float](repeating: 0.5, count: k.count), sampleRate: 48_000))
        XCTAssertNil(BassInteraction.analyze(kick: k + empty, sub: empty + k, sampleRate: 48_000))
        XCTAssertNil(BassInteraction.analyze(kick: k, sub: k + [0], sampleRate: 48_000))
        XCTAssertNil(BassInteraction.analyze(kick: [1], sub: [-1], sampleRate: 48_000))
        for rate in [Double.nan, .infinity, -1, 0, 1_000_000] {
            XCTAssertNil(BassInteraction.analyze(kick: k, sub: k, sampleRate: rate))
        }
        var damaged = k
        damaged[damaged.count - 1] = .nan
        XCTAssertNil(BassInteraction.analyze(kick: k, sub: damaged, sampleRate: 48_000))
        var checks = 0
        XCTAssertNil(BassInteraction.analyze(kick: k, sub: k, sampleRate: 48_000) {
            checks += 1
            return checks > 4
        })
    }
}
