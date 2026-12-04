import EchoelDSP
import XCTest

final class EnvelopeFollowerTests: XCTestCase {
    private let rate = 48_000.0

    /// Runs `input` (both sides) through in blocks of `block` frames; the level after each block.
    private func levels(_ follower: EnvelopeFollower, _ input: [Float], block: Int = 256) -> [Double] {
        var result: [Double] = []
        var start = 0
        while start < input.count {
            let count = Swift.min(block, input.count - start)
            let piece = Array(input[start..<(start + count)])
            piece.withUnsafeBufferPointer { pointer in
                guard let base = pointer.baseAddress else { return }
                follower.process(left: base, right: base, frames: count)
            }
            result.append(follower.level)
            start += count
        }
        return result
    }

    private func sine(amplitude: Float, frames: Int) -> [Float] {
        (0..<frames).map { (index: Int) -> Float in amplitude * Float(sin(2 * Double.pi * 220 * Double(index) / 48_000)) }
    }

    func testFullScaleReadsAsOneAndTheFloorAsZero() {
        let follower = EnvelopeFollower(sampleRate: rate)
        XCTAssertEqual(follower.reading(amplitude: 1), 1, accuracy: 1e-12)
        XCTAssertEqual(follower.reading(amplitude: pow(10, -48.0 / 20)), 0, accuracy: 1e-12)
        XCTAssertEqual(follower.reading(amplitude: pow(10, -24.0 / 20)), 0.5, accuracy: 1e-12)
        XCTAssertEqual(follower.reading(amplitude: 0), 0)
        XCTAssertEqual(follower.reading(amplitude: .nan), 0)
    }

    func testTheLevelRisesFastAndFallsSlowly() {
        let follower = EnvelopeFollower(sampleRate: rate, settings: .init(attack: 0.001, release: 0.2))
        let loud = levels(follower, sine(amplitude: 0.5, frames: 4_800))
        // −6 dBFS on a −48 dB floor: 42/48 near the peak, within a few milliseconds.
        XCTAssertEqual(loud.last ?? 0, 42.0 / 48, accuracy: 0.03)
        let quiet = levels(follower, [Float](repeating: 0, count: 4_800))
        // 100 ms later at a 200 ms release the level has fallen, but not to silence.
        XCTAssertLessThan(quiet.last ?? 1, loud.last ?? 0)
        XCTAssertGreaterThan(quiet.last ?? 0, 0.5)
        let silent = levels(follower, [Float](repeating: 0, count: 96_000))
        XCTAssertEqual(silent.last, 0)
    }

    func testGainMovesTheReading() {
        let plain = EnvelopeFollower(sampleRate: rate)
        let raised = EnvelopeFollower(sampleRate: rate, settings: .init(gain: 12))
        let input = sine(amplitude: 0.05, frames: 9_600)
        let a = levels(plain, input).last ?? 0
        let b = levels(raised, input).last ?? 0
        XCTAssertEqual(b - a, 12.0 / 48, accuracy: 0.01)
    }

    func testTheSoundPassesUnchangedAndABadSampleReadsAsSilence() {
        let follower = EnvelopeFollower(sampleRate: rate)
        var input = sine(amplitude: 0.3, frames: 1_024)
        input[10] = .nan
        input[11] = .infinity
        let copy = input
        input.withUnsafeBufferPointer { pointer in
            guard let base = pointer.baseAddress else { return }
            follower.process(left: base, right: base, frames: pointer.count)
        }
        XCTAssertEqual(input.map(\.bitPattern), copy.map(\.bitPattern))
        XCTAssertTrue(follower.level.isFinite)
        XCTAssertGreaterThan(follower.level, 0)
    }

    func testTheBlockSizeDoesNotChangeTheLevel() {
        let input = sine(amplitude: 0.4, frames: 12_000)
        let a = EnvelopeFollower(sampleRate: rate)
        let b = EnvelopeFollower(sampleRate: rate)
        _ = levels(a, input, block: 64)
        _ = levels(b, input, block: 1_000)
        XCTAssertEqual(a.level, b.level, accuracy: 1e-12)
    }

    func testValuesOutsideTheirRangesAreHeldToThem() {
        let follower = EnvelopeFollower(sampleRate: rate, settings: .init(attack: 0, release: .nan, gain: 99, floor: 0))
        XCTAssertEqual(follower.settings, .init(attack: 0.0001, release: 0.15, gain: 24, floor: -6))
    }
}
