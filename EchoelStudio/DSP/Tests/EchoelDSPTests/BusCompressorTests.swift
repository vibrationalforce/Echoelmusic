@testable import EchoelDSP
import XCTest

final class BusCompressorTests: XCTestCase {
    private let rate = 48_000.0

    /// A square wave at 1 kHz: its level is the same at every sample, so the detector asks for
    /// one reduction and the envelopes can be read exactly.
    private func square(_ amplitude: Double, frames: Int = 48_000) -> [Float] {
        (0..<frames).map { (index: Int) -> Float in Float((index / 24) % 2 == 0 ? amplitude : -amplitude) }
    }

    private func sine(_ hz: Double, amplitude: Double = 0.5, frames: Int = 48_000) -> [Float] {
        (0..<frames).map { (index: Int) -> Float in Float(amplitude * sin(2 * Double.pi * hz * Double(index) / 48_000)) }
    }

    /// Runs `left`/`right` through in blocks; both sides out.
    @discardableResult
    private func run(_ compressor: inout BusCompressor, _ left: [Float], _ right: [Float]? = nil, block: Int = 512)
        -> (left: [Float], right: [Float]) {
        var l = left, r = right ?? left
        l.withUnsafeMutableBufferPointer { a in
            r.withUnsafeMutableBufferPointer { b in
                guard let x = a.baseAddress, let y = b.baseAddress else { return }
                var done = 0
                while done < a.count {
                    let frames = Swift.min(block, a.count - done)
                    compressor.process(left: x + done, right: y + done, frames: frames)
                    done += frames
                }
            }
        }
        return (l, r)
    }

    private func peak(_ signal: [Float], last count: Int = 4_800) -> Double {
        Double(signal.suffix(count).map { Swift.abs($0) }.max() ?? 0)
    }

    private func decibels(_ a: Double) -> Double { 20 * log10(Swift.max(a, 1e-12)) }

    func testBelowTheThresholdTheSoundPassesUntouched() {
        var compressor = BusCompressor(sampleRate: rate, settings: .init(threshold: -12, knee: 6))
        let input = sine(1_000, amplitude: 0.1)
        XCTAssertEqual(run(&compressor, input).left, input, "20 dB down: under the knee")
        XCTAssertEqual(compressor.reduction, 0)
        XCTAssertEqual(compressor.reduction.sign, .plus, "a meter at rest reads 0, not −0")
    }

    func testBothCircuitsEndOnTheSameLevel() {
        // −6 dBFS, 12 dB over the threshold, at 4:1: 9 dB less.
        for circuit in 0...1 {
            var compressor = BusCompressor(sampleRate: rate, settings: .init(threshold: -18, ratio: 4, knee: 0,
                                                                             detectorHighPass: 20, circuit: circuit))
            let out = run(&compressor, square(0.5, frames: 96_000)).left
            XCTAssertEqual(Double(compressor.reduction), -9, accuracy: 0.25, BusCompressor.circuitNames[circuit])
            XCTAssertEqual(decibels(peak(out)), -15, accuracy: 0.25, BusCompressor.circuitNames[circuit])
        }
    }

    func testTheMeterShowsTheGainTheSoundGot() {
        var compressor = BusCompressor(sampleRate: rate, settings: .init(threshold: -30, ratio: 2, knee: 12))
        let input = sine(1_000, amplitude: 0.5, frames: 96_000)
        let out = run(&compressor, input).left
        XCTAssertLessThan(compressor.reduction, -3)
        XCTAssertEqual(decibels(peak(out)) - decibels(peak(input)), Double(compressor.reduction), accuracy: 0.5)
    }

    func testTheKneeStartsBelowTheThreshold() {
        // Exactly at the threshold a knee of 12 dB asks for (6)² / 24 = 1.5 dB above, 1.125 dB at 4:1.
        var soft = BusCompressor(sampleRate: rate, settings: .init(threshold: -18, ratio: 4, knee: 12, detectorHighPass: 20))
        var hard = BusCompressor(sampleRate: rate, settings: .init(threshold: -18, ratio: 4, knee: 0, detectorHighPass: 20))
        let input = square(pow(10, -18.0 / 20), frames: 96_000)
        run(&soft, input)
        run(&hard, input)
        XCTAssertEqual(Double(soft.reduction), -1.125, accuracy: 0.15)
        XCTAssertEqual(Double(hard.reduction), 0, accuracy: 0.15)
    }

