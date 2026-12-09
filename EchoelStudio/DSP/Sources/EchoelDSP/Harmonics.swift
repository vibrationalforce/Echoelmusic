import Foundation

/// Character from harmonics: two generators add overtones to the sound, each fed only from the
/// part of it above its own frequency, so a bass can stay clean while the mids gain warmth or the
/// top gains bite. The sound itself passes untouched; the overtones are added to it.
///
/// - **Even** adds the 2nd harmonic, an octave up: the warmth of a driven transistor.
/// - **Odd** adds the 3rd harmonic, an octave and a fifth up: the edge of a symmetric clip.
///
/// **How a harmonic is made.** A generator turns its feed into two signals a quarter cycle apart,
/// `i` and `q` (two all-pass chains, see `quarterCyclePair`): together they are the feed as a
/// turning pointer of length `m = √(i² + q²)` at an angle `φ`. The 2nd harmonic is that pointer at
/// twice the angle, `m·cos 2φ` = `(i² − q²) / m`, the 3rd at three times, `m·cos 3φ` =
/// `i·(i² − 3q²) / m²`. Neither has a part that is the feed itself or its level: a steady tone of
/// amplitude `A` gains exactly `A·cos 2θ` or `A·cos 3θ`, two tones gain their overtones and the
/// tones at their sums, and when the feed ends the harmonic ends with it. The division is by a
/// follower of `m` (at once up, 80 ms down) instead of `m` itself, so a sound that beats is not
/// divided by its own beat.
///
/// `drive` (0 … 24 dB) sets how the harmonic grows with the level, as in a circuit: weighted by
/// `w = tanh(g·e) / tanh(g)` once for the 2nd and twice for the 3rd, so at a low drive a quiet
/// sound gains almost none (the 2nd grows with `A²`, the 3rd with `A³`, a weak curve's law) and at
/// a high drive every level gains about as much. `level` (0 … 1) sets the harmonic up to half the
/// feed's amplitude (−6 dB).
///
/// **Little aliasing, no latency.** Before the pair, the feed passes an 8th-order Butterworth
/// low-pass at 9 kHz for the 2nd and 6 kHz for the 3rd (lower where the sample rate asks for it:
/// 0.75 of the band a harmonic can come from without passing half the sample rate), so what is
/// made stays below half the sample rate, and from 48 kHz up a generator listens to the same band
/// at every rate. `frequency` (20 Hz … 8 kHz, first order) sets where a generator starts to listen.
/// `channels` runs both on the two sides, on the mid only or on the side only.
///
/// After the sound ends the generators ring on for up to a fifth of a second (`tailSeconds`),
/// longest with a low `frequency`. A generator listens to no sample louder than `feedLimit`, so one
/// wild sample does not fill its filters, and its follower is back within a second. A
/// bad sample comes out as silence and empties the filters, and so does a sample too loud for a
/// `Float` to carry on. Owned by the render thread: set `settings` and call `process` from that
/// thread. Nothing allocates after `init`.
public final class Harmonics: @unchecked Sendable {
    /// The names of `Settings.channels`, index 0 first.
    public static let channelNames = ["Stereo", "Mid", "Side"]
    /// The most a drive raises a generator's weighting, in dB. Computed, like every static the
    /// render thread reads here: a stored static is made on first use, behind a lock.
    public static var maximumDriveDecibels: Double { 24 }
    /// The harmonic at `level` 1, as a share of the feed's amplitude.
    public static var maximumShare: Double { 0.5 }
    /// How long the generators sound on after their input ended, in seconds: under −100 dBFS by
    /// then, after a 20 Hz tone at full level with both generators listening from 20 Hz (measured:
    /// 145 ms at 44.1 kHz, less at higher rates and frequencies).
    public static var tailSeconds: Double { 0.2 }
    /// How fast a generator's level follower falls, in seconds.
    static var followerReleaseSeconds: Double { 0.08 }
    /// The low-pass before a generator, as a share of `fs / (2 · order)` …
    static var guardShare: Double { 0.75 }
    /// … and its highest corner in Hz, which it has from 48 kHz up.
    static func guardCeiling(order: Int) -> Double { order == 2 ? 9_000 : 6_000 }
    /// The qualities of an 8th-order Butterworth's four sections.
    static var guardQualities: (Double, Double, Double, Double) { (0.509_795_6, 0.601_344_9, 0.899_976_2, 2.562_915_4) }
    /// The all-pass sections of each chain of a generator's pair.
    static var pairSections: Int { 5 }
    /// From where up the pair is a quarter cycle apart, in Hz (and down to as far below half the
    /// sample rate): within half a degree at 48 kHz.
    static var pairEdge: Double { 15 }
    /// The loudest sample a generator listens to (+18 dBFS).
    static var feedLimit: Double { 8 }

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

