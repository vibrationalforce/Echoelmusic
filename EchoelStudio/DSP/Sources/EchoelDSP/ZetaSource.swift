import Foundation

/// The 29 positive imaginary parts of nontrivial zeta zeros below 100, divided by
/// the first (14.134725141734695). These are frequency ratios, in ascending order.
/// Reproduce with mpmath: im(zetazero(n)) / im(zetazero(1)), n = 1 ... 29.
public enum ZetaSpectrum {
    public static let partialCount = 29
    fileprivate static let ratios: SIMD32<Float> = [
        1, 1.4872620039, 1.7694618982, 2.1524915285,
        2.3300815019, 2.6591375341, 2.8949073011, 3.0652929467,
        3.3962564111, 3.5213866544, 3.7475310589, 3.9934450179,
        4.1986698296, 4.3037114563, 4.6065659852, 4.7457456623,
        4.9202514385, 5.0985892511, 5.3559365279, 5.4578238555,
        5.6129407700, 5.8657228933, 5.9948454696, 6.1851414680,
        6.2830447934, 6.5435937624, 6.6963696210, 6.7826316583,
        6.9920846162, 0, 0, 0 // three unused SIMD lanes
    ]

    /// One-based partial number, with invalid numbers returning zero. The first
    /// stays at the played pitch throughout, including bends and custom tunings.
    public static func ratio(partial: Int, morph: Float) -> Float {
        guard partial >= 1, partial <= partialCount else { return 0 }
        let mix = morph.isFinite ? Swift.min(1, Swift.max(0, morph)) : 0.5
        return interpolated(harmonic: Float(partial), zeta: ratios[partial - 1], mix: mix)
    }

    @inline(__always)
    fileprivate static func interpolated(harmonic: Float, zeta: Float, mix: Float) -> Float {
        harmonic * (1 - mix) + zeta * mix
    }

    /// The golden angle scatters neighbouring partials across the stereo field.
    /// Positive is right. The fundamental always sits in the centre.
    public static func pan(partial: Int) -> Float {
        guard partial >= 1, partial <= partialCount else { return 0 }
        return 0.4 * sinf(2.39996323 * Float(partial - 1))
    }
}

/// One value per voice. All banks live inline, including the independent phases,
/// so a render, a reset and a switch to Zeta require no new storage.
struct ZetaSource: Sendable {
    private static let start: SIMD32<Double> = {
        var result = SIMD32<Double>()
        for index in 0..<ZetaSpectrum.partialCount {
            let n = Double(index + 1)
            let turns = n * n * 0.61803398875
            result[index] = turns - turns.rounded(.down)
        }
        return result
    }()

    /// The reference sound's soft roll-off, normalised for one sine's mono power.
    private static let levels: SIMD32<Float> = {
        var result = SIMD32<Float>()
        var power: Float = 0
        for index in 0..<ZetaSpectrum.partialCount {
            let weight = powf(Float(index + 1), -0.89) * expf(-0.024 * Float(index))
            result[index] = weight
            power += weight * weight
        }
        return result / power.squareRoot()
    }()

    private static let placement: SIMD32<Float> = {
        var result = SIMD32<Float>()
        for index in 0..<ZetaSpectrum.partialCount {
            result[index] = ZetaSpectrum.pan(partial: index + 1)
        }
        return result
    }()

    // Warm the constants when building a voice, off the audio thread.
    private var phases = Self.start
    // Four inline banks of 32 adjacent Floats. The last holds the current sample
    // of each oscillator, so the first pass has no reduction dependencies.
    private var lanes = (ZetaSpectrum.ratios, Self.levels, Self.placement, SIMD32<Float>())
    var side: Float = 0

    mutating func reset() {
        phases = Self.start
        side = 0
    }

    /// Mid and side share the same 29 oscillators. Changing Character or bending
    /// the note moves only the increments. Double keeps low notes in tune across
    /// long holds. Taper the top 15% below Nyquist and silence all higher partials.
    @inline(__always)
    mutating func next(character: Float, dt: Float) -> Float {
        side = 0
        guard dt.isFinite, dt > 0, dt < 0.5 else { return 0 }
        let mix = character.isFinite ? Swift.min(1, Swift.max(0, character)) : 0.5
        // Like DDSPSource, read plain lanes. Dynamic SIMD32 subscripts inside
        // the sample loop otherwise copy whole vectors for each partial.
        let pair = withUnsafeMutablePointer(to: &phases) { storage in
            storage.withMemoryRebound(to: Double.self, capacity: 32) { phase in
                withUnsafeMutablePointer(to: &lanes) { banks in
                    banks.withMemoryRebound(to: Float.self, capacity: 128) { ratios in
                        Self.render(phases: phase, ratios: ratios, mix: mix, dt: dt)
                    }
                }
            }
        }
        side = pair.1
        return pair.0
    }

    @inline(__always)
    private static func render(phases: UnsafeMutablePointer<Double>, ratios: UnsafeMutablePointer<Float>,
                               mix: Float, dt: Float) -> (Float, Float) {
        let levels = ratios + 32, pans = levels + 32, heard = pans + 32
        // The extra three padded lanes are silent. A fixed-size first pass
        // lets the compiler vectorise the independent oscillator updates.
        for index in 0..<32 {
            let ratio = ZetaSpectrum.interpolated(harmonic: Float(index + 1), zeta: ratios[index], mix: mix)
            let step = Swift.min(0.5, ratio * dt)
            let t = Swift.min(1, (0.5 - step) * DDSPSource.taperScale)
            let taper = t * t * (3 - 2 * t)
            let phase = phases[index] + Double(step)
            phases[index] = phase >= 1 ? phase - 1 : phase
            heard[index] = DDSPSource.sine(Float(phases[index])) * (levels[index] * taper)
        }
        var mid: Float = 0, stereo: Float = 0
        for i in 0..<ZetaSpectrum.partialCount {
            mid += heard[i]
            stereo += heard[i] * pans[i]
        }
        return (mid, stereo)
    }
}
