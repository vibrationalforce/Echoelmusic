import XCTest
@testable import EchoelDSP

/// The wavetable engine (EchoelTools: a synth fed with the musician's own sample): the factory
/// shapes, a sample cut into cycles, the band limit per octave, and the voice that plays it.
final class WavetableTests: XCTestCase {
    private let rate: Float = 48_000

    private func render(position: Float, pitch: UInt8 = 57, frames: Int = 9_600, bank: WavetableBank? = nil,
                        engine: SynthEngine = .wavetable) -> [Float] {
        var patch = SynthPatch(waveform: .sine, cutoff: 18_000, resonance: 0, filterEnvelopeAmount: 0,
                               ampEnvelope: .init(attack: 0.001, decay: 0.01, sustain: 1, release: 0.2), level: 1)
        patch.engine = engine
        patch.character = position
        var synth = PolySynth(patch: patch, sampleRate: rate)
        synth.setWavetable(bank)
        synth.noteOn(pitch: pitch, velocity: 127)
        var buffer = [Float](repeating: 0, count: frames)
        var start = 0
        while start < frames {
            let end = Swift.min(start + 256, frames)
            buffer[start..<end].withUnsafeMutableBufferPointer { synth.render(into: $0) }
            start = end
        }
        return buffer.map { $0 / engine.loudnessTrim }
    }

    private func magnitude(_ samples: [Float], hertz: Float) -> Float {
        var re: Float = 0, im: Float = 0
        for (n, x) in samples.enumerated() {
            let angle = 2 * Float.pi * hertz * Float(n) / rate
            re += x * cosf(angle)
            im -= x * sinf(angle)
        }
        return (re * re + im * im).squareRoot() / Float(samples.count)
    }

    /// One second of a 220 Hz tone that turns from a sine into a bright, saw-like tone.
    private func sweep(seconds: Double = 1, hertz: Double = 220) -> [Float] {
        let count = Int(seconds * 48_000)
        return (0..<count).map { (i: Int) -> Float in
            let t = Double(i) / 48_000, bright = Double(i) / Double(count)
            var x = sin(2 * Double.pi * hertz * t)
            for h in 2...12 { x += bright * sin(2 * Double.pi * hertz * Double(h) * t) / Double(h) }
            return Float(0.5 * x)
        }
    }

    func testTheFactoryStartsWithASineAndHoldsEightShapes() {
        let bank = WavetableBank.factory
        XCTAssertEqual(bank.frameCount, 8)
        let n = WavetableBank.cycleLength
        for i in stride(from: 0, to: n, by: 64) {
            XCTAssertEqual(bank.value(frame: 0, level: 0, at: i), sinf(2 * Float.pi * Float(i) / Float(n)), accuracy: 1e-3)
        }
        for frame in 0..<bank.frameCount {
            let peak = (0..<n).map { abs(bank.value(frame: frame, level: 0, at: $0)) }.max() ?? 0
            XCTAssertEqual(peak, 1, accuracy: 1e-4, "cycle \(frame) is normalized")
            XCTAssertEqual(bank.value(frame: frame, level: 0, at: n), bank.value(frame: frame, level: 0, at: 0),
                           "the guard point repeats the first")
        }
    }

    func testPositionZeroPlaysTheSine() {
        let out = render(position: 0), sine = render(position: 0, engine: .classic)
        for i in stride(from: 0, to: out.count, by: 37) { XCTAssertEqual(out[i], sine[i], accuracy: 2e-3) }
    }

    /// The top note on the factory saw: nothing above Nyquist folds back. 4186 Hz's 5th harmonic
    /// (20.9 kHz) may sound; its 6th (25.1 kHz) would fold to 22.9 kHz, its 7th to 18.7 kHz.
    func testAHighNoteDoesNotAlias() {
        let saw: Float = 2.0 / 7
        let out = Array(render(position: saw, pitch: 108, frames: 9_600)[960...])
        let fundamental = magnitude(out, hertz: 4_186)
        XCTAssertGreaterThan(fundamental, 0.1)
        for alias: Float in [22_884, 18_698, 14_512] {
            XCTAssertLessThan(magnitude(out, hertz: alias), fundamental * 0.01, "folded energy at \(alias) Hz")
        }
    }