    /// The coefficients of the two all-pass chains that turn a signal into two a quarter cycle
    /// apart: `sections` for the first chain, then `sections` for the second, which also waits one
    /// sample. Each section is `(c − z⁻²) / (1 − c·z⁻²)`.
    ///
    /// They are the two all-pass branches of an elliptic half-band low-pass (Valenzuela and
    /// Constantinides, 1983: the half-band filter as the sum of two all-passes), turned by a
    /// quarter of the sample rate: where the low-pass has its pass and its stop band, the two
    /// branches are in phase and opposed, so turned they are a quarter cycle apart from `edge` up
    /// to as far below half the sample rate. The branches' poles follow from the transition's
    /// width through the elliptic nome `q`, as the series below.
    static func quarterCyclePair(sections: Int, edge: Double, sampleRate: Double) -> [Double] {
        let count = 2 * sections
        let transition = Swift.min(Swift.max(2 * edge / sampleRate, 1e-5), 0.2)
        let tangent = Foundation.tan((0.5 - transition) * Double.pi / 2)
        let k = tangent * tangent
        let rootComplement = (1 - k * k).squareRoot().squareRoot()
        let e = 0.5 * (1 - rootComplement) / (1 + rootComplement)
        let q = e + 2 * Foundation.pow(e, 5) + 15 * Foundation.pow(e, 9) + 150 * Foundation.pow(e, 13)
        let order = Double(2 * count + 1)
        var all: [Double] = []
        for index in 1...count {
            var numerator = 0.0, denominator = 0.5
            for m in 0..<12 {
                let sign = m % 2 == 0 ? 1.0 : -1.0
                numerator += sign * Foundation.pow(q, Double(m * (m + 1)))
                    * Foundation.sin(Double(2 * m + 1) * Double(index) * Double.pi / order)
                if m > 0 {
                    denominator += sign * Foundation.pow(q, Double(m * m))
                        * Foundation.cos(Double(2 * m) * Double(index) * Double.pi / order)
                }
            }
            let root = numerator / denominator * Foundation.pow(q, 0.25)
            let w = root * root
            let x = ((1 - w * k) * (1 - w / k)).squareRoot() / (1 + w)
            all.append((1 - x) / (1 + x))
        }
        // In rising order they alternate between the two chains.
        return stride(from: 0, to: count, by: 2).map { all[$0] } + stride(from: 1, to: count, by: 2).map { all[$0] }
    }

    public var settings: Settings {
        didSet {
            settings = settings.clamped
            coefficients()
            // The generators that rested hold what they last heard: all start empty.
            if settings.channels != oldValue.channels { reset() }
        }
    }

    public let sampleRate: Double
    private var evenFeed = 0.0, oddFeed = 0.0
    private var evenGain = 1.0, oddGain = 1.0
    private var evenNorm = 1.0, oddNorm = 1.0
    private var evenShare = 0.0, oddShare = 0.0
    private var outputGain = 1.0
    private let release: Double
    private let evenGuard: (Biquad, Biquad, Biquad, Biquad)
    private let oddGuard: (Biquad, Biquad, Biquad, Biquad)
    /// The pair's coefficients: the first chain's, then the second's.
    private let pair: UnsafeMutablePointer<Double>
    /// The four generators' memories, `memoryStride` each: the even and the odd generator of the
    /// first channel (left or mid), then those of the second (right or side).
    private let memory: UnsafeMutablePointer<Double>

    // One generator's memory: the high-pass, the low-pass's four sections, the follower, the
    // second chain's last sample, then the two chains' (input and every section's last two).
    private static var guardAt: Int { 1 }
    private static var levelAt: Int { 9 }
    private static var waitAt: Int { 10 }
    private static var firstChainAt: Int { 11 }
    private static var chainLength: Int { 2 * (pairSections + 1) }
    private static var secondChainAt: Int { firstChainAt + chainLength }
    private static var memoryStride: Int { secondChainAt + chainLength }
    private static var generatorCount: Int { 4 }

    public init(sampleRate: Double, settings: Settings = Settings()) {
        let rate = sampleRate > 0 && sampleRate.isFinite ? sampleRate : 48_000
        self.sampleRate = rate
        release = Foundation.exp(-1 / (Self.followerReleaseSeconds * rate))
        func guardPair(order: Int) -> (Biquad, Biquad, Biquad, Biquad) {
            let hz = Swift.min(Self.guardShare * rate / Double(2 * order), Self.guardCeiling(order: order))
            let q = Self.guardQualities
            return (.lowPass(hz, q: q.0, sampleRate: rate), .lowPass(hz, q: q.1, sampleRate: rate),
                    .lowPass(hz, q: q.2, sampleRate: rate), .lowPass(hz, q: q.3, sampleRate: rate))
        }
        evenGuard = guardPair(order: 2)
        oddGuard = guardPair(order: 3)
        let coefficients = Self.quarterCyclePair(sections: Self.pairSections, edge: Self.pairEdge, sampleRate: rate)
        pair = .allocate(capacity: coefficients.count)
        for (index, value) in coefficients.enumerated() { pair[index] = value }
        memory = .allocate(capacity: Self.generatorCount * Self.memoryStride)
        memory.initialize(repeating: 0, count: Self.generatorCount * Self.memoryStride)
        self.settings = settings.clamped
        self.coefficients()
    }

