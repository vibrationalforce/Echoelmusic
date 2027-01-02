import Foundation
import XCTest
@testable import EchoelDSP

final class MembraneTests: XCTestCase {
    private let rates: [Float] = [44_100, 48_000, 96_000]

    private func patch() -> SynthPatch {
        var patch = SynthPatch(waveform: .saw, cutoff: 12_000, resonance: 0.1, filterEnvelopeAmount: 0)
        patch.ampEnvelope = .init(attack: 0.001, decay: 0.05, sustain: 1, release: 0.1)
        return patch
    }

    private func render(_ synth: inout PolySynth, frames: Int, block: Int = 256) -> [Float] {
        var out = [Float](repeating: 0, count: frames)
        var start = 0
        while start < frames {
            let end = Swift.min(start + block, frames)
            out[start..<end].withUnsafeMutableBufferPointer { synth.render(into: $0) }
            start = end
        }
        return out
    }

    /// The ring of a struck membrane with nothing driving it, straight from the voice's core.
    private func ring(angle: Double, rate: Double, hertz: Double, frames: Int) -> [Double] {
        var membrane = MembraneVoice(sampleRate: Float(rate))
        membrane.start(MembraneSetting(amount: 1, angle: angle), fresh: true)
        let dt = Float(hertz / rate)
        return (0..<frames).map { (_: Int) -> Double in Double(membrane.next(0, dt: dt)) }
    }

    /// The amplitude at one frequency over the whole series (a single Fourier bin).
    private func amplitude(_ samples: [Double], at hertz: Double, rate: Double) -> Double {
        var real = 0.0, imaginary = 0.0
        for (index, sample) in samples.enumerated() {
            let phase: Double = 2 * Double.pi * hertz * Double(index) / rate
            real += sample * cos(phase)
            imaginary += sample * sin(phase)
        }
        return 2 * (real * real + imaginary * imaginary).squareRoot() / Double(samples.count)
    }

    // MARK: Physics

    func testThePolesFollowTheIdealSquareMembrane() {
        XCTAssertEqual(Membrane.ratio(m: 1, n: 1), 1, accuracy: 1e-12)
        XCTAssertEqual(Membrane.ratios[0], Membrane.ratio(m: 1, n: 1), accuracy: 1e-12)
        XCTAssertEqual(Membrane.ratios[1], Membrane.ratio(m: 1, n: 2), accuracy: 1e-12)
        XCTAssertEqual(Membrane.ratios[2], Membrane.ratio(m: 2, n: 2), accuracy: 1e-12)
        XCTAssertEqual(Membrane.ratio(m: 1, n: 2), Membrane.ratio(m: 2, n: 1), "the pair shares one pole")
        for step in 0...10 {
            let at = Double(step) / 10
            XCTAssertEqual(Membrane.shape(m: 1, n: 2, x: 0, y: at), 0, accuracy: 1e-12, "the edge is held")
            XCTAssertEqual(Membrane.shape(m: 2, n: 1, x: at, y: 1), 0, accuracy: 1e-12, "the edge is held")
        }
    }

    func testThePairKeepsItsPitchAndChangesItsShape() {
        for rate in rates.map(Double.init) {
            let frames = Int(rate / 2)
            let hertz = 220.0, pair = hertz * Membrane.ratio(m: 1, n: 2)
            let first = ring(angle: 0, rate: rate, hertz: hertz, frames: frames)
            let second = ring(angle: Membrane.maximumAngle, rate: rate, hertz: hertz, frames: frames)
            let low = amplitude(first, at: pair, rate: rate), high = amplitude(second, at: pair, rate: rate)
            let expected = Membrane.shape(m: 2, n: 1, x: Membrane.listeningX, y: Membrane.listeningY)
                / Membrane.shape(m: 1, n: 2, x: Membrane.listeningX, y: Membrane.listeningY)
            XCTAssertEqual(high / low, expected, accuracy: 0.05, "one pole, two spatial weights, at \(rate)")
            XCTAssertGreaterThan(high, 4 * amplitude(second, at: pair * 1.06, rate: rate), "and no second pitch beside it")
        }
        let voice = MembraneVoiceState(hertz: 220, one: 0, pair: 1, two: 0, angle: 0)
        let turned = MembraneVoiceState(hertz: 220, one: 0, pair: 1, two: 0, angle: Membrane.maximumAngle)
        let a = MembraneFigure(voices: [voice]), b = MembraneFigure(voices: [turned])
        XCTAssertEqual(a.displacement(x: 0.3, y: 0.5), 0, accuracy: 1e-9, "12 rests on the line y = 1/2")
        XCTAssertGreaterThan(b.displacement(x: 0.3, y: 0.5), 0.5, "21 does not")
        XCTAssertEqual(b.displacement(x: 0.5, y: 0.3), 0, accuracy: 1e-9)
        XCTAssertEqual(a.hertz, b.hertz)
    }