    func testTheAttackIsTheTimeToTwoThirdsOfTheWay() {
        var compressor = BusCompressor(sampleRate: rate, settings: .init(threshold: -18, ratio: 4, attack: 20, knee: 0,
                                                                         detectorHighPass: 20))
        run(&compressor, square(0.5, frames: 960))
        XCTAssertEqual(Double(compressor.reduction), -9 * (1 - exp(-1)), accuracy: 0.4, "20 ms in")
    }

    func testTheFeedbackCircuitClosesInFasterAboveTheThreshold() {
        func after(_ circuit: Int) -> Double {
            var compressor = BusCompressor(sampleRate: rate, settings: .init(threshold: -18, ratio: 4, attack: 20, knee: 0,
                                                                             detectorHighPass: 20, circuit: circuit))
            run(&compressor, square(0.5, frames: 240))
            return Double(compressor.reduction)
        }
        // 5 ms in: a quarter of the attack forward, a whole one through the loop.
        XCTAssertEqual(after(0), -9 * (1 - exp(-0.25)), accuracy: 0.4)
        XCTAssertEqual(after(1), -9 * (1 - exp(-1)), accuracy: 0.6)
    }

    /// The feedback loop closes in `ratio` times faster than the attack says. At the shortest
    /// attack and a high ratio that would be more than all the way in one sample: the reduction
    /// would swing past where it ends and come back only with the release.
    func testTheFeedbackCircuitDoesNotSwingPastWhereItEnds() {
        for rate in [44_100.0, 48_000] {
            var compressor = BusCompressor(sampleRate: rate, settings: .init(threshold: -18, ratio: 10, attack: 0.1, release: 300,
                                                                             knee: 0, detectorHighPass: 20, circuit: 1))
            let input = square(0.5, frames: 48_000)
            var deepest = 0.0
            for index in 0..<2_400 {
                var l = input[index], r = input[index]
                compressor.process(left: &l, right: &r, frames: 1)
                deepest = Swift.min(deepest, Double(compressor.reduction))
            }
            run(&compressor, Array(input[2_400...]))
            let end = Double(compressor.reduction)
            XCTAssertEqual(end, -10.8, accuracy: 0.3, "12 dB over at 10:1, at \(rate) Hz")
            XCTAssertGreaterThan(deepest, end - 0.5, "at \(rate) Hz")
        }
    }

    /// The detector's high-pass stays out of the feedback loop. Inside it, every move of the gain
    /// rang through the filter and came back as level: a bass note under a short attack threw the
    /// reduction to 80 dB where it ends on 9. With the filter in front, the feedback circuit goes
    /// no deeper under bass than the feed-forward one, whatever the corner.
    func testBassDoesNotMakeTheFeedbackCircuitRing() {
        func deepest(_ circuit: Int, corner: Double, ratio: Double, attack: Double, threshold: Double, knee: Double,
                     at rate: Double) -> (deepest: Double, step: Double) {
            var compressor = BusCompressor(sampleRate: rate, settings: .init(threshold: threshold, ratio: ratio, attack: attack,
                                                                             release: 300, knee: knee, detectorHighPass: corner,
                                                                             circuit: circuit))
            var deepest = 0.0, step = 0.0, last = 0.0
            for index in 0..<Int(0.5 * rate) {
                var l = Float(0.7 * sin(2 * Double.pi * 50 * Double(index) / rate)), r = l
                compressor.process(left: &l, right: &r, frames: 1)
                let now = Double(compressor.reduction)
                deepest = Swift.min(deepest, now)
                step = Swift.max(step, Swift.abs(now - last))
                last = now
            }
            return (deepest, step)
        }
        for rate in [44_100.0, 48_000] {
            for (corner, ratio, attack, threshold, knee) in [(350.0, 10.0, 0.1, -30.0, 0.0), (150, 4, 0.1, -18, 6), (60, 10, 0.1, -18, 6)] {
                let forward = deepest(0, corner: corner, ratio: ratio, attack: attack, threshold: threshold, knee: knee, at: rate)
                let back = deepest(1, corner: corner, ratio: ratio, attack: attack, threshold: threshold, knee: knee, at: rate)
                let which = "low cut \(corner) Hz, \(ratio):1, at \(rate) Hz"
                XCTAssertLessThan(forward.deepest, -2, which)
                XCTAssertGreaterThan(back.deepest, forward.deepest - 1.5, "\(which): \(back.deepest) dB against \(forward.deepest)")
                XCTAssertLessThan(back.step, 2, "\(which): the reduction moves \(back.step) dB in one sample")
            }
        }
    }