    deinit {
        pair.deallocate()
        memory.deallocate()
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
        memory.update(repeating: 0, count: Self.generatorCount * Self.memoryStride)
    }

    /// One low-pass section in transposed direct form II, its two memories at `z`.
    @inline(__always)
    private static func section(_ x: Double, _ c: Biquad, _ z: UnsafeMutablePointer<Double>) -> Double {
        let y = c.b0 * x + z[0]
        z[0] = c.b1 * x - c.a1 * y + z[1]
        z[1] = c.b2 * x - c.a2 * y
        return y
    }

    /// One all-pass chain: `v` holds the last two samples of the input and of every section.
    @inline(__always)
    private static func chain(_ input: Double, _ c: UnsafeMutablePointer<Double>, _ v: UnsafeMutablePointer<Double>) -> Double {
        let sections = pairSections
        var x = input
        for k in 0..<sections {
            let y = c[k] * (x + v[2 * k + 3]) - v[2 * k + 1]
            v[2 * k + 1] = v[2 * k]
            v[2 * k] = x
            x = y
        }
        v[2 * sections + 1] = v[2 * sections]
        v[2 * sections] = x
        return x
    }

    /// The 2nd (`even`) or the 3rd harmonic that the generator with its memory at `g` makes from
    /// `x` now.
    @inline(__always)
    private func harmonic(_ x: Double, even: Bool, _ g: UnsafeMutablePointer<Double>) -> Double {
        let limit = Self.feedLimit
        let heard = Swift.min(Swift.max(-limit, x), limit)
        // The feed: above the generator's frequency (first-order high-pass) …
        let v = (heard - g[0]) * (even ? evenFeed : oddFeed)
        let low = v + g[0]
        g[0] = low + v
        // … and below where its harmonic would pass half the sample rate.
        let c = even ? evenGuard : oddGuard
        let z = g + Self.guardAt
        let feed = Self.section(Self.section(Self.section(Self.section(heard - low, c.0, z), c.1, z + 2), c.2, z + 4), c.3, z + 6)
        // The feed as two signals a quarter cycle apart; the second chain waits one sample.
        let i = Self.chain(feed, pair, g + Self.firstChainAt)
        let ahead = Self.chain(feed, pair + Self.pairSections, g + Self.secondChainAt)
        let q = g[Self.waitAt]
        g[Self.waitAt] = ahead
        let magnitude = (i * i + q * q).squareRoot()
        var e = g[Self.levelAt]
        e = magnitude > e ? magnitude : magnitude + (e - magnitude) * release
        if e < 1e-9 { e = 0 }
        g[Self.levelAt] = e
        guard e > 0 else { return 0 }
        let w = Foundation.tanh((even ? evenGain : oddGain) * e) * (even ? evenNorm : oddNorm)
        if even { return evenShare * (i * i - q * q) / e * w }
        return oddShare * i * (i * i - 3 * q * q) / (e * e) * w * w
    }

    /// Processes `frames` samples in place.
    public func process(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int) {
        let channels = settings.channels
        let stride = Self.memoryStride
        let g0 = memory, g1 = memory + stride, g2 = memory + 2 * stride, g3 = memory + 3 * stride
        for i in 0..<frames {
            let inLeft = left[i], inRight = right[i]
            guard inLeft.isFinite, inRight.isFinite else {
                left[i] = 0
                right[i] = 0
                reset()
                continue
            }
            let l = Double(inLeft), r = Double(inRight)
            let outLeft: Double, outRight: Double
            switch channels {
            case 1, 2:
                // Mid and side; only the one chosen gains overtones.
                var mid = (l + r) / 2, side = (l - r) / 2
                if channels == 1 {
                    mid += harmonic(mid, even: true, g0) + harmonic(mid, even: false, g1)
                } else {
                    side += harmonic(side, even: true, g2) + harmonic(side, even: false, g3)
                }
                outLeft = mid + side
                outRight = mid - side
            default:
                outLeft = l + harmonic(l, even: true, g0) + harmonic(l, even: false, g1)
                outRight = r + harmonic(r, even: true, g2) + harmonic(r, even: false, g3)
            }
            let playedLeft = Float(outLeft * outputGain), playedRight = Float(outRight * outputGain)
            guard playedLeft.isFinite, playedRight.isFinite else {
                left[i] = 0
                right[i] = 0
                reset()
                continue
            }
            left[i] = playedLeft
            right[i] = playedRight
        }
        // A memory that has all but died away is zero: no filter idles on in tiny numbers.
        for index in 0..<(Self.generatorCount * stride) where Swift.abs(memory[index]) < 1e-30 { memory[index] = 0 }
    }
}