    func testRotatingDoesNotAttenuateThePairOrReuseAnOldTuning() throws {
        var turned = MembraneVoice(sampleRate: 48_000)
        let on = MembraneSetting(amount: 0.7, angle: 0)
        turned.start(on, fresh: true)
        var fixed = turned
        turned.aim(MembraneSetting(amount: 0.7, angle: Membrane.maximumAngle), brightnessOctaves: 0)
        for _ in 0..<998 {
            _ = turned.next(0, dt: 220.0 / 48_000)
            _ = fixed.next(0, dt: 220.0 / 48_000)
        }
        let rotating = try XCTUnwrap(turned.state(loudness: 1))
        let reference = try XCTUnwrap(fixed.state(loudness: 1))
        XCTAssertEqual(rotating.pair, reference.pair, accuracy: 1e-10)
        XCTAssertEqual(rotating.angle, Double.pi / 4, accuracy: 0.001)
        turned.aim(.off, brightnessOctaves: 0)
        for _ in 0..<6_000 { _ = turned.next(0, dt: 220.0 / 48_000) }
        XCTAssertFalse(turned.isOn)
        turned.aim(on, brightnessOctaves: 0)
        _ = turned.next(0, dt: 440.0 / 48_000)
        XCTAssertEqual(try XCTUnwrap(turned.state(loudness: 1)).hertz, 440, accuracy: 0.001)
    }

    /// Independent, extrapolated finite-difference result on the unit square.
    /// The sum of the two squared mode coefficients stays one over the whole turn.
    func testSpatialQuadratureAndNumericalReference() {
        XCTAssertEqual(220 * Membrane.ratios[1], 347.850538411, accuracy: 0.00005)
        for degree in 0...90 {
            let angle = Double(degree) * Double.pi / 180
            let voice = MembraneVoiceState(hertz: 220, one: 0, pair: 1, two: 0, angle: angle)
            let figure = MembraneFigure(voices: [voice])
            var energy = 0.0
            for i in 1..<32 {
                for j in 1..<32 {
                    let u = figure.displacement(x: Double(i) / 32, y: Double(j) / 32)
                    energy += u * u
                }
            }
            XCTAssertEqual(energy / 1024, 0.25, accuracy: 1e-10)
        }
    }

    // MARK: The old path

    func testOffIsSampleForSampleTheSynthAsItWas() {
        for rate in rates {
            for engine in SynthEngine.allCases {
                var sound = patch()
                sound.engine = engine
                var plain = PolySynth(patch: sound, sampleRate: rate)
                var off = PolySynth(patch: sound, sampleRate: rate)
                off.setMembrane(.off)
                plain.noteOn(pitch: 57, velocity: 90)
                off.noteOn(pitch: 57, velocity: 90)
                XCTAssertEqual(render(&plain, frames: 2_048), render(&off, frames: 2_048), "\(engine) at \(rate)")
                XCTAssertNil(off.membraneState(at: 0))
            }
        }
    }

