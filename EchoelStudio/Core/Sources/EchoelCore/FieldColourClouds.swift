import Foundation

/// Twelve fixed colour positions over an octave, illuminated by measured spectral partials.
/// The positions are display samples, not quantized notes: energy is shared continuously between
/// neighbouring positions, including the wrap. Octave-equivalent frequencies share a position.
/// No microphone, sensor inference, additional clock, or audio-thread work is needed here.
public struct FieldColourClouds: Equatable, Sendable {
    public struct Input: Equatable, Sendable {
        public let frequencies: SIMD8<Double>
        public let amplitudes: SIMD8<Double>
        public let count: Int

        public init(frequencies: SIMD8<Double> = .zero, amplitudes: SIMD8<Double> = .zero, count: Int = 0) {
            self.frequencies = frequencies
            self.amplitudes = amplitudes
            self.count = min(8, max(0, count))
        }
        public static let silence = Input()
    }

    public struct Shown: Equatable, Sendable {
        public fileprivate(set) var weights = SIMD16<Float>(repeating: 0)
        public init() {}
    }

    public static let count = 12
    public static let referenceHz = 440 * pow(2, -9.0 / 12)
    public static let centreRadius = 0.30
    public static let cloudRadius = 0.205
    /// Slow light is bounded per second, independent of input rate; a small, fast accent makes
    /// a touch audible/visible promptly. The fast part alone cannot cause a general flash.
    public static let slowGain = 0.44
    public static let fastGain = 0.035
    public static let slowRate = 0.35
    public static let accentTime = 0.09
    public static let maximumStep = 0.1
    /// Use the canonical octave colour, then a fixed neutral share for the display gamut and
    /// chromaticity margin. A red channel cannot constitute 80% of any positive RGB mixture.
    public static let neutralShare = 0.30
    public static let neutralLevel = 0.65

    public static let colours: [ToneLight.RGB] = (0..<count).map { index in
        let raw = ToneLight.colour(forToneHz: referenceHz * pow(2, Double(index) / Double(count)))
        let peak = max(raw.peak, 1e-9)
        let grey = neutralShare * neutralLevel
        return ToneLight.RGB(red: (1 - neutralShare) * raw.red / peak + grey,
                             green: (1 - neutralShare) * raw.green / peak + grey,
                             blue: (1 - neutralShare) * raw.blue / peak + grey)
    }

    public static let centres: [SIMD2<Double>] = (0..<count).map { index in
        let angle = Double(index) * 2 * Double.pi / Double(count)
        return SIMD2(centreRadius * sin(angle), centreRadius * cos(angle))
    }

    private var held = SIMD16<Double>(repeating: 0)
    private var accent = SIMD16<Double>(repeating: 0)
    public init() {}

    /// Each partial contributes squared linear amplitude, continuously split on the octave circle.
    /// A fixed -60 to -6 dBFS display scale avoids normalizing background noise into a bright scene.
    public static func targets(_ input: Input, spanningSpectrum: Bool = false) -> SIMD16<Double> {
        var power = SIMD16<Double>(repeating: 0)
        for index in 0..<input.count {
            let hz = input.frequencies[index], amp = input.amplitudes[index]
            guard hz.isFinite, (20...20_000).contains(hz), amp.isFinite, amp > 0 else { continue }
            let octave = log2(hz / referenceHz)
            // The voxel grid shares the power and dB scale, but runs from bass to treble.
            let phase = spanningSpectrum
                ? min(Double(count - 1), log2(hz / 20) / log2(1_000.0) * Double(count - 1))
                : (octave - floor(octave)) * Double(count)
            let base = min(count - 1, Int(floor(phase)))
            let share = min(1, max(0, phase - Double(base)))
            let energy = min(1, amp) * min(1, amp)
            power[base] += (1 - share) * energy
            power[(base + 1) % count] += share * energy
        }
        var out = SIMD16<Double>(repeating: 0)
        for index in 0..<count where power[index] > 1e-6 {
            out[index] = min(1, max(0, (10 * log10(power[index]) + 60) / 54))
        }
        return out
    }

    /// Geometry is fixed even in normal mode. Reduce Motion also removes the fast accent.
    public mutating func step(_ input: Input, after seconds: Double, still: Bool) -> Shown {
        let elapsed = seconds.isFinite ? min(Self.maximumStep, max(0, seconds)) : 0
        let goal = Self.targets(input)
        let room = Self.slowRate * elapsed
        let mix = -expm1(-elapsed / Self.accentTime)
        var out = Shown()
        for index in 0..<Self.count {
            held[index] += min(room, max(-room, goal[index] - held[index]))
            accent[index] += ((still ? 0 : goal[index]) - accent[index]) * mix
            out.weights[index] = Float(Self.slowGain * held[index] + Self.fastGain * accent[index])
        }
        return out
    }

    /// The pure mirror of the GPU look. Fixed nonnegative spatial weights normalized by at least
    /// their sum preserve the luminance-rate and chromaticity bounds of the individual lights.
    /// In silence every cloud fades to black. The scene is not mixed with other Field looks until
    /// the composite has its own output-level flash acceptance.
    public static func colour(u: Double, v: Double, aspect: Double, shown: Shown) -> ToneLight.RGB {
        guard u.isFinite, v.isFinite, aspect.isFinite, aspect > 0 else { return ToneLight.RGB(grey: 0) }
        let side = min(1, aspect)
        let point = SIMD2((u - 0.5) * aspect / side, (v - 0.5) / side)
        var sum = SIMD3<Double>(repeating: 0)
        var coverage = 0.0
        for index in 0..<count {
            let d = point - centres[index]
            let q = max(0, 1 - (d.x * d.x + d.y * d.y) / (cloudRadius * cloudRadius))
            let shape = q * q * (3 - 2 * q)
            let c = colours[index]
            sum += SIMD3(c.red, c.green, c.blue) * (shape * Double(shown.weights[index]))
            coverage += shape
        }
        sum /= max(1, coverage)
        return ToneLight.RGB(red: sum.x, green: sum.y, blue: sum.z)
    }
}
