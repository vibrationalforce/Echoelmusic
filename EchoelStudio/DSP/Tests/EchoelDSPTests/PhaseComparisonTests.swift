import Foundation
import XCTest
@testable import EchoelDSP

final class PhaseComparisonTests: XCTestCase {
    private let rate = 48_000.0

    private func signal(_ frames: Int, drive: Double = 2) -> [Float] {
        (0..<frames).map { i in
            let x = drive * sin(2 * Double.pi * 50 * Double(i) / rate)
            return Float(max(-1, min(1, x)))
        }
    }

    private func capture(_ l: [Float], _ r: [Float], block: Int = 997) throws -> PhaseExcerpt {
        var stream = try XCTUnwrap(PhaseExcerpt(sampleRate: rate))
        try l.withUnsafeBufferPointer { a in
            try r.withUnsafeBufferPointer { b in
                let left = try XCTUnwrap(a.baseAddress), right = try XCTUnwrap(b.baseAddress)
                for i in stride(from: 0, to: l.count, by: block) {
                    stream.process(left: left + i, right: right + i, count: min(block, l.count - i))
                }
            }
        }
        return stream
    }

    func testClippedSubRaisesPeaksAndPlaybackIsMatched() throws {
        let x = signal(96_000)
        let y = x.map { -0.75 * $0 }
        let result = try XCTUnwrap(try capture(x, y).comparison(hz: 10, slope: 1, ceiling: -1))
        XCTAssertEqual(result.dry.samplePeak, 0, accuracy: 1e-5)
        XCTAssertGreaterThan(result.live.samplePeak - result.dry.samplePeak, 2)
        XCTAssertGreaterThan(result.live.truePeak, result.aligned.truePeak + 1)
        XCTAssertEqual(result.preferred(offline: false), .bypass)
        XCTAssertNil(result.preEcho)
        for t in [result.dry, result.live, result.aligned] {
            XCTAssertLessThanOrEqual(t.trim, 0)
            XCTAssertLessThanOrEqual(t.matchedTruePeak, -1.4999)
            XCTAssertEqual(t.matchedLoudness, result.dry.matchedLoudness, accuracy: 0.1)
            XCTAssertEqual(t.buffer.channelCount, 2)
            XCTAssertEqual(t.buffer.frameCount, x.count)
            let pcm = t.buffer.copyFrames()
            XCTAssertEqual(pcm.count, x.count * 2)
            for i in stride(from: 0, to: pcm.count, by: 706) {
                XCTAssertEqual(pcm[i + 1], -0.75 * pcm[i], accuracy: 1e-5)
            }
        }
    }

    func testSelectsLoudPassageAndOnlyItsSynchronousStemIndependentOfBlocks() throws {
        let burst = signal(144_000, drive: 0.5)
        let x = [Float](repeating: 0, count: 120_000) + burst + [Float](repeating: 0, count: 12_345)
        let a = try XCTUnwrap(try capture(x, x).comparison(hz: 20, slope: 1, ceiling: -1))
        let b = try XCTUnwrap(try capture(x, x, block: x.count).comparison(hz: 20, slope: 1, ceiling: -1))
        XCTAssertEqual(a.startFrame, 120_000)
        XCTAssertEqual(a.frameCount, 144_000)
        XCTAssertEqual(b.startFrame, a.startFrame)
        XCTAssertEqual(a.live.truePeak, b.live.truePeak)
        XCTAssertEqual(a.aligned.buffer.copyFrames(), b.aligned.buffer.copyFrames())
        var stem = PhaseStem(comparison: a)
        try x.withUnsafeBufferPointer { p in
            let base = try XCTUnwrap(p.baseAddress)
            stem.process(left: base, right: base, count: 121_000)
            XCTAssertNil(stem.samples)
            stem.process(left: base + 121_000, right: base + 121_000, count: x.count - 121_000)
        }
        XCTAssertEqual(stem.samples, burst)

        // More than two wraps, then an exact six-hop ending with no right
        // handle. A reused filter buffer must not leak left-channel history.
        let prefix = 17 * 24_000
        let last = [Float](repeating: 0, count: prefix) + burst
        let silent = [Float](repeating: 0, count: last.count)
        let end = try XCTUnwrap(try capture(last, silent, block: 509).comparison(hz: 10, slope: 2, ceiling: -1))
        XCTAssertEqual(end.startFrame, prefix)
        XCTAssertEqual(end.frameCount, burst.count)
        let dry = end.dry.buffer.copyFrames()
        let gain = Float(pow(10, end.dry.trim / 20))
        for i in stride(from: 0, to: burst.count, by: 337) {
            XCTAssertEqual(dry[2 * i], gain * burst[i], accuracy: 1e-6)
        }
        for take in [end.dry, end.live, end.aligned] {
            let pcm = take.buffer.copyFrames()
            XCTAssertTrue(stride(from: 1, to: pcm.count, by: 2).allSatisfy { pcm[$0] == 0 })
        }
    }