    func testTheReleaseIsTheTimeBackToAThird() {
        var compressor = BusCompressor(sampleRate: rate, settings: .init(threshold: -18, ratio: 4, release: 100, knee: 0,
                                                                         detectorHighPass: 20))
        run(&compressor, square(0.5, frames: 48_000))
        let before = Double(compressor.reduction)
        run(&compressor, [Float](repeating: 0, count: 4_800))
        XCTAssertEqual(Double(compressor.reduction), before * exp(-1), accuracy: 0.3, "100 ms after the sound")
    }

    func testAnAutomaticReleaseHoldsADensePassageAndLetsAHitGo() {
        func left(after frames: Int, automatic: Bool) -> Double {
            var compressor = BusCompressor(sampleRate: rate, settings: .init(threshold: -30, ratio: 10, attack: 10, release: 100,
                                                                             autoRelease: automatic, knee: 0, detectorHighPass: 20))
            run(&compressor, square(0.9, frames: frames))
            run(&compressor, [Float](repeating: 0, count: 14_400))
            return Double(compressor.reduction)
        }
        // 300 ms after the sound, three plain releases: a twentieth is left.
        XCTAssertGreaterThan(left(after: 144_000, automatic: false), -2)
        XCTAssertLessThan(left(after: 144_000, automatic: true), -12, "three seconds of it: held")
        XCTAssertGreaterThan(left(after: 480, automatic: true), -2.5, "a hit of 10 ms: let go")
    }

    func testTheDetectorsHighPassKeepsTheBassFromPumping() {
        func reduction(corner: Double) -> Double {
            var compressor = BusCompressor(sampleRate: rate, settings: .init(threshold: -18, ratio: 4, knee: 6,
                                                                             detectorHighPass: corner))
            run(&compressor, sine(40, amplitude: 0.5, frames: 96_000))
            return Double(compressor.reduction)
        }
        XCTAssertLessThan(reduction(corner: 20), -4)
        XCTAssertEqual(reduction(corner: 350), 0, accuracy: 0.05, "40 Hz arrives 19 dB down: under the knee")
    }

    func testTheLouderSideSetsOneGainForBoth() {
        var compressor = BusCompressor(sampleRate: rate, settings: .init(threshold: -24, ratio: 4))
        let loud = sine(1_000, amplitude: 0.8, frames: 96_000), quiet = sine(1_000, amplitude: 0.05, frames: 96_000)
        let out = run(&compressor, loud, quiet)
        let leftGain = decibels(peak(out.left)) - decibels(peak(loud))
        let rightGain = decibels(peak(out.right)) - decibels(peak(quiet))
        XCTAssertLessThan(leftGain, -6)
        XCTAssertEqual(rightGain, leftGain, accuracy: 0.05, "the image does not lean")
    }

    func testMixBlendsTheDrySoundIn() {
        let input = square(0.5, frames: 96_000)
        var dry = BusCompressor(sampleRate: rate, settings: .init(threshold: -18, ratio: 4, knee: 0, mix: 0))
        XCTAssertEqual(run(&dry, input).left, input)
        var half = BusCompressor(sampleRate: rate, settings: .init(threshold: -18, ratio: 4, knee: 0, detectorHighPass: 20, mix: 0.5))
        let expected = 0.5 * (0.5 + 0.5 * pow(10, -9.0 / 20))
        XCTAssertEqual(peak(run(&half, input).left), expected, accuracy: 0.005)
    }

