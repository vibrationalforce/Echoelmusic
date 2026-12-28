import Foundation
import XCTest
@testable import EchoelDSP

final class DeepmasterMonitorCompareTests: XCTestCase {
    typealias Compare = DeepmasterMonitorCompare

    private func signal(_ frames: Int, delay: Int = 0, scale: Double = 0.25,
                        rate: Double = 48_000) -> Compare.Stereo {
        let pcm = (0..<frames).map { i in
            Float(scale * sin(2 * Double.pi * 997 * Double(i + delay) / rate))
        }
        return .init(left: pcm, right: pcm.map { -0.5 * $0 }, sampleRate: rate)
    }

    func testExactIdenticalSignalsNullEvenWithExplicitReportedDelay() throws {
        let source = signal(48_000)
        let latency = 690
        let delayed = Compare.Stereo(left: [Float](repeating: 0, count: latency) + source.left,
                                     right: [Float](repeating: 0, count: latency) + source.right,
                                     sampleRate: source.sampleRate)
        let result = try Compare.alignAndMatch(original: source, delayed: delayed, latencySamples: latency)
        XCTAssertNil(result.fullChainResidualDB, "bit-identical after explicit sample alignment")
        XCTAssertEqual(result.latencySamples, latency)
        XCTAssertEqual(result.original, source)
        XCTAssertEqual(result.processed, source)
    }

    func testOneSampleMisalignmentIsNotAutomaticallyHidden() throws {
        let source = signal(48_000)
        let wrong = signal(48_000, delay: 1)
        let result = try Compare.alignAndMatch(original: source, delayed: wrong, latencySamples: 0)
        let db = try XCTUnwrap(result.fullChainResidualDB)
        let expected = 20 * log10(2 * sin(Double.pi * 997 / 48_000))
        XCTAssertEqual(db, expected, accuracy: 1e-5)
        XCTAssertEqual(db, -17.69, accuracy: 0.01)
    }

    func testMatchingAttenuatesLouderSideAndDoesNotEraseRawResidual() throws {
        let source = signal(24_000, scale: 0.5)
        let filtered = signal(24_000, scale: 0.25)
        let result = try Compare.alignAndMatch(original: source, delayed: filtered, latencySamples: 0)
        XCTAssertEqual(result.originalGain, 0.5, accuracy: 1e-12)
        XCTAssertEqual(result.processedGain, 1)
        XCTAssertEqual(result.original, result.processed)
        XCTAssertEqual(try XCTUnwrap(result.fullChainResidualDB), -6.020599913, accuracy: 1e-8)
        XCTAssertEqual(source, signal(24_000, scale: 0.5), "the listening copies did not edit source")
    }

    func testEqualLoudSignalsShareHeadroomWithoutGain() throws {
        let source = signal(4096, scale: 2)
        let result = try Compare.alignAndMatch(original: source, delayed: source, latencySamples: 0)
        XCTAssertEqual(result.originalGain, result.processedGain)
        XCTAssertLessThan(result.originalGain, 1)
        let peak = result.original.left.map { abs($0) }.max() ?? 0
        XCTAssertLessThanOrEqual(Double(peak), Compare.samplePeakCeiling + 1e-7)
        XCTAssertNil(result.fullChainResidualDB)
    }

    func testSilenceAndMaterialBelowTheListeningFloorRefuseMatching() {
        let source = signal(4096)
        for floor in [0.0, 1e-6] {
            XCTAssertThrowsError(try Compare.alignAndMatch(original: source,
                                                            delayed: signal(4096, scale: floor),
                                                            latencySamples: 0)) {
                XCTAssertEqual($0 as? Compare.Failure, .belowListeningFloor)
            }
        }
    }

    func testMismatchedRatesEmptyChannelsInvalidSamplesAndOverflowingLatencyAreRejected() {
        let source = signal(1000)
        let missing = Compare.Stereo(left: [], right: source.right, sampleRate: source.sampleRate)
        let bad = Compare.Stereo(left: [.infinity] + source.left, right: [0] + source.right,
                                 sampleRate: source.sampleRate)
        let cases: [(Compare.Stereo, Int, Compare.Failure)] = [
            (signal(1000, rate: 44_100), 0, .sampleRate), (missing, 0, .frameCount),
            (bad, 1, .nonFiniteOrExcessiveSample), (source, Int.max, .latency), (source, -1, .latency),
        ]
        for (pair, latency, error) in cases {
            XCTAssertThrowsError(try Compare.alignAndMatch(original: source, delayed: pair, latencySamples: latency)) {
                XCTAssertEqual($0 as? Compare.Failure, error)
            }
        }
    }

    func testActualNativeProcessorUsesItsLatencyAndIgnoresAdaptiveMatch() throws {
        let source = signal(6000)
        var settings = Deepmaster.Settings()
        settings.output = -6
        let plain = try Compare.render(source, settings: settings)
        XCTAssertEqual(plain.latencySamples, Deepmaster(sampleRate: source.sampleRate, settings: settings).latency)
        XCTAssertEqual(plain.processed.left.count, source.left.count, "even the delayed end survives")
        settings.match = true
        XCTAssertEqual(try Compare.render(source, settings: settings), plain)
        let live = try Compare.render(source, settings: settings, live: true)
        XCTAssertEqual(live.latencySamples, 0)
        XCTAssertNotNil(live.fullChainResidualDB)
        XCTAssertEqual(source, signal(6000))
    }
}
