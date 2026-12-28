import EchoelCore
import XCTest
@testable import EchoelKernels

final class EQPeakMeterTests: XCTestCase {
    @discardableResult
    private func render(_ kernel: EffectKernel, _ left: [Float], _ right: [Float]) -> ([Float], [Float]) {
        var a = left, b = right
        kernel.process(left: &a, right: &b, frames: left.count)
        return (a, b)
    }

    func testReadArmsTheNextIntervalAndConsumesBothChannels() throws {
        let kernel = EffectKernel(effect: .equalizer, sampleRate: 48_000)
        render(kernel, [1.5], [0.25])
        XCTAssertNil(kernel.readEQPeaks())
        render(kernel, [-0.5], [0.25])
        render(kernel, [0.4], [-0.75])
        let first = try XCTUnwrap(kernel.readEQPeaks())
        XCTAssertEqual(first.inputPeak, 0.75)
        XCTAssertEqual(first.outputPeak, 0.75)
        XCTAssertEqual(first.deltaDB, 0)
        XCTAssertEqual(try XCTUnwrap(first.headroomDB), 2.498775, accuracy: 1e-5)
        XCTAssertNil(kernel.readEQPeaks())
        render(kernel, [0], [0])
        let silent = try XCTUnwrap(kernel.readEQPeaks())
        XCTAssertNil(silent.inputDBFS)
        XCTAssertNil(silent.outputDBFS)
        XCTAssertNil(silent.headroomDB)
        XCTAssertNil(silent.deltaDB)
    }

    func testGainChangeAcrossGlidePiecesTracksIndependentMaxima() throws {
        let kernel = EffectKernel(effect: .liveEQ, sampleRate: 48_000)
        let gain = try XCTUnwrap(kernel.parameters.first { $0.identifier == "output" })
        XCTAssertNil(kernel.readEQPeaks())
        render(kernel, [0], [0])
        kernel.setParameter(gain.address, 6)
        var samples = [Float](repeating: 0, count: 8_000)
        samples[0] = 1
        samples[7_840] = -0.75
        let result = render(kernel, samples, [Float](repeating: 0, count: samples.count))
        let reading = try XCTUnwrap(kernel.readEQPeaks())
        XCTAssertEqual(reading.inputPeak, 1)
        XCTAssertEqual(reading.outputPeak, try XCTUnwrap(result.0.map(abs).max()))
        XCTAssertEqual(try XCTUnwrap(reading.deltaDB), 3.501225, accuracy: 0.005)
        XCTAssertEqual(try XCTUnwrap(reading.headroomDB), -3.501225, accuracy: 0.005)
    }

    func testWholeInsertAndEQsAreTransparentToTheMeter() throws {
        let selected: [StandardEffect] = [.equalizer, .liveEQ, .dynamicEQ, .tubeEQ,
                                          .consoleChannel, .deepmaster, .deepmasterLive]
        XCTAssertEqual(Set(StandardEffect.allCases.filter(\.supportsEQPeaks)), Set(selected))
        for effect in selected {
            let on = EffectKernel(effect: effect, sampleRate: 48_000)
            let off = EffectKernel(effect: effect, sampleRate: 48_000)
            XCTAssertNil(on.readEQPeaks(restarting: true))
            let delay = Int((on.latencySeconds * on.sampleRate).rounded())
            var left = [Float](repeating: 0, count: 2_000)
            left[42] = -0.6
            left[left.count - 1] = delay > 0 ? 1 : 0
            let right = left.map { -0.5 * $0 }
            let a = render(on, left, right), b = render(off, left, right)
            XCTAssertEqual(a.0.map(\.bitPattern), b.0.map(\.bitPattern))
            XCTAssertEqual(a.1.map(\.bitPattern), b.1.map(\.bitPattern))
            XCTAssertNil(off.readEQPeaks())
            let reading = try XCTUnwrap(on.readEQPeaks())
            XCTAssertEqual(reading.inputPeak, 0.6, effect.rawValue)
            let stereo = zip(a.0, a.1).dropFirst(delay).map { max(abs($0), abs($1)) }
            XCTAssertEqual(reading.outputPeak, try XCTUnwrap(stereo.max()))
            if delay > 0 {
                let zeros = [Float](repeating: 0, count: delay)
                render(on, zeros, zeros)
                XCTAssertEqual(on.readEQPeaks()?.inputPeak, 1, effect.rawValue)
            }
        }
        let delay = EffectKernel(effect: .delay, sampleRate: 44_100)
        XCTAssertNil(delay.readEQPeaks(restarting: true))
        render(delay, [1], [1])
        XCTAssertNil(delay.readEQPeaks())
    }