    func testSwitchedOffAgainANoteReturnsToItsOldPathExactly() {
        var plain = PolySynth(patch: patch(), sampleRate: 48_000)
        var used = PolySynth(patch: patch(), sampleRate: 48_000)
        plain.noteOn(pitch: 57, velocity: 90)
        used.noteOn(pitch: 57, velocity: 90)
        used.setMembrane(MembraneSetting(amount: 0.7, angle: 0.5))
        XCTAssertNotEqual(render(&plain, frames: 9_600), render(&used, frames: 9_600))
        used.setMembrane(.off)
        _ = render(&plain, frames: 24_000)
        _ = render(&used, frames: 24_000)
        XCTAssertNil(used.membraneState(at: 0))
        // The filter's state still forgets what it heard; the tone that feeds it is the old one.
        let a = render(&plain, frames: 4_800), b = render(&used, frames: 4_800)
        for index in a.indices { XCTAssertEqual(a[index], b[index], accuracy: 1e-5) }
    }

    // MARK: Blocks, rates, continuity

    func testTheSoundDoesNotDependOnTheBlockSize() {
        for rate in rates {
            var references: [[Float]] = []
            for block in [1, 17, 256, 1_024] {
                var synth = PolySynth(patch: patch(), sampleRate: rate)
                synth.setMembrane(MembraneSetting(amount: 0.7, angle: 0.6))
                synth.noteOn(pitch: 45, velocity: 100, owner: 7)
                synth.applyNoteExpression(.pitchBend(0xC000_0000), pitch: 45, owner: 7)
                references.append(render(&synth, frames: 4_096, block: block))
            }
            for other in references.dropFirst() { XCTAssertEqual(references[0], other, "at \(rate)") }
        }
    }

    func testABendAndATurnKeepThePhaseOfWhatRings() {
        for rate in rates.map(Double.init) {
            var membrane = MembraneVoice(sampleRate: Float(rate))
            membrane.start(MembraneSetting(amount: 1, angle: 0), fresh: true)
            var last = 0.0, largest = 0.0
            for index in 0..<Int(rate / 4) {
                if index == Int(rate / 10) {
                    membrane.aim(MembraneSetting(amount: 1, angle: Membrane.maximumAngle), brightnessOctaves: 0)
                }
                let hertz: Double = index < Int(rate / 8) ? 220 : 247
                let next = Double(membrane.next(0, dt: Float(hertz / rate)))
                largest = Swift.max(largest, Swift.abs(next - last))
                last = next
            }
            // The steepest a ring of this size can be: every partial at its largest slope at once.
            let slope = 2 * Double.pi * 247 * 2 / rate
            XCTAssertLessThan(largest, slope, "no step at \(rate)")
        }
    }

    func testNothingLeavesFullScaleOrStopsBeingANumber() {
        for rate in rates {
            var membrane = MembraneVoice(sampleRate: rate)
            membrane.start(MembraneSetting(amount: 1, angle: .nan), fresh: true)
            var peak: Float = 0
            for index in 0..<20_000 {
                if index % 500 == 0 { membrane.start(MembraneSetting(amount: 1, angle: 0.8), fresh: false) }
                var tone: Float = index % 100 < 50 ? 1 : -1
                if index % 977 == 0 { tone = .nan }
                if index % 613 == 0 { tone = .infinity }
                // A pitch inside the band, one past the top of it, and none at all.
                let dt: Float = index % 1_009 == 0 ? .nan : (index % 5_000 > 4_000 ? 0.49 : 0.01)
                let out = membrane.next(tone, dt: dt)
                XCTAssertTrue(out.isFinite)
                XCTAssertLessThanOrEqual(Swift.abs(out), 1)
                peak = Swift.max(peak, Swift.abs(out))
            }
            XCTAssertGreaterThan(peak, 0.3, "it did sound")
        }
        XCTAssertEqual(MembraneSetting(amount: .nan, angle: .infinity), MembraneSetting(amount: 0, angle: 0))
    }

    // MARK: Voices and MPE

