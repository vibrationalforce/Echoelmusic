import Foundation

/// Character from harmonics: two generators add overtones to the sound, each fed only from the
/// part of it above its own frequency, so a bass can stay clean while the mids gain warmth or the
/// top gains bite. The sound itself passes untouched; the overtones are added to it.
///
/// - **Even** adds the 2nd harmonic, an octave up: the warmth of a driven transistor.
/// - **Odd** adds the 3rd harmonic, an octave and a fifth up: the edge of a symmetric clip.
///
/// A generator follows its feed's level `e` (a peak follower: at once up, 80 ms down) and plays
/// the Chebyshev polynomial of its harmonic on the feed's ratio to it, `e·T₂(x/e)` = `2x²/e − e` or
/// `e·T₃(x/e)` = `4x³/e² − 3x`, with the ratio held to ±1. For a steady tone of amplitude `A` that
/// is exactly `A·cos 2θ` or `A·cos 3θ`: the one harmonic, no other, and nothing taken from the
/// tone. `drive` (0 … 24 dB) sets how the harmonic grows with the level, as in a circuit: weighted
/// by `w = tanh(g·e) / tanh(g)` once for the 2nd and twice for the 3rd, so at a low drive a
/// quiet sound gains almost none (the 2nd grows with `A²`, the 3rd with `A³`, a weak curve's law)
/// and at a high drive every level gains about as much. `level` (0 … 1) sets the harmonic up to
/// half the feed's amplitude (−6 dB).
///
/// **Little aliasing, no latency.** Before the polynomial, the feed passes an 8th-order
/// Butterworth low-pass at 0.75 of the band a harmonic can come from without passing half the
/// sample rate (fs/4 for the 2nd, fs/6 for the 3rd: 9 and 6 kHz at 48 kHz): a polynomial makes no
/// overtone above its own order, so what is made from below the corner stays below half the sample
/// rate, and what lies far above it is too quiet, and weighs too little, to fold back audibly. The
/// 2nd of a sound above 9 kHz and the 3rd of one above 6 kHz would sit above 18 kHz anyway. What a
/// fast change of level adds around it is small and falls with the follower's 80 ms. A 10 Hz
/// high-pass takes out the offset the 2nd leaves while a level changes. `frequency` (20 Hz … 8 kHz, first order) sets where a generator starts to listen.
/// `channels` runs both on the two sides, on the mid only or on the side only.
///
/// A bad sample comes out as silence and empties the filters, and so does a sample too loud for a
/// `Float` to carry on. Owned by the render thread: set `settings` and call `process` from that
/// thread. Nothing allocates.
public final class Harmonics: @unchecked Sendable {
    /// The names of `Settings.channels`, index 0 first.
    public static let channelNames = ["Stereo", "Mid", "Side"]
    /// The most a drive raises a generator's weighting, in dB. Computed, like `maximumShare`: the
    /// render thread reads both when a setting changes, and a stored static is made on first use,
    /// behind a lock.
    public static var maximumDriveDecibels: Double { 24 }
    /// The harmonic at `level` 1, as a share of the feed's amplitude.
    public static var maximumShare: Double { 0.5 }
    /// How fast a generator's level follower falls, in seconds.
    static let followerReleaseSeconds = 0.08
    /// The low-pass before a generator, as a share of `fs / (2 · order)`.
    static let guardShare = 0.75
    /// The qualities of an 8th-order Butterworth's four sections.
    static let guardQualities = (0.509_795_6, 0.601_344_9, 0.899_976_2, 2.562_915_4)

    public struct Settings: Equatable, Codable, Sendable {
        /// How the 2nd harmonic grows with the level, 0 … 1 (0 dB … 24 dB).
        public var evenDrive: Double
        /// Where the even generator starts to listen, 20 … 8 000 Hz.
        public var evenFrequency: Double
        /// How much 2nd harmonic is added, 0 … 1 (up to half the feed's amplitude).
        public var evenLevel: Double
        /// How the 3rd harmonic grows with the level, 0 … 1 (0 dB … 24 dB).
        public var oddDrive: Double
        /// Where the odd generator starts to listen, 20 … 8 000 Hz.
        public var oddFrequency: Double
        /// How much 3rd harmonic is added, 0 … 1 (up to half the feed's amplitude).
        public var oddLevel: Double
        /// Which part of the sound gains them: an index of `Harmonics.channelNames`, 0 … 2.
        public var channels: Int
        /// The level after it all, −12 … 12 dB.
        public var output: Double