    func testRestartClearsDelayedFramesAndDiscardsAnInFlightBlock() throws {
        let meter = EQPeakMeter(delay: 2, sampleRate: 48_000)
        XCTAssertNil(meter.read(restarting: false))
        let loud: [Float] = [1, 1, 1], quiet: [Float] = [0.1, 0.2, 0.3]
        let input = try XCTUnwrap(meter.begin(loud, loud, frames: 3))
        XCTAssertNil(meter.read(restarting: true))
        meter.end(input, loud, loud, frames: 3)
        XCTAssertNil(meter.read(restarting: false))
        XCTAssertNil(meter.begin(quiet, quiet, frames: 1))
        XCTAssertNil(meter.read(restarting: false))
        let next = try XCTUnwrap(meter.begin(quiet, quiet, frames: 2))
        XCTAssertEqual(next.skip, 1)
        meter.end(next, [1, -0.25], [0, 0], frames: 2)
        let reading = try XCTUnwrap(meter.read(restarting: false))
        XCTAssertEqual(reading.inputPeak, 0.1)
        XCTAssertEqual(reading.outputPeak, 0.25)
    }

    func testConcurrentDisplayCannotTearAFlatStereoPair() {
        let kernel = EffectKernel(effect: .equalizer, sampleRate: 48_000)
        XCTAssertNil(kernel.readEQPeaks())
        let sound = sideBySide(2) { index in
            var l: Float = 0, r: Float = 0
            for i in 0..<4_096 {
                if index == 0 {
                    l = Float(i % 103) / 37
                    r = -Float(i % 251) / 103
                    kernel.process(left: &l, right: &r, frames: 1)
                } else if let result = kernel.readEQPeaks(restarting: i % 127 == 0),
                          result.inputPeak != result.outputPeak { return false }
            }
            return true
        }
        XCTAssertEqual(sound, [true, true])
        XCTAssertNil(kernel.readEQPeaks(restarting: true))
        render(kernel, [0.25], [0])
        XCTAssertEqual(kernel.readEQPeaks()?.outputPeak, 0.25)
    }

    func testExpiryResetAndPollInsideRenderDoNotResurrectOldPeaks() throws {
        let meter = EQPeakMeter(delay: 0, sampleRate: 8_000)
        let samples = [Float](repeating: 1, count: 4_000)
        XCTAssertNil(meter.begin(samples, samples, frames: 1))
        XCTAssertNil(meter.read(restarting: false))
        let all = try XCTUnwrap(meter.begin(samples, samples, frames: 4_000))
        meter.end(all, samples, samples, frames: 4_000)
        XCTAssertNil(meter.begin(samples, samples, frames: 1))
        XCTAssertNil(meter.read(restarting: false))
        let first = try XCTUnwrap(meter.begin(samples, samples, frames: 1))
        meter.end(first, samples, samples, frames: 1)
        let next = try XCTUnwrap(meter.begin([0.25], [0], frames: 1))
        XCTAssertEqual(meter.read(restarting: false)?.outputPeak, 1)
        meter.end(next, [-0.5], [0], frames: 1)
        let fresh = try XCTUnwrap(meter.read(restarting: false))
        XCTAssertEqual(fresh.inputPeak, 0.25)
        XCTAssertEqual(fresh.outputPeak, 0.5)
        meter.reset()
        XCTAssertNil(meter.read(restarting: false))
        XCTAssertNil(meter.begin(samples, samples, frames: 0))
        let after = try XCTUnwrap(meter.begin([.nan], [-0.75], frames: 1))
        meter.end(after, [.infinity], [-0.25], frames: 1)
        let valid = try XCTUnwrap(meter.read(restarting: false))
        XCTAssertEqual(valid.inputPeak, 0.75)
        XCTAssertEqual(valid.outputPeak, 0.25)
    }
}