    func testEveryPositionSoundsAndStaysFinite() {
        for position: Float in [0, 0.13, 0.5, 0.77, 1, .nan] {
            let out = render(position: position, frames: 4_800)
            XCTAssertTrue(out.allSatisfy(\.isFinite), "\(position)")
            XCTAssertGreaterThan(out.map { abs($0) }.max() ?? 0, 0.3, "\(position)")
            XCTAssertLessThan(out.map { abs($0) }.max() ?? 2, 1.3, "\(position)")
        }
    }

    func testThePitchOfASampleIsFound() throws {
        let tone = sweep()
        let period = try XCTUnwrap(WavetableAnalysis.period(of: tone, around: 24_000, sampleRate: 48_000))
        XCTAssertEqual(period, 48_000 / 220, accuracy: 0.5)
        XCTAssertNil(WavetableAnalysis.period(of: [Float](repeating: 0, count: 48_000), around: 24_000, sampleRate: 48_000))
    }

    /// A sample becomes its cycles: the first as dark as the file's start, the last as bright as its
    /// end, each one period of the note — and the same file always gives the same table.
    func testASampleIsCutIntoItsCycles() throws {
        let buffer = try XCTUnwrap(SampleBuffer(samples: sweep(), sampleRate: 48_000))
        let bank = try XCTUnwrap(WavetableBank(sample: buffer, frames: 8))
        XCTAssertEqual(bank.frameCount, 8)
        let again = try XCTUnwrap(WavetableBank(sample: buffer, frames: 8))
        let n = WavetableBank.cycleLength
        for frame in 0..<8 {
            for i in stride(from: 0, to: n, by: 97) {
                XCTAssertEqual(bank.value(frame: frame, level: 0, at: i), again.value(frame: frame, level: 0, at: i))
            }
        }
        // One period per cycle: the energy sits on harmonic 1, not on a half or a double.
        func harmonic(_ frame: Int, _ h: Int) -> Float {
            let cycle = (0..<n).map { bank.value(frame: frame, level: 0, at: $0) }
            return WavetableAnalysis.spectrum(of: cycle).sine.indices.contains(h - 1)
                ? hypotf(WavetableAnalysis.spectrum(of: cycle).sine[h - 1], WavetableAnalysis.spectrum(of: cycle).cosine[h - 1]) : 0
        }
        XCTAssertGreaterThan(harmonic(0, 1), 0.5)
        XCTAssertLessThan(harmonic(0, 3), harmonic(7, 3), "the end of the file is brighter")
        XCTAssertGreaterThan(harmonic(7, 3), 0.05)
        // Starts at a rising zero crossing, so the loop has no seam.
        XCTAssertEqual(bank.value(frame: 4, level: 0, at: 0), 0, accuracy: 0.05)
    }

    /// Between two cycles the synth mixes them point by point, so two neighbours cut at
    /// different places of the wave cancel part of each other. A second partial that drifts half
    /// a hertz against the first gives the wave a second rising zero crossing per period for part
    /// of the file, and a cut at the nearest crossing lands half a period off from its neighbour.
    func testNeighbouringCyclesOfAChangingSoundLineUpSoTheirMixKeepsItsLevel() throws {
        let tone = (0..<96_000).map { (index: Int) -> Float in
            let t = Double(index) / 48_000
            let note = sin(2 * Double.pi * 110 * t)
            let layer = 0.9 * sin(2 * Double.pi * 220.5 * t)
            return Float((note + layer) * 0.5)
        }
        let buffer = try XCTUnwrap(SampleBuffer(samples: tone, sampleRate: 48_000))
        let bank = try XCTUnwrap(WavetableBank(sample: buffer, frames: 64))
        let n = WavetableBank.cycleLength
        func level(_ points: [Float]) -> Float {
            let energy = points.reduce(Float(0)) { (sum: Float, x: Float) -> Float in sum + x * x }
            return (energy / Float(points.count)).squareRoot()
        }
        var worst = Float.infinity
        var worstFrame = 0
        for frame in 1..<bank.frameCount {
            let before = (0..<n).map { (i: Int) -> Float in bank.value(frame: frame - 1, level: 0, at: i) }
            let after = (0..<n).map { (i: Int) -> Float in bank.value(frame: frame, level: 0, at: i) }
            let mix = (0..<n).map { (i: Int) -> Float in (before[i] + after[i]) / 2 }
            let alone = (level(before) + level(after)) / 2
            XCTAssertGreaterThan(alone, 0.1, "frame \(frame) is silent")
            let decibels = 20 * log10f(level(mix) / alone)
            if decibels < worst {
                worst = decibels
                worstFrame = frame
            }
        }
        XCTAssertGreaterThan(worst, -1, "frames \(worstFrame - 1) and \(worstFrame) lose \(worst) dB in their mix")
    }

