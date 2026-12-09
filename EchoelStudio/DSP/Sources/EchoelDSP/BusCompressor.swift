import Foundation

/// A bus compressor: one gain for both sides, made to hold a mix together rather than to tame a
/// single voice. Own arithmetic; it models no particular device.
///
/// **The detector.** Each side goes through a first-order high-pass (`detectorHighPass`), so the
/// bass does not pump the mix, and the louder side decides. In the feed-forward circuit the
/// detector hears the input; in the feedback circuit it hears the output, the sound after the gain
/// it is about to change (the high-pass stays in front of that gain, so the loop is the envelope
/// alone and bass cannot make it ring). What that circuit asks for depends on what it has already done, so its
/// times follow the work: above the threshold it closes in `ratio` times faster than its `attack`
/// says, though never more than all the way in one sample: the shortest attacks at a high ratio
/// are held to that, or the reduction would swing past where it ends. Above the knee both end on
/// the same levels, `ratio` dB in for one dB out. Inside it they differ a little: the feedback
/// circuit's knee is around the threshold of what comes out, so at the input it reaches `ratio`
/// times as far above the threshold (with the widest knee at the highest ratio it takes up to
/// about 3.4 dB more there).
///
/// **The gain.** A soft knee `knee` dB wide around the threshold, then `attack` and `release` in
/// the dB domain. With `autoRelease` the release depends on how long the compression has lasted:
/// a second envelope follows the wanted reduction slowly (twenty times the attack up, two
/// seconds down), and the more it holds, up to 12 dB, the nearer the release moves to those two
/// seconds. A single hit lets go at `release`; a dense passage is held.
///
/// `mix` blends the dry sound in for parallel compression; `makeup` lifts the compressed part.
/// Makeup and mix glide for some ten milliseconds, so a turned control does not step.
///
/// A sample that is not a number comes out as silence and empties the compressor. Owned by the
/// render thread: set `settings` and call `process` from that thread. Nothing allocates.
public struct BusCompressor: Sendable {
    public struct Settings: Equatable, Codable, Sendable {
        /// dBFS, −48 … 0.
        public var threshold: Double
        /// 1 … 10.
        public var ratio: Double
        /// Milliseconds, 0.1 … 100.
        public var attack: Double
        /// Milliseconds, 20 … 1 200.
        public var release: Double
        /// The release follows how long the compression has lasted.
        public var autoRelease: Bool
        /// dB of knee width, 0 … 18.
        public var knee: Double
        /// The corner of the detector's high-pass in Hz, 20 … 350.
        public var detectorHighPass: Double
        /// 0 feed-forward, 1 feedback (`circuitNames`).
        public var circuit: Int
        /// Dry 0 … 1 compressed.
        public var mix: Double
        /// dB, 0 … 24.
        public var makeup: Double

        public init(threshold: Double = -18, ratio: Double = 4, attack: Double = 10, release: Double = 300,
                    autoRelease: Bool = false, knee: Double = 6, detectorHighPass: Double = 60, circuit: Int = 0,
                    mix: Double = 1, makeup: Double = 0) {
            self.threshold = threshold
            self.ratio = ratio
            self.attack = attack
            self.release = release
            self.autoRelease = autoRelease
            self.knee = knee
            self.detectorHighPass = detectorHighPass
            self.circuit = circuit
            self.mix = mix
            self.makeup = makeup
        }

        /// Every value inside its range; non-finite values take the default.
        public var clamped: Settings {
            let base = Settings()
            func clamp(_ value: Double, _ range: ClosedRange<Double>, _ fallback: Double) -> Double {
                value.isFinite ? Swift.min(Swift.max(value, range.lowerBound), range.upperBound) : fallback
            }
            return Settings(threshold: clamp(threshold, -48...0, base.threshold), ratio: clamp(ratio, 1...10, base.ratio),
                            attack: clamp(attack, 0.1...100, base.attack), release: clamp(release, 20...1_200, base.release),
                            autoRelease: autoRelease, knee: clamp(knee, 0...18, base.knee),
                            detectorHighPass: clamp(detectorHighPass, 20...350, base.detectorHighPass),
                            circuit: Swift.min(Swift.max(circuit, 0), 1), mix: clamp(mix, 0...1, base.mix),
                            makeup: clamp(makeup, 0...24, base.makeup))
        }
    }

    /// The names of `Settings.circuit`, index 0 first.
    public static let circuitNames = ["Feed-forward", "Feedback"]
    /// How long the slow envelope takes to let go, and where an automatic release ends.
    static var slowReleaseSeconds: Double { 2 }
    /// The reduction the slow envelope has to hold for the release to be all the way there, in dB.
    static var sustainedDecibels: Double { 12 }