        public init(evenDrive: Double = 0.5, evenFrequency: Double = 150, evenLevel: Double = 0.4,
                    oddDrive: Double = 0.4, oddFrequency: Double = 1_000, oddLevel: Double = 0.2,
                    channels: Int = 0, output: Double = 0) {
            self.evenDrive = evenDrive
            self.evenFrequency = evenFrequency
            self.evenLevel = evenLevel
            self.oddDrive = oddDrive
            self.oddFrequency = oddFrequency
            self.oddLevel = oddLevel
            self.channels = channels
            self.output = output
        }

        /// Every value inside its range; non-finite values take the default.
        public var clamped: Settings {
            let base = Settings()
            func clamp(_ value: Double, _ range: ClosedRange<Double>, _ fallback: Double) -> Double {
                value.isFinite ? Swift.min(Swift.max(value, range.lowerBound), range.upperBound) : fallback
            }
            return Settings(evenDrive: clamp(evenDrive, 0...1, base.evenDrive),
                            evenFrequency: clamp(evenFrequency, 20...8_000, base.evenFrequency),
                            evenLevel: clamp(evenLevel, 0...1, base.evenLevel),
                            oddDrive: clamp(oddDrive, 0...1, base.oddDrive),
                            oddFrequency: clamp(oddFrequency, 20...8_000, base.oddFrequency),
                            oddLevel: clamp(oddLevel, 0...1, base.oddLevel),
                            channels: Swift.min(Swift.max(channels, 0), 2), output: clamp(output, -12...12, base.output))
        }
    }

    /// A biquad's coefficients (RBJ, `a0` divided out).
    struct Biquad {
        var b0 = 1.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0

        /// A Butterworth-section low-pass at `hz` with quality `q`.
        static func lowPass(_ hz: Double, q: Double, sampleRate: Double) -> Biquad {
            let w = 2 * Double.pi * hz / sampleRate
            let alpha = Foundation.sin(w) / (2 * q)
            let c = Foundation.cos(w)
            let a0 = 1 + alpha
            return Biquad(b0: (1 - c) / 2 / a0, b1: (1 - c) / a0, b2: (1 - c) / 2 / a0, a1: -2 * c / a0, a2: (1 - alpha) / a0)
        }
    }

    /// One generator on one channel: its filters' memories and its level follower.
    struct Generator {
        var highPass = 0.0
        /// The four low-pass sections' memories.
        var m = (0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0)
        var level = 0.0
        var previous = 0.0
        var blocked = 0.0

        /// One section in transposed direct form II; a tiny memory flushes to zero.
        @inline(__always)
        static func section(_ x: Double, _ c: Biquad, _ z1: inout Double, _ z2: inout Double) -> Double {
            let y = c.b0 * x + z1
            z1 = c.b1 * x - c.a1 * y + z2
            z2 = c.b2 * x - c.a2 * y
            if Swift.abs(z1) < 1e-30 { z1 = 0 }
            if Swift.abs(z2) < 1e-30 { z2 = 0 }
            return y
        }

        /// The four sections in a row.
        @inline(__always)
        mutating func guardFilter(_ x: Double, _ c: (Biquad, Biquad, Biquad, Biquad)) -> Double {
            let a = Self.section(x, c.0, &m.0, &m.1)
            let b = Self.section(a, c.1, &m.2, &m.3)
            let d = Self.section(b, c.2, &m.4, &m.5)
            return Self.section(d, c.3, &m.6, &m.7)
        }
    }

    public var settings: Settings {
        didSet {
            settings = settings.clamped
            coefficients()
        }
    }

    public let sampleRate: Double
    private var evenFeed = 0.0, oddFeed = 0.0
    private var evenGain = 1.0, oddGain = 1.0
    private var evenNorm = 1.0, oddNorm = 1.0
    private var evenShare = 0.0, oddShare = 0.0
    private var outputGain = 1.0
    private let release: Double
    private let blocker: Double
    private let evenGuard: (Biquad, Biquad, Biquad, Biquad)
    private let oddGuard: (Biquad, Biquad, Biquad, Biquad)
    /// Even and odd generators of the two channels (left or mid, right or side).
    private var generators = (Generator(), Generator(), Generator(), Generator())

    public init(sampleRate: Double, settings: Settings = Settings()) {
        let rate = sampleRate > 0 && sampleRate.isFinite ? sampleRate : 48_000
        self.sampleRate = rate
        release = Foundation.exp(-1 / (Self.followerReleaseSeconds * rate))
        blocker = Foundation.exp(-2 * Double.pi * 10 / rate)
        func guardPair(order: Double) -> (Biquad, Biquad, Biquad, Biquad) {
            let hz = Self.guardShare * rate / (2 * order)
            let q = Self.guardQualities
            return (.lowPass(hz, q: q.0, sampleRate: rate), .lowPass(hz, q: q.1, sampleRate: rate),
                    .lowPass(hz, q: q.2, sampleRate: rate), .lowPass(hz, q: q.3, sampleRate: rate))
        }
        evenGuard = guardPair(order: 2)
        oddGuard = guardPair(order: 3)
        self.settings = settings.clamped
        coefficients()
    }