    /// `aligned` counts the turns of the transform it is handed: `FFT` rounds a size up to a power
    /// of two, so a request of 6 000 gets 8 192 turns, and a table read with 6 000 of them would
    /// pick its turn from a transform that never ran.
    func testAlignmentTurnsACycleBackWithATransformOfAnySize() {
        let count = WavetableBank.cycleLength / 4
        var original = (sine: [Float](repeating: 0, count: count), cosine: [Float](repeating: 0, count: count))
        for h in 1...12 {
            original.sine[h - 1] = 1 / Float(h)
            original.cosine[h - 1] = h % 3 == 0 ? 0.3 / Float(h) : 0
        }
        let delta = 2 * Double.pi * 0.2371
        var turned = original
        for h in 1...count {
            let angle = -Double(h) * delta
            let along = Float(cos(angle)), across = Float(sin(angle))
            turned.sine[h - 1] = original.sine[h - 1] * along - original.cosine[h - 1] * across
            turned.cosine[h - 1] = original.sine[h - 1] * across + original.cosine[h - 1] * along
        }
        for size in [4_096, 6_000, 8_192] {
            let back = WavetableAnalysis.aligned(turned, to: original, using: FFT(size: size))
            for h in 1...12 {
                XCTAssertEqual(back.sine[h - 1], original.sine[h - 1], accuracy: 0.01, "size \(size), harmonic \(h)")
                XCTAssertEqual(back.cosine[h - 1], original.cosine[h - 1], accuracy: 0.01, "size \(size), harmonic \(h)")
            }
        }
    }

    /// A turned cycle need not start at zero (`aligned`). One that starts at its peak still begins
    /// quietly: the amp envelope rises from zero over at least 1 ms (`Envelope.Settings`), as it
    /// does for a square. Without that rise the first sample would jump by more than half the peak.
    /// The bound holds at 220 Hz: far above it, a full-scale cycle alone steps by more than 0.1.
    func testANoteOnACycleThatStartsAtItsPeakBeginsQuietly() {
        let count = WavetableBank.cycleLength / 4
        var peakFirst = (sine: [Float](repeating: 0, count: count), cosine: [Float](repeating: 0, count: count))
        peakFirst.cosine[0] = 1
        let bank = WavetableBank(spectra: [peakFirst])
        XCTAssertEqual(bank.value(frame: 0, level: 0, at: 0), 1, accuracy: 1e-4, "the cycle starts at its peak")
        let out = render(position: 0, pitch: 57, frames: 4_800, bank: bank)
        XCTAssertTrue(out.allSatisfy(\.isFinite))
        var steepest: Float = abs(out[0])
        for i in 1..<96 { steepest = Swift.max(steepest, abs(out[i] - out[i - 1])) }
        XCTAssertLessThan(steepest, 0.1, "the first 2 ms step by at most \(steepest)")
        let held: [Float] = Array(out[2_400...])
        XCTAssertGreaterThan(held.map { abs($0) }.max() ?? 0, 0.9, "and the note then sounds at its peak")
    }

    func testASilentSampleMakesNoTable() throws {
        let buffer = try XCTUnwrap(SampleBuffer(samples: [Float](repeating: 0, count: 48_000), sampleRate: 48_000))
        XCTAssertNil(WavetableBank(sample: buffer, frames: 16))
    }

    /// A drum or a noise has no pitch: it is still cut, at a fixed cycle length, and plays.
    func testANoiseIsCutAtTheFallbackLength() throws {
        var seed: UInt32 = 7
        let noise = (0..<24_000).map { (_: Int) -> Float in
            seed = seed &* 1_664_525 &+ 1_013_904_223
            return Float(Int32(bitPattern: seed)) / 2_147_483_648 * 0.5
        }
        let buffer = try XCTUnwrap(SampleBuffer(samples: noise, sampleRate: 48_000))
        let bank = try XCTUnwrap(WavetableBank(sample: buffer, frames: 4))
        let out = render(position: 0.5, frames: 4_800, bank: bank)
        XCTAssertTrue(out.allSatisfy(\.isFinite))
        XCTAssertGreaterThan(out.map { abs($0) }.max() ?? 0, 0.1)
    }
}