    func testMakeupLiftsTheCompressedSoundAndGlidesThere() {
        var compressor = BusCompressor(sampleRate: rate, settings: .init(threshold: 0, ratio: 1))
        let input = square(0.1, frames: 48_000)
        run(&compressor, input)
        compressor.settings.makeup = 12
        let out = run(&compressor, input).left
        XCTAssertEqual(decibels(peak(out)), -20 + 12, accuracy: 0.05)
        // The first sample after the turn is hardly louder: the makeup glides, it does not step.
        XCTAssertEqual(Double(Swift.abs(out[0])), 0.1, accuracy: 0.002)
        XCTAssertGreaterThan(Double(Swift.abs(out[480])), 0.2, "a time constant on: two thirds of the way")
    }

    func testResetPlaysLikeNew() {
        let settings = BusCompressor.Settings(threshold: -24, ratio: 6, autoRelease: true, circuit: 1, mix: 0.7, makeup: 6)
        var used = BusCompressor(sampleRate: rate, settings: settings)
        run(&used, sine(200, amplitude: 0.9, frames: 24_000))
        used.reset()
        XCTAssertEqual(used.reduction, 0)
        var new = BusCompressor(sampleRate: rate, settings: settings)
        let input = sine(180, amplitude: 0.6, frames: 4_800)
        XCTAssertEqual(run(&used, input).left, run(&new, input).left)
    }

    func testMixGlidesWhereItIsTurned() {
        var compressor = BusCompressor(sampleRate: rate, settings: .init(threshold: -30, ratio: 8, knee: 0))
        let input = square(0.5, frames: 24_000)
        let held = peak(run(&compressor, input).left)
        compressor.settings.mix = 0
        let out = run(&compressor, input).left
        XCTAssertLessThan(Double(out[..<48].map { Swift.abs($0) }.max() ?? 1), held + 0.15 * (0.5 - held), "a tenth of the way after a millisecond: no step")
        XCTAssertEqual(Array(out.suffix(4_800)), Array(input.suffix(4_800)), "and it ends on the dry sound itself")
    }

    func testBlocksOfAnyLengthSoundTheSame() {
        let input = sine(220, amplitude: 0.7, frames: 20_000)
        var whole = BusCompressor(sampleRate: rate, settings: .init(threshold: -24, autoRelease: true, circuit: 1))
        var pieces = BusCompressor(sampleRate: rate, settings: .init(threshold: -24, autoRelease: true, circuit: 1))
        XCTAssertEqual(run(&whole, input, block: 20_000).left, run(&pieces, input, block: 37).left)
    }

    func testASampleThatIsNotANumberComesOutAsSilenceAndTheCompressorGoesOn() {
        var compressor = BusCompressor(sampleRate: rate, settings: .init(threshold: -24, circuit: 1))
        var input = sine(1_000, amplitude: 0.7, frames: 9_600)
        input[4_000] = .nan
        input[4_001] = .infinity
        let out = run(&compressor, input)
        XCTAssertEqual(out.left[4_000], 0)
        XCTAssertEqual(out.left[4_001], 0)
        XCTAssertTrue(out.left.allSatisfy(\.isFinite) && out.right.allSatisfy(\.isFinite))
        XCTAssertTrue(compressor.reduction.isFinite)
        XCTAssertGreaterThan(peak(out.left, last: 480), 0.05, "it plays on")
    }

    func testSettingsOutsideTheirRangesAreHeld() {
        let wild = BusCompressor.Settings(threshold: .nan, ratio: 400, attack: 0, release: .infinity, knee: -3,
                                          detectorHighPass: 5, circuit: 9, mix: 2, makeup: -40).clamped
        XCTAssertEqual(wild, BusCompressor.Settings(threshold: -18, ratio: 10, attack: 0.1, release: 300, knee: 0,
                                                    detectorHighPass: 20, circuit: 1, mix: 1, makeup: 0))
    }
}