    public var settings: Settings {
        didSet {
            settings = settings.clamped
            update()
        }
    }

    public let sampleRate: Double
    /// The gain reduction right now, in dB (0 or less), for a meter.
    public private(set) var reduction: Float = 0

    private var threshold = 0.0, knee = 0.0, slope = 0.0
    private var attack = 0.0, release = 0.0, detector = 0.0
    private let slowRelease: Double
    private var feedback = false, automatic = false
    private var makeup = 1.0, wet = 1.0
    private var makeupNow = 1.0, wetNow = 1.0
    private let glide: Double
    private var hasRun = false
    /// The detector's low-passes (what they hold is taken off the sound), the two envelopes in dB
    /// and the gain the last sample got.
    private var lowLeft = 0.0, lowRight = 0.0
    private var sustained = 0.0, held = 0.0, applied = 1.0

    public init(sampleRate: Double, settings: Settings = Settings()) {
        let rate = sampleRate > 0 && sampleRate.isFinite ? sampleRate : 48_000
        self.sampleRate = rate
        glide = 1 - Foundation.exp(-1 / (Compressor.gainGlideSeconds * rate))
        slowRelease = -Foundation.expm1(-1 / (rate * Self.slowReleaseSeconds))
        self.settings = settings.clamped
        update()
    }

    private mutating func update() {
        let s = settings
        threshold = s.threshold
        knee = s.knee
        feedback = s.circuit == 1
        automatic = s.autoRelease
        // The dB taken off per dB above the threshold, as each circuit's detector counts them: the
        // feedback detector hears what is left above the threshold after the gain.
        slope = feedback ? s.ratio - 1 : 1 - 1 / s.ratio
        attack = -Foundation.expm1(-1_000 / (sampleRate * s.attack))
        // The feedback loop's reduction moves by `attack · ratio` of what is missing per sample.
        if feedback { attack = Swift.min(attack, 1 / s.ratio) }
        release = -Foundation.expm1(-1_000 / (sampleRate * s.release))
        detector = Deepmaster.pole(s.detectorHighPass, sampleRate)
        makeup = Deepmaster.gain(s.makeup)
        wet = s.mix
        if !hasRun {
            makeupNow = makeup
            wetNow = wet
        }
    }

    /// Lets go of everything it holds.
    public mutating func reset() {
        lowLeft = 0
        lowRight = 0
        sustained = 0
        held = 0
        applied = 1
        reduction = 0
        makeupNow = makeup
        wetNow = wet
        hasRun = false
    }

    /// Processes `frames` samples in place.
    public mutating func process(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int) {
        guard frames > 0 else { return }
        hasRun = true
        for index in 0..<frames {
            let inLeft = Double(left[index]), inRight = Double(right[index])
            guard inLeft.isFinite, inRight.isFinite else {
                reset()
                hasRun = true
                left[index] = 0
                right[index] = 0
                continue
            }
            // The high-pass filters the input and the gain comes after it: the feedback loop then
            // holds nothing but its envelope. With the filter inside the loop every move of the
            // gain rang through the filter and came back as level.
            lowLeft += detector * (inLeft - lowLeft)
            lowRight += detector * (inRight - lowRight)
            let heard = feedback ? applied : 1
            let level = Swift.max(Swift.abs(inLeft - lowLeft), Swift.abs(inRight - lowRight)) * heard
            let over = Deepmaster.db(level) - threshold
            var above = Swift.max(0, over)
            if knee > 0, over > -0.5 * knee, over < 0.5 * knee {
                above = (over + 0.5 * knee) * (over + 0.5 * knee) / (2 * knee)
            }
            let wanted = above * slope
            sustained += (wanted > sustained ? 0.05 * attack : slowRelease) * (wanted - sustained)
            var recovery = release
            if automatic {
                let weight = Swift.min(Swift.max(0, sustained / Self.sustainedDecibels), 1)
                recovery = release + (slowRelease - release) * weight
            }
            held += (wanted > held ? attack : recovery) * (wanted - held)
            if held < 1e-9 { held = 0 }
            if sustained < 1e-9 { sustained = 0 }
            if Swift.abs(lowLeft) < 1e-30 { lowLeft = 0 }
            if Swift.abs(lowRight) < 1e-30 { lowRight = 0 }
            applied = Deepmaster.gain(-held)
            makeupNow += glide * (makeup - makeupNow)
            wetNow += glide * (wet - wetNow)
            if wet == 0, wetNow < 1e-9 { wetNow = 0 }
            let scale = 1 + wetNow * (applied * makeupNow - 1)
            left[index] = Float(inLeft * scale)
            right[index] = Float(inRight * scale)
        }
        reduction = held > 0 ? Float(-held) : 0
    }
}