    private func coefficients() {
        // A first-order TPT high-pass: `g / (1 + g)` with `g = tan(π f / fs)`.
        func feed(_ hz: Double) -> Double {
            let g = Foundation.tan(Double.pi * Swift.min(hz, 0.45 * sampleRate) / sampleRate)
            return g / (1 + g)
        }
        evenFeed = feed(settings.evenFrequency)
        oddFeed = feed(settings.oddFrequency)
        evenGain = Foundation.pow(10, settings.evenDrive * Self.maximumDriveDecibels / 20)
        oddGain = Foundation.pow(10, settings.oddDrive * Self.maximumDriveDecibels / 20)
        evenNorm = 1 / Foundation.tanh(evenGain)
        oddNorm = 1 / Foundation.tanh(oddGain)
        evenShare = Self.maximumShare * settings.evenLevel
        oddShare = Self.maximumShare * settings.oddLevel
        outputGain = Foundation.pow(10, settings.output / 20)
    }

    /// Silence again: every filter and follower empty.
    public func reset() {
        generators = (Generator(), Generator(), Generator(), Generator())
    }

    /// The harmonic of `order` (2 or 3) that the generator `g` makes from `x` now.
    @inline(__always)
    private func harmonic(_ x: Double, order: Int, _ g: inout Generator) -> Double {
        let even = order == 2
        // The feed: above the generator's frequency (first-order high-pass) …
        let v = (x - g.highPass) * (even ? evenFeed : oddFeed)
        let low = v + g.highPass
        g.highPass = low + v
        // … and below where its harmonic would pass half the sample rate.
        let pair = even ? evenGuard : oddGuard
        let feed = g.guardFilter(x - low, pair)
        let magnitude = Swift.abs(feed)
        g.level = magnitude > g.level ? magnitude : magnitude + (g.level - magnitude) * release
        if g.level < 1e-9 { g.level = 0 }
        let e = g.level
        var made = 0.0
        if e > 0 {
            let r = Swift.min(Swift.max(feed / e, -1), 1)
            let w = Foundation.tanh((even ? evenGain : oddGain) * e) * (even ? evenNorm : oddNorm)
            made = even ? e * (2 * r * r - 1) * w : e * r * (4 * r * r - 3) * w * w
        }
        let share = even ? evenShare : oddShare
        guard even else { return share * made }
        // A 10 Hz one-pole high-pass: the 2nd's offset out while a level changes.
        let out = made - g.previous + blocker * g.blocked
        g.previous = made
        g.blocked = Swift.abs(out) < 1e-30 ? 0 : out
        return share * g.blocked
    }

    /// Processes `frames` samples in place.
    public func process(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int) {
        let channels = settings.channels
        var g = generators
        for i in 0..<frames {
            let inLeft = left[i], inRight = right[i]
            guard inLeft.isFinite, inRight.isFinite else {
                left[i] = 0
                right[i] = 0
                g = (Generator(), Generator(), Generator(), Generator())
                continue
            }
            let l = Double(inLeft), r = Double(inRight)
            let outLeft: Double, outRight: Double
            switch channels {
            case 1, 2:
                // Mid and side; only the one chosen gains overtones.
                var mid = (l + r) / 2, side = (l - r) / 2
                if channels == 1 {
                    mid += harmonic(mid, order: 2, &g.0) + harmonic(mid, order: 3, &g.1)
                } else {
                    side += harmonic(side, order: 2, &g.2) + harmonic(side, order: 3, &g.3)
                }
                outLeft = mid + side
                outRight = mid - side
            default:
                outLeft = l + harmonic(l, order: 2, &g.0) + harmonic(l, order: 3, &g.1)
                outRight = r + harmonic(r, order: 2, &g.2) + harmonic(r, order: 3, &g.3)
            }
            let playedLeft = Float(outLeft * outputGain), playedRight = Float(outRight * outputGain)
            guard playedLeft.isFinite, playedRight.isFinite else {
                left[i] = 0
                right[i] = 0
                g = (Generator(), Generator(), Generator(), Generator())
                continue
            }
            left[i] = playedLeft
            right[i] = playedRight
        }
        generators = g
    }
}