    func testDetectsExcessEnergyBeforeIsolatedAttacksEvenOnSideSignal() throws {
        var x = [Float](repeating: 0, count: 48_000)
        for start in [9_600, 24_000, 38_400] {
            for j in 0..<4_800 {
                let t = Double(j) / rate
                x[start + j] = Float(cos(2 * Double.pi * 70 * t) * exp(-45 * t))
            }
        }
        let a = try XCTUnwrap(try capture(x, x.map { -$0 }).comparison(hz: 60, slope: 2, ceiling: -1))
        let cue = try XCTUnwrap(a.preEcho)
        XCTAssertTrue(cue.review)
        XCTAssertGreaterThanOrEqual(cue.checked, 2)
        XCTAssertTrue([0.2, 0.5, 0.8].contains { abs($0 - cue.atSeconds) < 0.004 })
        XCTAssertNotEqual(a.preferred(offline: true), .aligned)
    }

    func testCutCanHelpWithActualInfrasonicEnergy() throws {
        let combined = (0..<48_000).map { i -> Float in
            let t = 2 * Double.pi * Double(i) / rate
            return Float(0.7 * sin(5 * t) + 0.18 * sin(300 * t))
        }
        let result = try XCTUnwrap(try capture(combined, combined).comparison(hz: 20, slope: 1, ceiling: -1))
        XCTAssertEqual(result.preferred(offline: false), .live)
        XCTAssertLessThan(result.live.matchedTruePeak, result.dry.matchedTruePeak - 6)
        XCTAssertEqual(result.live.matchedLoudness, result.dry.matchedLoudness, accuracy: 0.1)
    }

    func testOfflineChoiceRequiresBothAPeakSavingAndCleanAttacks() throws {
        // A decision boundary test with calibrated readings. The waveform
        // tests independently cover the filter, meters and onset detector.
        let audio = try XCTUnwrap(SampleBuffer(samples: [0.1], sampleRate: rate))
        func take(_ path: PhaseComparison.Path, _ db: Double) -> PhaseComparison.Take {
            .init(path: path, samplePeak: db, truePeak: db, loudness: -16, trim: 0,
                  matchedTruePeak: db, matchedLoudness: -16, buffer: audio)
        }
        func report(_ saving: Double, _ cue: Double?) -> PhaseComparison {
            PhaseComparison(startFrame: 0, frameCount: 1, sampleRate: rate, hz: 20, slope: 1,
                            dry: take(.bypass, -3), live: take(.live, -4), aligned: take(.aligned, -4 - saving),
                            preEcho: cue.map { .init(checked: 1, worstDB: $0, atSeconds: 0.5) })
        }
        XCTAssertEqual(report(0.5, -42).preferred(offline: true), .aligned)
        XCTAssertEqual(report(0.49, -42).preferred(offline: true), .live)
        XCTAssertEqual(report(2, nil).preferred(offline: true), .live)
        XCTAssertEqual(report(2, -38).preferred(offline: true), .live)
        XCTAssertEqual(report(2, -60).preferred(offline: false), .live)
    }

    func testInsufficientAndInvalidInputsProduceNoAdvice() throws {
        XCTAssertNil(PhaseExcerpt(sampleRate: .infinity))
        XCTAssertNil(PhaseExcerpt(sampleRate: 1))
        XCTAssertNil(PhaseExcerpt(sampleRate: 768_000))
        let short = signal(19_199)
        XCTAssertNil(try capture(short, short).comparison(hz: 20, slope: 1, ceiling: -1))
        let quiet = [Float](repeating: 0, count: 48_000)
        XCTAssertNil(try capture(quiet, quiet).comparison(hz: 20, slope: 1, ceiling: -1))
        let x = signal(48_000)
        var broken = x
        broken[47_999] = .nan
        XCTAssertNil(try capture(broken, x).comparison(hz: 20, slope: 1, ceiling: -1))
        let valid = try capture(x, x)
        XCTAssertNil(valid.comparison(hz: .nan, slope: 1, ceiling: -1))
        XCTAssertNil(valid.comparison(hz: 20, slope: -1, ceiling: -1))
        XCTAssertNil(valid.comparison(hz: 20, slope: 1, ceiling: 1))
    }
}
