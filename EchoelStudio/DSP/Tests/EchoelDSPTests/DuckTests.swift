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

    func testMovingHostBlocksAtFastestRateReachFullDepthAtHalfACycle() {
        let a = Duck(sampleRate: rate, settings: .init(rate: 4, depth: 1, attack: 0.05, release: 1))
        let b = Duck(sampleRate: rate, settings: a.settings)
        a.follow(beat: 0, tempo: 999, isPlaying: true)
        XCTAssertEqual(a.shape(atBeat: 0.125), 0, accuracy: 1e-5)
        let expected = gains(a, frames: 2048)
        var actual: [Float] = []
        for n in [37, 256, 511, 1024, 220] {
            b.follow(beat: Double(actual.count) * 999 / (60 * rate), tempo: 999, isPlaying: true)
            actual += gains(b, frames: n)
        }
        XCTAssertLessThan(zip(expected, actual).map { abs($0 - $1) }.max() ?? 1, 1e-5)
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

    /// A host without a transport state says "playing" while its beat stands. That beat is taken
    /// once; taken again before every block it would hold the shape in place.
    func testABeatThatStandsIsTakenOnceAndTheCycleRunsOn() {
        let quarter = 24_000
        let duck = Duck(sampleRate: rate, settings: Duck.Settings(rate: 2, depth: 1, release: 0.5))
        var values: [Float] = []
        for _ in 0..<(quarter * 2 / 256) {
            duck.follow(beat: 8, tempo: 120, isPlaying: true)
            values += gains(duck, frames: 256)
        }
        XCTAssertGreaterThan(values[quarter - 512], 0.95, "the level came back up: the cycle ran on")
        let found = lows(Array(values[0..<(quarter * 2 / 256 * 256)]), period: quarter / 2)
        XCTAssertLessThan(values[found[2]], 0.1, "and fell again one quarter later, at \(found[2])")
        XCTAssertTrue((quarter...(quarter + 480)).contains(found[2]), "low at \(found[2])")
    }

    /// A beat that moves again after it stood is followed again.
    func testABeatThatMovesAgainIsFollowedAgain() {
        let duck = Duck(sampleRate: rate, settings: Duck.Settings(rate: 2, depth: 1, release: 1, curve: 0))
        duck.follow(beat: 8, tempo: 120, isPlaying: true)
        _ = gains(duck, frames: 256)
        duck.follow(beat: 8, tempo: 120, isPlaying: true)
        XCTAssertGreaterThan(duck.beat, 8, "the beat that stands is not taken a second time")
        _ = gains(duck, frames: 256)
        duck.follow(beat: 8.5, tempo: 120, isPlaying: true)
        XCTAssertEqual(duck.beat, 8.5)
        duck.reset()
        duck.follow(beat: 8.5, tempo: 120, isPlaying: true)
        XCTAssertEqual(duck.beat, 8.5, "after a reset the same beat is news again")
    }

    /// A host that is stopped tells the same beat before every block. That is not the standing
    /// beat of a host that says "playing": Play from there is on the host's beat with its first
    /// block, not with its second.
    func testPlayFromWhereTheHostStoppedTakesTheBeatAtOnce() {
        let duck = Duck(sampleRate: rate, settings: Duck.Settings(rate: 2, depth: 1, release: 1, curve: 0))
        duck.follow(beat: 8, tempo: 120, isPlaying: true)
        _ = gains(duck, frames: 256)
        for _ in 0..<8 {
            duck.follow(beat: 8.25, tempo: 120, isPlaying: false)
            _ = gains(duck, frames: 256)
        }
        XCTAssertNotEqual(duck.beat, 8.25, "stopped, the cycle ran on by itself")
        duck.follow(beat: 8.25, tempo: 120, isPlaying: true)
        XCTAssertEqual(duck.beat, 8.25, "the first block of Play takes the beat")
    }

    /// At a fast tempo a long attack is held to half the cycle, so the rise always has room to end
    /// at full level before the next fall: the shape has no step at the start of a cycle.
    func testALongAttackLeavesRoomForTheRiseAtAFastTempo() {
        for release in [0.05, 0.5, 1.0] {
            let duck = Duck(sampleRate: rate, settings: Duck.Settings(rate: 4, depth: 1, attack: 0.05, release: release))
            duck.follow(beat: 0, tempo: 999, isPlaying: true)
            let cycle = Duck.cycleBeats(rate: 4)
            XCTAssertEqual(duck.shape(atBeat: cycle * 0.999_999), 1, accuracy: 1e-3, "release \(release): full level at the cycle's end")
            XCTAssertEqual(duck.shape(atBeat: cycle * 0.5), 0, accuracy: 1e-3, "release \(release): the fall ends at half the cycle")
        }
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