    func testEachVoiceAnswersOnlyItsOwnExpression() throws {
        var synth = PolySynth(patch: patch(), sampleRate: 48_000)
        synth.setMembrane(MembraneSetting(amount: 0.7, angle: 0.7))
        synth.noteOn(pitch: 57, velocity: 100, owner: 1)
        synth.noteOn(pitch: 64, velocity: 100, owner: 2)
        _ = render(&synth, frames: 9_600)
        let before = try XCTUnwrap(synth.membraneState(at: 1))
        synth.applyNoteExpression(.pitchBend(.max), pitch: 57, owner: 1)
        synth.applyNoteExpression(.brightness(.max), pitch: 57, owner: 1)
        synth.applyNoteExpression(.pressure(.max), pitch: 57, owner: 1)
        _ = render(&synth, frames: 9_600)
        let first = try XCTUnwrap(synth.membraneState(at: 0)), second = try XCTUnwrap(synth.membraneState(at: 1))
        XCTAssertEqual(first.hertz, 220 * pow(2, 2.0 / 12), accuracy: 0.2)
        XCTAssertEqual(first.angle, 0.7 + Membrane.slideTurn, accuracy: 0.01)
        XCTAssertEqual(second.hertz, before.hertz, accuracy: 1e-3)
        XCTAssertEqual(second.angle, 0.7, accuracy: 0.01)

        synth.applyNoteExpression(.reset, pitch: 57, owner: 1)
        _ = render(&synth, frames: 9_600)
        let reset = try XCTUnwrap(synth.membraneState(at: 0))
        XCTAssertEqual(reset.hertz, 220, accuracy: 0.05)
        XCTAssertEqual(reset.angle, 0.7, accuracy: 0.01)

        synth.applyNoteExpression(.brightness(0), pitch: 57, owner: 1)
        synth.applyNoteExpression(.detach, pitch: 57, owner: 1)
        synth.applyNoteExpression(.brightness(.max), pitch: 57, owner: 1)
        _ = render(&synth, frames: 9_600)
        let detached = try XCTUnwrap(synth.membraneState(at: 0))
        XCTAssertEqual(detached.angle, 0, accuracy: 0.01, "a detached note keeps its last shape")
    }

    func testPressureChangesOnlyTheAddressedMembraneLevel() throws {
        func notes(pressed: Bool) throws -> [MembraneVoiceState] {
            var synth = PolySynth(patch: patch(), sampleRate: 48_000)
            synth.setMembrane(MembraneSetting(amount: 0.7, angle: 0.7))
            synth.noteOn(pitch: 57, velocity: 80, owner: 1)
            synth.noteOn(pitch: 64, velocity: 80, owner: 2)
            if pressed { synth.applyNoteExpression(.pressure(.max), pitch: 57, owner: 1) }
            _ = render(&synth, frames: 12_000)
            return try [0, 1].map { try XCTUnwrap(synth.membraneState(at: $0)) }
        }
        let plain = try notes(pressed: false), pressed = try notes(pressed: true)
        XCTAssertGreaterThan(pressed[0].one, plain[0].one * 1.3)
        XCTAssertEqual(plain[1], pressed[1])
    }

    // MARK: The picture

    func testThePictureArrivesAtTheSamePlaceAtEveryFrameRate() {
        let target = MembraneFigure(voices: [MembraneVoiceState(hertz: 110, one: 0.4, pair: 0.3, two: 0.1, angle: 0.5)])
        func shown(framesPerSecond: Int) -> Double {
            var figure = MembraneFigure.still
            for _ in 0..<(framesPerSecond / 5) {
                figure = figure.eased(towards: target, after: 1 / Double(framesPerSecond), tau: 0.12)
            }
            return figure.displacement(x: 0.3, y: 0.4)
        }
        XCTAssertEqual(shown(framesPerSecond: 15), shown(framesPerSecond: 60), accuracy: 1e-9)
        XCTAssertEqual(shown(framesPerSecond: 30), shown(framesPerSecond: 120), accuracy: 1e-9)
    }

    func testAPictureWithoutVoicesIsStill() {
        XCTAssertEqual(MembraneFigure(voices: []), .still)
        XCTAssertEqual(MembraneFigure.still.displacement(x: 0.5, y: 0.5), 0)
        XCTAssertEqual(MembraneFigure.still.level, 0)
        let broken = MembraneVoiceState(hertz: .nan, one: .infinity, pair: .nan, two: 1, angle: .nan)
        XCTAssertEqual(MembraneFigure(voices: [broken]), .still)
    }
}
