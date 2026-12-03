import EchoelDSP
import XCTest

final class DuckTests: XCTestCase {
    private let rate = 48_000.0

    /// The gain the duck plays over `frames` samples of a constant 1, both sides.
    private func gains(_ duck: Duck, frames: Int) -> [Float] {
        let left = UnsafeMutablePointer<Float>.allocate(capacity: frames)
        let right = UnsafeMutablePointer<Float>.allocate(capacity: frames)
        defer {
            left.deallocate()
            right.deallocate()
        }
        left.initialize(repeating: 1, count: frames)
        right.initialize(repeating: 1, count: frames)
        duck.process(left: left, right: right, frames: frames)
        return Array(UnsafeBufferPointer(start: left, count: frames))
    }

    /// The frames at which the gain is lowest in each window of `period` frames.
    private func lows(_ values: [Float], period: Int) -> [Int] {
        stride(from: 0, to: values.count - period + 1, by: period).map { start in
            var best = start
            for index in start..<(start + period) where values[index] < values[best] { best = index }
            return best
        }
    }

    func testTheLevelFallsByTheDepthOncePerQuarterAtTheSongsTempo() {
        let duck = Duck(sampleRate: rate, settings: Duck.Settings(rate: 2, depth: 0.8, attack: 0.002, release: 0.5))
        duck.follow(beat: 0, tempo: 120, isPlaying: true)
        let quarter = 24_000 // 0.5 s at 120 BPM
        let values = gains(duck, frames: quarter * 4)
        for low in lows(values, period: quarter) {
            XCTAssertEqual(values[low], 0.2, accuracy: 0.02)
        }
        // Each low sits within 10 ms of the quarter's start: the fall's 2 ms, then the slow start of
        // the curved rise.
        let offsets = lows(values, period: quarter).enumerated().map { $0.element - $0.offset * quarter }
        for offset in offsets { XCTAssertTrue((90...480).contains(offset), "low at \(offset)") }
    }

    func testTheLevelIsBackToFullBeforeTheNextCycle() {
        let duck = Duck(sampleRate: rate, settings: Duck.Settings(rate: 2, depth: 1, release: 0.5))
        duck.follow(beat: 0, tempo: 120, isPlaying: true)
        let values = gains(duck, frames: 24_000)
        // The rise takes half the quarter; the second half plays at full level.
        XCTAssertTrue(values[13_000..<23_900].allSatisfy { abs($0 - 1) < 1e-3 })
    }

    func testTheRateNamesTheCycle() {
        for (index, frames) in [96_000, 48_000, 24_000, 12_000, 6_000].enumerated() {
            let duck = Duck(sampleRate: rate, settings: Duck.Settings(rate: index, depth: 1, release: 0.5))
            duck.follow(beat: 0, tempo: 120, isPlaying: true)
            let values = gains(duck, frames: frames * 2)
            let found = lows(values, period: frames)
            XCTAssertEqual(found[1] - found[0], frames, "rate \(Duck.rateNames[index])")
        }
    }

    func testTheCycleTakesTheHostsBeat() {
        // Half a quarter in, the shape is past its fall: the level is rising, not falling to its low.
        let duck = Duck(sampleRate: rate, settings: Duck.Settings(rate: 2, depth: 1, release: 1, curve: 0))
        duck.follow(beat: 0.5, tempo: 120, isPlaying: true)
        let values = gains(duck, frames: 4_800)
        XCTAssertGreaterThan(values[4_799], 0.4)
        XCTAssertGreaterThan(values[4_799], values[2_400])
    }

    func testTheOffsetMovesTheFallWithinTheCycle() {
        let quarter = 24_000
        let duck = Duck(sampleRate: rate, settings: Duck.Settings(rate: 2, depth: 1, release: 0.2, offset: 0.5))
        duck.follow(beat: 0, tempo: 120, isPlaying: true)
        let values = gains(duck, frames: quarter)
        let low = lows(values, period: quarter)[0]
        XCTAssertTrue((quarter / 2 + 90...quarter / 2 + 480).contains(low), "low at \(low)")
    }

    func testStoppedItRunsOnAtTheLastTempo() {
        let quarter = 12_000 // 240 BPM
        let duck = Duck(sampleRate: rate, settings: Duck.Settings(rate: 2, depth: 1, release: 0.5))
        duck.follow(beat: 0, tempo: 240, isPlaying: true)
        _ = gains(duck, frames: quarter)
        // A stopped host's beat is not taken; the tempo is.
        duck.follow(beat: 100.25, tempo: 240, isPlaying: false)
        let values = gains(duck, frames: quarter * 2)
        let found = lows(values, period: quarter)
        XCTAssertEqual(found[1] - found[0], quarter)
        XCTAssertLessThan(found[0], 480)
    }

    func testNoStepBetweenTwoSamplesClicksEvenWithoutAttackAndOnABeatJump() {
        let duck = Duck(sampleRate: rate, settings: Duck.Settings(rate: 3, depth: 1, attack: 0, release: 1, curve: 0))
        duck.follow(beat: 0, tempo: 120, isPlaying: true)
        var values = gains(duck, frames: 30_000)
        duck.follow(beat: 7.3, tempo: 120, isPlaying: true)
        values += gains(duck, frames: 30_000)
        let largest = zip(values.dropFirst(), values).map { abs($0 - $1) }.max() ?? 0
        // The 0.5 ms glide: one sample moves at most 1 − e^(−1/24) of a full swing.
        XCTAssertLessThan(largest, 0.042)
    }

    func testDepthZeroPassesTheSoundUnchanged() {
        let duck = Duck(sampleRate: rate, settings: Duck.Settings(depth: 0))
        duck.follow(beat: 0, tempo: 120, isPlaying: true)
        XCTAssertTrue(gains(duck, frames: 48_000).allSatisfy { $0 == 1 })
    }

    func testABadSampleComesOutAsSilenceAndTheCycleKeepsItsPlace() {
        let settings = Duck.Settings(rate: 2, depth: 0.5)
        let duck = Duck(sampleRate: rate, settings: settings)
        let clean = Duck(sampleRate: rate, settings: settings)
        let left = UnsafeMutablePointer<Float>.allocate(capacity: 512)
        let right = UnsafeMutablePointer<Float>.allocate(capacity: 512)
        defer {
            left.deallocate()
            right.deallocate()
        }
        left.initialize(repeating: 1, count: 512)
        right.initialize(repeating: 1, count: 512)
        left[100] = .nan
        right[200] = .infinity
        duck.process(left: left, right: right, frames: 512)
        XCTAssertEqual(left[100], 0)
        XCTAssertEqual(right[100], 0)
        XCTAssertEqual(left[200], 0)
        _ = gains(clean, frames: 512)
        XCTAssertEqual(gains(duck, frames: 1_000), gains(clean, frames: 1_000))
    }

    func testValuesOutsideTheirRangesAreHeldToThem() {
        let duck = Duck(sampleRate: rate, settings: Duck.Settings(rate: 9, depth: .nan, attack: -1, release: 0,
                                                                  curve: 4, offset: .infinity))
        XCTAssertEqual(duck.settings, Duck.Settings(rate: 4, depth: 0.8, attack: 0, release: 0.05, curve: 1, offset: 0))
        duck.follow(beat: .nan, tempo: 10_000, isPlaying: true)
        XCTAssertEqual(duck.tempo, 999)
        XCTAssertEqual(duck.beat, 0)
    }
}
