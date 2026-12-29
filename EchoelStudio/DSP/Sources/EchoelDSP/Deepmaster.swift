import Foundation

/// The mastering chain of Deepmaster (Desktop-Plug-Ins, `Deepmaster/src/Engine.h`,
/// `Vintage.h`, `VariMu.h`, `Filters.h`), ported step for step in double precision.
///
/// A sample passes, in this order:
/// - input trim, then 8× oversampling (polyphase Blackman sinc, 49 taps a phase);
/// - console colour (circuit, second and third harmonic, crosstalk), tape (record and
///   reproduce emphasis, head bump, magnetic memory, drive compensation), passive EQ (low
///   boost and attenuation, high boost and attenuation);
/// - sub high-pass (off, 24 or 48 dB/oct), mono below a frequency, a six-band tone EQ (punch
///   shelf, mud bell, presence bell, air shelf, tilt) on stereo, mid or side;
/// - glue compressor (feed-forward or feedback, auto release), vari-mu (six time programs,
///   left/right or mid/side, detector link);
/// - a six-band crossover clipper (tube, tape, transistor, soft and hard clip per band, solo);
/// - back to the base rate, input gain into the true-peak limiter (`TruePeakLimiter`), output
///   trim and the optional monitor gain match;
/// - the vinyl premaster route as an alternative output: bass side high-pass, a high-frequency
///   reduction with a floor, transfer trim, taken from the signal before the clipper.
///
/// **Live** (`init(sampleRate:settings:live:)` with `live: true`, the original's `ECHOEL_LIVE`): the same
/// chain with no wait at all. It runs at the host's rate (no oversampling), the limiter is a
/// sample ceiling that reacts at once (`ceiling` is then a sample ceiling in dBFS, `lookahead` is not
/// used) and gives its gain back over `limiterRelease`, and the band clipper is left out of the
/// path, with a 10 ms crossfade in and out, while every band's mix is 0 and none is soloed. With
/// every stage neutral the sound leaves as it came, bit for bit, and `latency` is 0.
///
/// Left out of the port: the analyser and its suggestions, the host bypass, the audition of what
/// the limiter removes. Every setting is in the original's unit. The settings are a value type
/// without collections, so setting them on the render thread allocates nothing; nothing
/// allocates after `init`. Non-finite input enters as silence.
public final class Deepmaster: @unchecked Sendable {
    /// One band of the crossover clipper.
    public struct Band: Equatable, Codable, Sendable {
        /// 0 tube, 1 tape, 2 transistor, 3 soft clip, 4 hard clip.
        public var shape: Int
        /// Drive into the band, dB, 0 … 24.
        public var drive: Double = 0
        /// Knee, dB, 0 … 12.
        public var knee: Double = 3
        /// Clipped share of the band, %, 0 … 100.
        public var mix: Double = 0
        /// Where the band clips, dBFS, −30 … 0.
        public var threshold: Double = -3
        /// Only soloed bands are heard while any band is soloed.
        public var solo: Bool = false

        public init(shape: Int, drive: Double = 0, knee: Double = 3, mix: Double = 0,
                    threshold: Double = -3, solo: Bool = false) {
            self.shape = shape
            self.drive = drive
            self.knee = knee
            self.mix = mix
            self.threshold = threshold
            self.solo = solo
        }

        public static let shapeNames = ["Tube", "Tape", "Transistor", "Soft Clip", "Hard Clip"]
    }

    /// Every setting, in Deepmaster's units and with its defaults.
    public struct Settings: Equatable, Codable, Sendable {
        // Input and monitor
        /// Input trim, dB, −24 … 24.
        public var input: Double = 0
        /// Monitor gain match: the output follows the loudness of the input.
        public var match: Bool = false

        // Console
        /// 0 clean, 1 British console, 2 US tube console, 3 discrete class A.
        public var console: Int = 0
        /// Console drive, dB, 0 … 24.
        public var consoleDrive: Double = 0
        /// Second harmonic, %, 0 … 100.
        public var even: Double = 0
        /// Third harmonic, %, 0 … 100.
        public var odd: Double = 0
        /// Crosstalk between the channels, dB, −100 (off) … −30.
        public var crosstalk: Double = -100

        // Tape
        /// Tape share, %, 0 … 100.
        public var tapeMix: Double = 0
        /// Record drive, dB, 0 … 24.
        public var tapeDrive: Double = 3
        /// 0 is 15 ips, 1 is 30 ips.
        public var tapeSpeed: Int = 1
        /// Bias colour, dB, −3 … 6.
        public var tapeBias: Double = 0
        /// Head bump, dB, 0 … 3.
        public var tapeBump: Double = 0.7
        /// Record emphasis, dB, 0 … 9.
        public var tapeEmphasis: Double = 3
        /// Magnetic memory, %, 0 … 100.
        public var tapeMemory: Double = 25
        /// Drive compensation for the tape.
        public var tapeAutoGain: Bool = true

        // Passive EQ
        /// Low frequency, Hz, 20 … 120.
        public var lowBoostFrequency: Double = 60
        /// Low boost, dB, 0 … 8.
        public var lowBoost: Double = 0
        /// Low attenuation, dB, 0 … 8.
        public var lowAttenuation: Double = 0
        /// High boost frequency, Hz, 3000 … 16000.
        public var highBoostFrequency: Double = 10_000
        /// High boost, dB, 0 … 8.
        public var highBoost: Double = 0
        /// High boost Q, 0.35 … 2.
        public var highBandwidth: Double = 0.7
        /// High attenuation frequency, Hz, 5000 … 20000.
        public var highAttenuationFrequency: Double = 12_000
        /// High attenuation, dB, 0 … 8.
        public var highAttenuation: Double = 0

        // Tone EQ
        /// 0 stereo, 1 mid, 2 side.
        public var eqDomain: Int = 0
        /// Sub high-pass, Hz, 10 … 80.
        public var highPass: Double = 20
        /// 0 off, 1 is 24 dB/oct, 2 is 48 dB/oct.
        public var highPassSlope: Int = 0
        /// Mono below, Hz, 0 (off) … 250.
        public var monoBelow: Double = 0
        /// Punch shelf frequency, Hz, 30 … 180.
        public var punchFrequency: Double = 75
        /// Punch shelf gain, dB, −9 … 9.
        public var punch: Double = 0
        /// Punch shelf Q, 0.35 … 3.
        public var punchQ: Double = 0.707
        /// Mud bell frequency, Hz, 100 … 500.
        public var mudFrequency: Double = 180
        /// Mud bell gain, dB, −9 … 9.
        public var mud: Double = 0
        /// Mud bell Q, 0.35 … 3.
        public var mudQ: Double = 0.707
        /// Presence bell frequency, Hz, 1500 … 6000.
        public var presenceFrequency: Double = 3200
        /// Presence bell gain, dB, −9 … 9.
        public var presence: Double = 0
        /// Presence bell Q, 0.35 … 3.
        public var presenceQ: Double = 0.707
        /// Air shelf frequency, Hz, 6000 … 20000.
        public var airFrequency: Double = 12_000
        /// Air shelf gain, dB, −9 … 9.
        public var air: Double = 0
        /// Air shelf Q, 0.35 … 3.
        public var airQ: Double = 0.707
        /// Tilt, dB, −6 … 6.
        public var tilt: Double = 0
        /// Tilt pivot, Hz, 300 … 3000.
        public var tiltPivot: Double = 1000

        // Glue compressor
        /// Threshold, dB, −48 … 0.
        public var glueThreshold: Double = 0
        /// Detector high-pass, Hz, 20 … 350.
        public var glueDetectorHighPass: Double = 90
        /// Attack, ms, 0.1 … 100.
        public var glueAttack: Double = 20
        /// Release, ms, 20 … 1200.
        public var glueRelease: Double = 180
        /// Auto release.
        public var glueAutoRelease: Bool = false
        /// Ratio, 1 … 10.
        public var glueRatio: Double = 2
        /// Knee, dB, 0 … 18.
        public var glueKnee: Double = 6
        /// Compressed share, %, 0 … 100.
        public var glueMix: Double = 0
        /// Feedback instead of feed-forward.
        public var glueFeedback: Bool = false
        /// Makeup, dB, 0 … 12.
        public var glueMakeup: Double = 0

        // Vari-mu
        /// Vari-mu share, %, 0 … 100.
        public var muMix: Double = 0
        /// Valve drive, dB, 0 … 18.
        public var muDrive: Double = 0
        /// Threshold, dBFS, −32 … 0.
        public var muThreshold: Double = -12
        /// Time program, 0 … 5 (fast, smooth, medium, slow, program A, program B).
        public var muTime: Int = 0
        /// Works on mid and side instead of left and right.
        public var muMidSide: Bool = false
        /// Detector link, %, 0 … 100.
        public var muLink: Double = 100
        /// Makeup, dB, −12 … 12.
        public var muMakeup: Double = 0

        // Crossover clipper
        /// Low split, Hz, 40 … 350.
        public var lowSplit: Double = 120
        /// High split, Hz, 800 … 8000.
        public var highSplit: Double = 2500
        /// Sub split relative to the low split, %, 25 … 80.
        public var subSplit: Double = 50
        /// Body split, Hz, 360 … 790.
        public var bodySplit: Double = 550
        /// Air split, Hz, 8100 … 16000.
        public var airSplit: Double = 8500
        /// Drive compensation for the bands.
        public var bandAutoGain: Bool = false
        public var sub = Band(shape: 0)
        public var bass = Band(shape: 3)
        public var lowMids = Band(shape: 0)
        public var body = Band(shape: 3)
        public var presenceBand = Band(shape: 3)
        public var airBand = Band(shape: 0)

        // Limiter
        /// 0 transparent, 1 punchy club, 2 aggressive (release × 1, 0.7, 0.42).
        public var limiterStyle: Int = 0
        /// Lookahead, ms, 0.5 … 12.
        public var lookahead: Double = 5
        /// Release, ms, 15 … 800.
        public var limiterRelease: Double = 120
        /// True-peak ceiling, dBTP, −3 … −0.1.
        public var ceiling: Double = -0.5
        /// Output trim, dB, −24 … 0.
        public var output: Double = 0
        /// Gain into the limiter, dB, 0 … 18.
        public var push: Double = 0
        /// Optional persisted output measurement. Older Codable states omit it and stay manual.
        public var linkedLoudness: MasteringCalibration? = nil

        // Vinyl premaster
        /// The vinyl premaster route instead of the digital master.
        public var vinyl: Bool = false
        /// Bass side high-pass, Hz, 30 … 200.
        public var discSideHighPass: Double = 90
        /// Transfer trim, dB, −18 … 0.
        public var discTrim: Double = -6
        /// Limit of the high-frequency reduction, dB, 0 … 8.
        public var discHighLimit: Double = 3

        public init() {}

        public static let consoleNames = ["Clean", "British Console", "US Tube Console", "Discrete Class-A"]
        public static let eqDomainNames = ["Stereo", "Mid", "Side"]
        public static let slopeNames = ["Off", "24 dB/oct", "48 dB/oct"]
        public static let muTimeNames = ["Fast", "Smooth", "Medium", "Slow", "Program A", "Program B"]
        public static let styleNames = ["Transparent", "Punchy Club", "Aggressive"]
        public static let tapeSpeedNames = ["15 ips", "30 ips"]

        /// Every value inside its range; non-finite values take the default.
        public var clamped: Settings {
            let base = Settings()
            func c(_ value: Double, _ limits: ClosedRange<Double>, _ fallback: Double) -> Double {
                value.isFinite ? Swift.min(Swift.max(value, limits.lowerBound), limits.upperBound) : fallback
            }
            func i(_ value: Int, _ count: Int) -> Int { Swift.min(Swift.max(value, 0), count - 1) }
            func band(_ b: Band, _ fallback: Band) -> Band {
                Band(shape: i(b.shape, Band.shapeNames.count), drive: c(b.drive, 0...24, fallback.drive),
                     knee: c(b.knee, 0...12, fallback.knee), mix: c(b.mix, 0...100, fallback.mix),
                     threshold: c(b.threshold, -30...0, fallback.threshold), solo: b.solo)
            }
            var s = self
            s.input = c(input, -24...24, base.input)
            s.console = i(console, Self.consoleNames.count)
            s.consoleDrive = c(consoleDrive, 0...24, base.consoleDrive)
            s.even = c(even, 0...100, base.even)
            s.odd = c(odd, 0...100, base.odd)
            s.crosstalk = c(crosstalk, -100 ... -30, base.crosstalk)
            s.tapeMix = c(tapeMix, 0...100, base.tapeMix)
            s.tapeDrive = c(tapeDrive, 0...24, base.tapeDrive)
            s.tapeSpeed = i(tapeSpeed, Self.tapeSpeedNames.count)
            s.tapeBias = c(tapeBias, -3...6, base.tapeBias)
            s.tapeBump = c(tapeBump, 0...3, base.tapeBump)
            s.tapeEmphasis = c(tapeEmphasis, 0...9, base.tapeEmphasis)
            s.tapeMemory = c(tapeMemory, 0...100, base.tapeMemory)
            s.lowBoostFrequency = c(lowBoostFrequency, 20...120, base.lowBoostFrequency)
            s.lowBoost = c(lowBoost, 0...8, base.lowBoost)
            s.lowAttenuation = c(lowAttenuation, 0...8, base.lowAttenuation)
            s.highBoostFrequency = c(highBoostFrequency, 3000...16_000, base.highBoostFrequency)
            s.highBoost = c(highBoost, 0...8, base.highBoost)
            s.highBandwidth = c(highBandwidth, 0.35...2, base.highBandwidth)
            s.highAttenuationFrequency = c(highAttenuationFrequency, 5000...20_000, base.highAttenuationFrequency)
            s.highAttenuation = c(highAttenuation, 0...8, base.highAttenuation)
            s.eqDomain = i(eqDomain, Self.eqDomainNames.count)
            s.highPass = c(highPass, 10...80, base.highPass)
            s.highPassSlope = i(highPassSlope, Self.slopeNames.count)
            s.monoBelow = c(monoBelow, 0...250, base.monoBelow)
            s.punchFrequency = c(punchFrequency, 30...180, base.punchFrequency)
            s.punch = c(punch, -9...9, base.punch)
            s.punchQ = c(punchQ, 0.35...3, base.punchQ)
            s.mudFrequency = c(mudFrequency, 100...500, base.mudFrequency)
            s.mud = c(mud, -9...9, base.mud)
            s.mudQ = c(mudQ, 0.35...3, base.mudQ)
            s.presenceFrequency = c(presenceFrequency, 1500...6000, base.presenceFrequency)
            s.presence = c(presence, -9...9, base.presence)
            s.presenceQ = c(presenceQ, 0.35...3, base.presenceQ)
            s.airFrequency = c(airFrequency, 6000...20_000, base.airFrequency)
            s.air = c(air, -9...9, base.air)
            s.airQ = c(airQ, 0.35...3, base.airQ)
            s.tilt = c(tilt, -6...6, base.tilt)
            s.tiltPivot = c(tiltPivot, 300...3000, base.tiltPivot)
            s.glueThreshold = c(glueThreshold, -48...0, base.glueThreshold)
            s.glueDetectorHighPass = c(glueDetectorHighPass, 20...350, base.glueDetectorHighPass)
            s.glueAttack = c(glueAttack, 0.1...100, base.glueAttack)
            s.glueRelease = c(glueRelease, 20...1200, base.glueRelease)
            s.glueRatio = c(glueRatio, 1...10, base.glueRatio)
            s.glueKnee = c(glueKnee, 0...18, base.glueKnee)
            s.glueMix = c(glueMix, 0...100, base.glueMix)
            s.glueMakeup = c(glueMakeup, 0...12, base.glueMakeup)
            s.muMix = c(muMix, 0...100, base.muMix)
            s.muDrive = c(muDrive, 0...18, base.muDrive)
            s.muThreshold = c(muThreshold, -32...0, base.muThreshold)
            s.muTime = i(muTime, Self.muTimeNames.count)
            s.muLink = c(muLink, 0...100, base.muLink)
            s.muMakeup = c(muMakeup, -12...12, base.muMakeup)
            s.lowSplit = c(lowSplit, 40...350, base.lowSplit)
            s.highSplit = c(highSplit, 800...8000, base.highSplit)
            s.subSplit = c(subSplit, 25...80, base.subSplit)
            s.bodySplit = c(bodySplit, 360...790, base.bodySplit)
            s.airSplit = c(airSplit, 8100...16_000, base.airSplit)
            s.sub = band(sub, base.sub)
            s.bass = band(bass, base.bass)
            s.lowMids = band(lowMids, base.lowMids)
            s.body = band(body, base.body)
            s.presenceBand = band(presenceBand, base.presenceBand)
            s.airBand = band(airBand, base.airBand)
            s.limiterStyle = i(limiterStyle, Self.styleNames.count)
            s.lookahead = c(lookahead, 0.5...12, base.lookahead)
            s.limiterRelease = c(limiterRelease, 15...800, base.limiterRelease)
            s.ceiling = c(ceiling, -3 ... -0.1, base.ceiling)
            s.output = c(output, -24...0, base.output)
            s.push = c(push, 0...18, base.push)
            if var calibration = linkedLoudness {
                // Keep the editable values even with the link disabled or no measured reference.
                // A missing/invalid reference is stored as the sentinel; the drive cannot use it.
                calibration.target = c(calibration.target, -30 ... -5, -8)
                calibration.reference = c(calibration.reference, -70...10, -70)
                calibration.referenceGain = c(calibration.referenceGain, -24...18, 0)
                calibration.response = c(calibration.response, 0.5...1, 1)
                s.linkedLoudness = calibration
            }
            s.discSideHighPass = c(discSideHighPass, 30...200, base.discSideHighPass)
            s.discTrim = c(discTrim, -18...0, base.discTrim)
            s.discHighLimit = c(discHighLimit, 0...8, base.discHighLimit)
            return s
        }
    }

    // MARK: - Filters, as in Filters.h

    struct Coefficients {
        var b0 = 1.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0
    }

    enum Kind { case lowPass, highPass, bell, lowShelf, highShelf }

    /// Transposed direct form II with each feed-forward term written relative to its feedback
    /// term, so a 0 dB shelf or bell returns its input bit for bit.
    struct Section {
        var z1 = 0.0, z2 = 0.0

        mutating func tick(_ x: Double, _ c: Coefficients) -> Double {
            let y = c.b0 * x + z1
            let e = x - y
            z1 = c.a1 * e + (c.b1 - c.a1) * x + z2
            z2 = c.a2 * e + (c.b2 - c.a2) * x
            return y
        }
    }

    struct DCBlock {
        var previousInput = 0.0, previousOutput = 0.0

        mutating func tick(_ input: Double, _ coefficient: Double) -> Double {
            let output = input - previousInput + coefficient * previousOutput
            previousInput = input
            previousOutput = output
            return output
        }
    }

    /// `std::clamp`: the value if it lies between the bounds, NaN included.
    static func clamp(_ v: Double, _ low: Double, _ high: Double) -> Double {
        v < low ? low : (high < v ? high : v)
    }

    static func gain(_ dB: Double) -> Double { Foundation.exp(dB * 0.11512925464970229) }

    static func db(_ amplitude: Double) -> Double { 20 * Foundation.log10(Swift.max(1e-9, amplitude)) }

    static func pole(_ hz: Double, _ fs: Double) -> Double { -Foundation.expm1(-2 * Double.pi * hz / fs) }

    /// RBJ cookbook sections, normalised by a0.
    static func filter(_ kind: Kind, _ fs: Double, _ f: Double, _ q: Double, _ dB: Double = 0) -> Coefficients {
        let w = 2 * Double.pi * clamp(f / fs, 1e-7, 0.49)
        let c = Foundation.cos(w)
        let a = Foundation.sin(w) / (2 * q)
        let A = gain(dB * 0.5)
        let t = 2 * Foundation.sqrt(A) * a
        var b0: Double, b1: Double, b2: Double, a0: Double, a1: Double, a2: Double
        switch kind {
        case .lowShelf, .highShelf:
            let s: Double = kind == .lowShelf ? 1 : -1
            b0 = A * ((A + 1) - s * (A - 1) * c + t)
            b1 = 2 * A * (s * (A - 1) - (A + 1) * c)
            b2 = A * ((A + 1) - s * (A - 1) * c - t)
            a0 = (A + 1) + s * (A - 1) * c + t
            a1 = -2 * (s * (A - 1) + (A + 1) * c)
            a2 = (A + 1) + s * (A - 1) * c - t
        case .bell:
            a1 = -2 * c
            b0 = 1 + a * A
            b1 = a1
            b2 = 1 - a * A
            a0 = 1 + a / A
            a2 = 1 - a / A
        case .lowPass, .highPass:
            a0 = 1 + a
            a1 = -2 * c
            a2 = 1 - a
            let s: Double = kind == .lowPass ? 1 : -1
            b0 = (1 - s * c) / 2
            b1 = 2 * s * b0
            b2 = b0
        }
        return Coefficients(b0: b0 / a0, b1: b1 / a0, b2: b2 / a0, a1: a1 / a0, a2: a2 / a0)
    }

    /// `std::lerp` as libstdc++ computes it.
    static func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double {
        if (a <= 0 && b >= 0) || (a >= 0 && b <= 0) { return t * b + (1 - t) * a }
        if t == 1 { return b }
        let x = a + t * (b - a)
        return (t > 1) == (b > a) ? (b < x ? x : b) : (x < b ? x : b)
    }

    // MARK: - State

    public let sampleRate: Double
    /// Whether this is the variant with no latency: no oversampling, a limiter that reacts at once.
    public let isLive: Bool
    private let internalRate: Double
    private static let factor = 8
    private static let audioTaps = 49
    /// The delay through the chain, in samples: the limiter's lookahead window plus the 48 the
    /// two oversampling filters add (690 at 48 kHz).
    public let latency: Int

    public var settings: Settings {
        didSet {
            let held = settings.clamped
            // Assigning inside its own didSet does not call the observer again: configure here,
            // for the clamped values too.
            if held != settings { settings = held }
            configure()
        }
    }

    /// Bounces render through the chain and must not follow the monitor gain match.
    public var offline = false {
        didSet { if offline { matchGain = 1 } }
    }

    private let limiter: TruePeakLimiter
    private let audioKernel: UnsafeMutablePointer<Double>   // 8 phases × 49
    // FIR histories, 2 × 49 each: 0, 1 upsampler; 2 + 8c + p decimator lanes; 18 + 8c + p vinyl lanes.
    private static let historyCount = 34
    private let histories: UnsafeMutablePointer<Double>
    private let positions: UnsafeMutablePointer<Int>
    // Sections: per channel 35 (crossover 5 × [l1, l2, h1, h2, allpass], high-pass 4, tone 6),
    // then mono 2, tape 3 per channel, passive 4 per channel.
    private static let sectionCount = 86
    private let sections: UnsafeMutablePointer<Section>
    // Coefficients: tone 0–5, splits 6 + 3i (lo, hi, allpass), high-pass 21, mono 22, tape 23–25,
    // passive 26–29.
    private static let coefficientCount = 30
    private let coefficients: UnsafeMutablePointer<Coefficients>
    // DC blockers: console 0–1, bands 2–3, tape 4–5, vari-mu 6–7.
    private let blockers: UnsafeMutablePointer<DCBlock>
    private let bands: UnsafeMutablePointer<BandState>
    private let phases: UnsafeMutablePointer<Double>          // 4 × 8: wet L, wet R, transfer L, transfer R
    private let dryLength: Int
    private let dryLeft: UnsafeMutablePointer<Double>
    private let dryRight: UnsafeMutablePointer<Double>
    private var write = 0
    private let discLength: Int
    private let discLeft: UnsafeMutablePointer<Double>
    private let discRight: UnsafeMutablePointer<Double>
    private var discPosition = 0

    struct BandState {
        var drive = 1.0, cap = 1.0, knee = 0.7, mix = 0.0, compensation = 1.0
        var shape = 0
        var solo = false

        func tick(_ x: Double) -> Double {
            if mix == 0 { return x }
            let t = x * drive / cap, a = Swift.abs(t)
            var v = t
            switch shape {
            case 0:
                let bias = 0.12 + 0.16 * (1 - knee)
                v = Foundation.tanh(t + bias) - Foundation.tanh(bias)
            case 1:
                v = t / Foundation.sqrt(1 + t * t * (1 + 0.5 * (1 - knee)))
            case 2:
                v = Double(signOf: t, magnitudeOf: 1 - Foundation.exp(-a * (1 + 0.2 * (1 - knee))))
            case 3:
                if a > knee {
                    let width = Swift.max(0.001, 1 - knee)
                    v = Double(signOf: t, magnitudeOf: knee + width * Foundation.tanh((a - knee) / width))
                }
            default:
                v = Deepmaster.clamp(t, -knee, knee)
            }
            return x + mix * (v * cap * compensation - x)
        }
    }

    // Console
    private var inGain = 1.0, consoleDrive = 1.0, cross = 0.0, even = 0.0, odd = 0.0
    private var circuit = 0, domain = 0, hpCount = 0
    private var monoEnabled = false, solo = false
    private let dcPole: Double, bandDCPole: Double
    // Tape
    private var tapeDrive = 1.0, tapeCompensation = 1.0, tapeWidth = 0.0, tapeMemoryAmount = 0.0
    private var tapeMix = 0.0, tapeDCPole = 1.0
    private var tapeMemory = (0.0, 0.0)
    // Glue
    private var glueThreshold = 0.0, glueKnee = 6.0, glueRatio = 2.0, glueAttack = 0.0
    private var glueRelease = 0.0, glueSlowRelease = 0.0, glueDetector = 0.0, glueWet = 0.0
    private var glueMakeup = 1.0, glueReduction = 0.0, glueSustained = 0.0, glueApplied = 1.0
    private var glueFeedback = false, glueAutomatic = false
    private var glueLowpass = (0.0, 0.0)
    // Vari-mu
    private struct MuChannel { var reduction = 0.0, gainCell = 1.0, medium = 0.0, longTerm = 0.0 }
    private var mu = (MuChannel(), MuChannel())
    private var muMix = 0.0, muInput = 1.0, muThreshold = 1.0, muMakeup = 1.0, muLink = 1.0
    private var muAttack = 0.0, muRelease = 0.0, muMediumAttack = 0.0, muMediumRelease = 0.0
    private var muLongAttack = 0.0, muLongRelease = 0.0, muDCPole = 1.0
    private var muProgram = 0, muMidSide = false
    // Output
    private var outGain = 1.0, matched = false
    private var refPower = 0.0, wetPower = 0.0, matchGain = 1.0
    private let matchK: Double
    // Vinyl
    private var routeTarget = 0.0, route = 0.0
    private let routeStep: Double
    private var discSideK = 0.0, discGain = 1.0, discHighFloor = 1.0
    private var discSideLow = 0.0, discLow = (0.0, 0.0), discEnvelope = 0.0
    private let discHighK: Double, discAttack: Double, discRelease: Double
    private var preClip = (0.0, 0.0)
    private var firstConfiguration = true
    private var firstLiveConfiguration = true
    private var linkedDrive = MasteringDrive()
    private var linkedAmplitude: Double?
    private var hasRendered = false
    /// Actual limiter input gain, not the measured output LUFS.
    public var linkedGainDB: Double { linkedDrive.currentDB }
    // Live: the sample limiter (gain, the ceiling gliding to its target over 10 ms, the release
    // coefficient), the push, the band crossfade, the meter.
    private var drive = 1.0, limiterGain = 1.0, liveCeiling = 1.0, ceilingTarget = 1.0, limiterRelease = 0.0
    private var bandBlend = 0.0, bandTarget = 0.0, liveReduction = 0.0
    private var colourBlend = (0.0, 0.0)
    private let ceilingK: Double, bandStep: Double

    public init(sampleRate: Double, settings: Settings = Settings(), live: Bool = false) {
        let rate = sampleRate.isFinite ? Swift.min(Swift.max(sampleRate, 1000), 1_536_000) : 48_000
        self.sampleRate = rate
        isLive = live
        internalRate = live ? rate : Double(Self.factor) * rate
        ceilingK = -Foundation.expm1(-1 / (rate * 0.01))
        bandStep = 1 / (rate * 0.01)
        let held = settings.clamped
        // The limiter starts at the ceiling it is given, as the original's first configuration does.
        limiter = TruePeakLimiter(sampleRate: rate, settings: Self.limiterSettings(held))
        latency = live ? 0 : limiter.latency + 48
        audioKernel = TruePeakLimiter.kernel(taps: Self.audioTaps, factor: Self.factor)
        histories = .allocate(capacity: Self.historyCount * 2 * Self.audioTaps)
        histories.initialize(repeating: 0, count: Self.historyCount * 2 * Self.audioTaps)
        positions = .allocate(capacity: Self.historyCount)
        positions.initialize(repeating: 0, count: Self.historyCount)
        sections = .allocate(capacity: Self.sectionCount)
        sections.initialize(repeating: Section(), count: Self.sectionCount)
        coefficients = .allocate(capacity: Self.coefficientCount)
        coefficients.initialize(repeating: Coefficients(), count: Self.coefficientCount)
        blockers = .allocate(capacity: 8)
        blockers.initialize(repeating: DCBlock(), count: 8)
        bands = .allocate(capacity: 6)
        bands.initialize(repeating: BandState(), count: 6)
        phases = .allocate(capacity: 4 * Self.factor)
        phases.initialize(repeating: 0, count: 4 * Self.factor)
        dryLength = limiter.latency + 49
        dryLeft = .allocate(capacity: dryLength)
        dryLeft.initialize(repeating: 0, count: dryLength)
        dryRight = .allocate(capacity: dryLength)
        dryRight.initialize(repeating: 0, count: dryLength)
        discLength = limiter.latency
        discLeft = .allocate(capacity: discLength)
        discLeft.initialize(repeating: 0, count: discLength)
        discRight = .allocate(capacity: discLength)
        discRight.initialize(repeating: 0, count: discLength)
        dcPole = 1 - Self.pole(4, internalRate)
        bandDCPole = 1 - Self.pole(3, internalRate)
        matchK = Self.pole(0.55, rate)
        routeStep = 1 / (rate * 0.005)
        discHighK = Self.pole(Swift.min(rate * 0.4, 6200), rate)
        discAttack = -Foundation.expm1(-1 / (0.0008 * rate))
        discRelease = -Foundation.expm1(-1 / (0.08 * rate))
        self.settings = held
        configure()
    }

    deinit {
        audioKernel.deallocate()
        histories.deallocate()
        positions.deallocate()
        sections.deallocate()
        coefficients.deallocate()
        blockers.deallocate()
        bands.deallocate()
        phases.deallocate()
        dryLeft.deallocate()
        dryRight.deallocate()
        discLeft.deallocate()
        discRight.deallocate()
    }

    /// The limiter's gain reduction in dB (0 or less), for a meter.
    public var reduction: Double { isLive ? liveReduction : limiter.reduction }

    /// Empties every line, filter and follower; the settings stay.
    public func reset() {
        histories.update(repeating: 0, count: Self.historyCount * 2 * Self.audioTaps)
        positions.update(repeating: 0, count: Self.historyCount)
        sections.update(repeating: Section(), count: Self.sectionCount)
        blockers.update(repeating: DCBlock(), count: 8)
        dryLeft.update(repeating: 0, count: dryLength)
        dryRight.update(repeating: 0, count: dryLength)
        discLeft.update(repeating: 0, count: discLength)
        discRight.update(repeating: 0, count: discLength)
        write = 0
        discPosition = 0
        limiter.reset()
        tapeMemory = (0, 0)
        glueReduction = 0
        glueSustained = 0
        glueApplied = 1
        glueLowpass = (0, 0)
        mu = (MuChannel(), MuChannel())
        refPower = 0
        wetPower = 0
        matchGain = 1
        route = routeTarget
        discSideLow = 0
        discLow = (0, 0)
        discEnvelope = 0
        preClip = (0, 0)
        limiterGain = 1
        liveCeiling = ceilingTarget
        bandBlend = bandTarget
        colourBlend = circuit == 0 && even == 0 && odd == 0 ? (0, 0) : (1, 1)
        liveReduction = 0
        hasRendered = false
        configureLinkedDrive()
    }

    /// Processes `frames` samples in place. The output is the input `latency` samples ago.
    public func process(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int) {
        for i in 0..<frames {
            let rawLeft = Double(left[i]), rawRight = Double(right[i])
            let out = tick(rawLeft.isFinite ? rawLeft : 0, rawRight.isFinite ? rawRight : 0)
            left[i] = Float(out.0)
            right[i] = Float(out.1)
        }
    }

    // MARK: - Configuration, as Engine::configure

    private func configure() {
        let s = settings
        configureLinkedDrive()
        let fs = internalRate
        routeTarget = s.vinyl ? 1 : 0
        if firstConfiguration {
            route = routeTarget
            firstConfiguration = false
        }
        discSideK = Self.pole(s.discSideHighPass, sampleRate)
        discGain = Self.gain(s.discTrim)
        discHighFloor = Self.gain(-s.discHighLimit)
        matched = s.match
        inGain = Self.gain(s.input)
        circuit = s.console
        consoleDrive = Self.gain(s.consoleDrive)
        even = s.even * 0.003
        odd = s.odd * 0.003
        cross = s.crosstalk <= -100 ? 0 : Self.gain(s.crosstalk)
        domain = s.eqDomain
        hpCount = s.highPassSlope * 2
        monoEnabled = s.monoBelow > 0
        coefficients[22] = Self.filter(.highPass, fs, Swift.max(1, s.monoBelow), 0.7071067811865476)
        coefficients[21] = Self.filter(.highPass, fs, s.highPass, 0.7071)
        coefficients[0] = Self.filter(.lowShelf, fs, s.punchFrequency, s.punchQ, s.punch)
        coefficients[1] = Self.filter(.bell, fs, s.mudFrequency, s.mudQ, s.mud)
        coefficients[2] = Self.filter(.bell, fs, s.presenceFrequency, s.presenceQ, s.presence)
        coefficients[3] = Self.filter(.highShelf, fs, s.airFrequency, s.airQ, s.air)
        coefficients[4] = Self.filter(.lowShelf, fs, s.tiltPivot, 0.7071, -s.tilt * 0.5)
        coefficients[5] = Self.filter(.highShelf, fs, s.tiltPivot, 0.7071, s.tilt * 0.5)
        configureVariMu(s, fs)
        configureGlue(s, fs)
        configureTape(s, fs)
        configurePassive(s, fs)
        let splits = (s.lowSplit * s.subSplit * 0.01, s.lowSplit, s.bodySplit, s.highSplit, s.airSplit)
        tuneSplit(0, splits.0, fs)
        tuneSplit(1, splits.1, fs)
        tuneSplit(2, splits.2, fs)
        tuneSplit(3, splits.3, fs)
        tuneSplit(4, splits.4, fs)
        setBand(0, s.sub, s.bandAutoGain)
        setBand(1, s.bass, s.bandAutoGain)
        setBand(2, s.lowMids, s.bandAutoGain)
        setBand(3, s.body, s.bandAutoGain)
        setBand(4, s.presenceBand, s.bandAutoGain)
        setBand(5, s.airBand, s.bandAutoGain)
        solo = (0..<6).contains { bands[$0].solo }
        limiter.settings = Self.limiterSettings(s)
        outGain = Self.gain(s.output)
        if isLive {
            drive = Self.gain(s.push)
            ceilingTarget = Self.gain(s.ceiling)
            let character = s.limiterStyle == 1 ? 0.7 : s.limiterStyle == 2 ? 0.42 : 1
            limiterRelease = -Foundation.expm1(-1000 / (sampleRate * s.limiterRelease * character))
            bandTarget = solo || (0..<6).contains { bands[$0].mix > 0 } ? 1 : 0
            if firstLiveConfiguration {
                liveCeiling = ceilingTarget
                bandBlend = bandTarget
                let neutral = circuit == 0 && even == 0 && odd == 0
                colourBlend = neutral ? (0, 0) : (1, 1)
                firstLiveConfiguration = false
            }
        }
    }

    private func configureLinkedDrive() {
        if !hasRendered { linkedDrive.prepare(rate: sampleRate) }
        linkedDrive.configure(manual: settings.push, calibration: settings.linkedLoudness)
        linkedAmplitude = linkedDrive.active || linkedDrive.moving ? Self.gain(linkedDrive.currentDB) : nil
    }

    /// The limiter's settings for Deepmaster's: the character scales the release.
    static func limiterSettings(_ s: Settings) -> TruePeakLimiter.Settings {
        let factor = s.limiterStyle == 1 ? 0.7 : s.limiterStyle == 2 ? 0.42 : 1
        return TruePeakLimiter.Settings(drive: s.push, ceiling: s.ceiling,
                                        lookahead: s.lookahead, release: s.limiterRelease * factor)
    }

    private func tuneSplit(_ i: Int, _ f: Double, _ fs: Double) {
        let lo = Self.filter(.lowPass, fs, f, 0.7071067811865476)
        coefficients[6 + 3 * i] = lo
        coefficients[7 + 3 * i] = Self.filter(.highPass, fs, f, 0.7071067811865476)
        coefficients[8 + 3 * i] = Coefficients(b0: lo.a2, b1: lo.a1, b2: 1, a1: lo.a1, a2: lo.a2)
    }

    private func setBand(_ i: Int, _ b: Band, _ autoGain: Bool) {
        var state = BandState()
        state.shape = b.shape
        state.drive = Self.gain(b.drive)
        state.knee = Self.gain(-b.knee)
        state.mix = b.mix * 0.01
        state.cap = Self.gain(b.threshold)
        state.solo = b.solo
        state.compensation = autoGain ? 1 / state.drive : 1
        bands[i] = state
    }

    private func configureTape(_ s: Settings, _ rate: Double) {
        let fast = s.tapeSpeed == 1
        let bias = s.tapeBias
        let emphasis = s.tapeEmphasis
        coefficients[23] = Self.filter(.highShelf, rate, fast ? 6000 : 3500, 0.7071, emphasis)
        coefficients[24] = Self.filter(.highShelf, rate, fast ? 6000 : 3500, 0.7071,
                                       -emphasis - Swift.max(0, bias) * 0.25)
        coefficients[25] = Self.filter(.bell, rate, fast ? 90 : 55, 0.65, s.tapeBump)
        tapeDrive = Self.gain(s.tapeDrive + bias * 0.2)
        tapeCompensation = s.tapeAutoGain ? 1 / tapeDrive : 1
        tapeMemoryAmount = s.tapeMemory * 0.0035
        tapeWidth = 0.025 + 0.02 * Self.gain(-bias)
        tapeMix = s.tapeMix * 0.01
        tapeDCPole = 1 - Self.pole(3, rate)
    }

    private func configurePassive(_ s: Settings, _ rate: Double) {
        let low = s.lowBoostFrequency
        coefficients[26] = Self.filter(.lowShelf, rate, low, 0.7071, s.lowBoost)
        coefficients[27] = Self.filter(.lowShelf, rate, low * 2.5, 0.7071, -s.lowAttenuation)
        coefficients[28] = Self.filter(.bell, rate, s.highBoostFrequency, s.highBandwidth, s.highBoost)
        coefficients[29] = Self.filter(.highShelf, rate, s.highAttenuationFrequency, 0.7071, -s.highAttenuation)
    }

    private func configureGlue(_ s: Settings, _ rate: Double) {
        glueThreshold = s.glueThreshold
        glueKnee = s.glueKnee
        glueRatio = s.glueRatio
        let attack = -Foundation.expm1(-1000 / (rate * s.glueAttack))
        // In feedback the error is multiplied by the ratio. Keep the attack
        // pole nonnegative at the host rate, as in BusCompressor.
        glueAttack = s.glueFeedback ? Swift.min(attack, 1 / glueRatio) : attack
        glueRelease = -Foundation.expm1(-1000 / (rate * s.glueRelease))
        glueSlowRelease = -Foundation.expm1(-1 / (rate * 2))
        glueDetector = Self.pole(s.glueDetectorHighPass, rate)
        glueWet = s.glueMix * 0.01
        glueMakeup = Self.gain(s.glueMakeup)
        glueFeedback = s.glueFeedback
        glueAutomatic = s.glueAutoRelease
    }

    private func configureVariMu(_ s: Settings, _ rate: Double) {
        let wet = s.muMix * 0.01
        if s.muMidSide != muMidSide || (muMix == 0 && wet > 0) {
            mu = (MuChannel(), MuChannel())
            blockers[6] = DCBlock()
            blockers[7] = DCBlock()
        }
        muMidSide = s.muMidSide
        muMix = wet
        muLink = s.muLink * 0.01
        muInput = Self.gain(s.muDrive)
        muThreshold = Self.gain(s.muThreshold)
        muMakeup = Self.gain(s.muMakeup)
        muProgram = s.muTime
        let onset = (0.0002, 0.0002, 0.0004, 0.0008, 0.0002, 0.0004)
        let recovery = (0.3, 0.8, 2.0, 5.0, 2.0, 0.3)
        func pick(_ t: (Double, Double, Double, Double, Double, Double), _ i: Int) -> Double {
            switch i {
            case 0: return t.0
            case 1: return t.1
            case 2: return t.2
            case 3: return t.3
            case 4: return t.4
            default: return t.5
            }
        }
        func coefficient(_ seconds: Double) -> Double { -Foundation.expm1(-1 / (rate * seconds)) }
        muAttack = coefficient(pick(onset, muProgram))
        muRelease = coefficient(pick(recovery, muProgram))
        muMediumAttack = coefficient(0.35)
        muMediumRelease = coefficient(10)
        muLongAttack = coefficient(2)
        muLongRelease = coefficient(25)
        muDCPole = 1 - Self.pole(3, rate)
    }

    // MARK: - FIR histories

    private func push(_ x: Double, _ history: Int) {
        let taps = Self.audioTaps
        let old = positions[history]
        let pos = old == 0 ? taps - 1 : old - 1
        positions[history] = pos
        let buffer = histories + history * 2 * taps
        buffer[pos] = x
        buffer[pos + taps] = x
    }

    private func dot(_ history: Int, _ phase: Int) -> Double {
        let taps = Self.audioTaps
        let buffer = histories + history * 2 * taps + positions[history]
        let kernel = audioKernel + phase * taps
        var sum = 0.0
        for i in 0..<taps { sum += kernel[i] * buffer[i] }
        return sum
    }

    /// `Decimator::tick` over the eight phases starting at `phases + offset`, lanes from `lane`.
    private func decimate(_ offset: Int, _ lane: Int) -> Double {
        push(phases[offset], lane)
        var y = dot(lane, 0)
        for p in 1..<Self.factor {
            y += dot(lane + p, Self.factor - p)
            push(phases[offset + p], lane + p)
        }
        return y / Double(Self.factor)
    }

    // MARK: - The chain

    private func color(_ x: Double, _ channel: Int) -> Double {
        if circuit == 0 && even == 0 && odd == 0 { return x * consoleDrive }
        let y = x * consoleDrive
        let bias = circuit == 2 ? 0.23 : circuit == 3 ? 0.09 : 0
        let folded = Foundation.tanh(y + bias) - Foundation.tanh(bias)
        let z = (circuit == 0 ? y : folded) + even * y * y / (1 + y * y) - odd * y * y * y / (1 + y * y)
        return blockers[channel].tick(z, dcPole)
    }

    /// Live's console stage. Neutral (circuit 0, no even, no odd) it is the input itself, bit for bit; the
    /// curve and the DC blocker keep running behind it, and going in or out of neutral crossfades over
    /// 10 ms: the blocker's phase turn (about a degree at 220 Hz) would otherwise step the sound at the
    /// instant the last harmonic reached zero.
    private func liveColor(_ x: Double, _ channel: Int) -> Double {
        let y = x * consoleDrive
        let bias = circuit == 2 ? 0.23 : circuit == 3 ? 0.09 : 0
        let shaped = circuit == 0 ? y : Foundation.tanh(y + bias) - Foundation.tanh(bias)
        let z = shaped + even * y * y / (1 + y * y) - odd * y * y * y / (1 + y * y)
        let processed = blockers[channel].tick(z, dcPole)
        let neutral = circuit == 0 && even == 0 && odd == 0
        var blend = channel == 0 ? colourBlend.0 : colourBlend.1
        blend += Self.clamp((neutral ? 0 : 1) - blend, -bandStep, bandStep)
        if channel == 0 { colourBlend.0 = blend } else { colourBlend.1 = blend }
        if blend <= 0 { return y }
        if blend >= 1 { return processed }
        return y + blend * (processed - y)
    }

    private func tape(_ input: Double, _ channel: Int) -> Double {
        let base = 72 + 3 * channel
        let flux = sections[base].tick(input, coefficients[23]) * tapeDrive
        var memory = channel == 0 ? tapeMemory.0 : tapeMemory.1
        memory = Self.clamp(memory, flux - tapeWidth, flux + tapeWidth)
        if channel == 0 { tapeMemory.0 = memory } else { tapeMemory.1 = memory }
        let magnetic = flux - tapeMemoryAmount * (flux - memory)
        var wet = Foundation.tanh(magnetic) * tapeCompensation
        wet = blockers[4 + channel].tick(wet, tapeDCPole)
        wet = sections[base + 1].tick(wet, coefficients[24])
        wet = sections[base + 2].tick(wet, coefficients[25])
        return input + tapeMix * (wet - input)
    }

    private func passive(_ input: Double, _ channel: Int) -> Double {
        var x = input
        for band in 0..<4 { x = sections[78 + 4 * channel + band].tick(x, coefficients[26 + band]) }
        return x
    }

    private func glue(_ input: (Double, Double)) -> (Double, Double) {
        var detected = 0.0
        let s0 = input.0 * (glueFeedback ? glueApplied : 1)
        glueLowpass.0 += glueDetector * (s0 - glueLowpass.0)
        detected = Swift.max(detected, Swift.abs(s0 - glueLowpass.0))
        let s1 = input.1 * (glueFeedback ? glueApplied : 1)
        glueLowpass.1 += glueDetector * (s1 - glueLowpass.1)
        detected = Swift.max(detected, Swift.abs(s1 - glueLowpass.1))
        let over = Self.db(detected) - glueThreshold
        var above = Swift.max(0, over)
        if glueKnee > 0 && over > -glueKnee * 0.5 && over < glueKnee * 0.5 {
            above = (over + glueKnee * 0.5) * (over + glueKnee * 0.5) / (2 * glueKnee)
        }
        let requested = above * (glueFeedback ? glueRatio - 1 : 1 - 1 / glueRatio)
        glueSustained += (requested > glueSustained ? glueAttack * 0.05 : glueSlowRelease) * (requested - glueSustained)
        var recovery = glueRelease
        if glueAutomatic {
            let weight = Self.clamp(glueSustained / 12, 0, 1)
            recovery = glueRelease + (glueSlowRelease - glueRelease) * weight
        }
        glueReduction += (requested > glueReduction ? glueAttack : recovery) * (requested - glueReduction)
        glueApplied = Self.gain(-glueReduction)
        let scale = 1 + glueWet * (glueApplied * glueMakeup - 1)
        return (input.0 * scale, input.1 * scale)
    }

    private func variMu(_ dry: (Double, Double)) -> (Double, Double) {
        if muMix == 0 { return dry }
        var wet = muMidSide ? ((dry.0 + dry.1) * 0.5, (dry.0 - dry.1) * 0.5) : dry
        let detector0 = Swift.abs(wet.0) * muInput * mu.0.gainCell / muThreshold
        let detector1 = Swift.abs(wet.1) * muInput * mu.1.gainCell / muThreshold
        let maximum = Swift.max(detector0, detector1)
        wet.0 = muChannel(&mu.0, wet.0, detector0, maximum, 6)
        wet.1 = muChannel(&mu.1, wet.1, detector1, maximum, 7)
        if muMidSide { wet = (wet.0 + wet.1, wet.0 - wet.1) }
        return (dry.0 + muMix * (wet.0 - dry.0), dry.1 + muMix * (wet.1 - dry.1))
    }

    private func muChannel(_ c: inout MuChannel, _ x: Double, _ detector: Double, _ maximum: Double,
                           _ blocker: Int) -> Double {
        let level = detector + muLink * (maximum - detector)
        let excess = Swift.max(0, level - 0.55)
        let requested = 10 * Foundation.log10(1 + excess * excess * excess)
        var demand = requested
        if muProgram >= 4 {
            c.medium += (requested > c.medium ? muMediumAttack : muMediumRelease) * (requested - c.medium)
            demand = Swift.max(demand, c.medium)
            if muProgram == 5 {
                c.longTerm += (requested > c.longTerm ? muLongAttack : muLongRelease) * (requested - c.longTerm)
                demand = Swift.max(demand, c.longTerm)
            }
        }
        c.reduction += (demand > c.reduction ? muAttack : muRelease) * (demand - c.reduction)
        c.gainCell = Self.gain(-c.reduction)
        let bias = 0.075 + 0.075 * (1 - c.gainCell)
        let idle = Foundation.tanh(bias)
        let scale = 0.65 * muInput
        let tube = (Foundation.tanh(x * c.gainCell * scale + bias) - idle) / (scale * (1 - idle * idle))
        return blockers[blocker].tick(tube, muDCPole) * muMakeup
    }

    private func clipBands(_ x: Double, _ channel: Int) -> Double {
        let base = 35 * channel
        var sum = 0.0, remaining = x
        for i in 0..<5 {
            let s = base + 5 * i
            let lo = coefficients[6 + 3 * i], hi = coefficients[7 + 3 * i]
            let low = sections[s + 1].tick(sections[s].tick(remaining, lo), lo)
            remaining = sections[s + 3].tick(sections[s + 2].tick(remaining, hi), hi)
            if i > 0 { sum = sections[s + 4].tick(sum, coefficients[8 + 3 * i]) }
            let v = bands[i].tick(low)
            if !solo || bands[i].solo { sum += v }
        }
        let high = bands[5].tick(remaining)
        return blockers[2 + channel].tick(sum + ((!solo || bands[5].solo) ? high : 0), bandDCPole)
    }

    private func oversampled(_ input: (Double, Double)) -> (Double, Double) {
        let l = input.0, r = input.1
        let colored = (color((l + cross * r) / (1 + cross), 0), color((r + cross * l) / (1 + cross), 1))
        let x = preClipStages(colored)
        return (clipBands(x.0, 0), clipBands(x.1, 1))
    }

    /// The stages shared by the oversampled chain and the host-rate Live chain.
    private func preClipStages(_ colored: (Double, Double)) -> (Double, Double) {
        var x = (tape(colored.0, 0), tape(colored.1, 1))
        x = (passive(x.0, 0), passive(x.1, 1))
        for i in 0..<hpCount {
            x.0 = sections[25 + i].tick(x.0, coefficients[21])
        }
        for i in 0..<hpCount {
            x.1 = sections[35 + 25 + i].tick(x.1, coefficients[21])
        }
        var mid = (x.0 + x.1) * 0.5, side = (x.0 - x.1) * 0.5
        var monoSide = side
        monoSide = sections[70].tick(monoSide, coefficients[22])
        monoSide = sections[71].tick(monoSide, coefficients[22])
        if monoEnabled { side = monoSide }
        var y = mid
        for i in 0..<6 { y = sections[29 + i].tick(y, coefficients[i]) }
        if domain == 0 || domain == 1 { mid = y }
        y = side
        for i in 0..<6 { y = sections[35 + 29 + i].tick(y, coefficients[i]) }
        if domain == 0 || domain == 2 { side = y }
        x = (mid + side, mid - side)
        x = variMu(glue(x))
        preClip = x
        return x
    }

    private func liveChain(_ l: Double, _ r: Double) -> (Double, Double) {
        let colored = (liveColor((l + cross * r) / (1 + cross), 0), liveColor((r + cross * l) / (1 + cross), 1))
        let x = preClipStages(colored)
        let split = (clipBands(x.0, 0), clipBands(x.1, 1))
        // Live leaves the band split out of the path while every mix is 0 and nothing is soloed, so
        // the neutral path is the input itself; the split keeps running, and going in or out of it
        // crossfades over 10 ms rather than switching to a filter output with another phase.
        bandBlend += Self.clamp(bandTarget - bandBlend, -bandStep, bandStep)
        if bandBlend <= 0 { return x }
        if bandBlend >= 1 { return split }
        return (x.0 + bandBlend * (split.0 - x.0), x.1 + bandBlend * (split.1 - x.1))
    }

    private func vinylPremaster(_ input: (Double, Double)) -> (Double, Double) {
        var x = input
        let side = (x.0 - x.1) * 0.5
        discSideLow += discSideK * (side - discSideLow)
        x.0 -= discSideLow
        x.1 += discSideLow
        discLow.0 += discHighK * (x.0 - discLow.0)
        let hi0 = x.0 - discLow.0
        discLow.1 += discHighK * (x.1 - discLow.1)
        let hi1 = x.1 - discLow.1
        let level = Swift.max(Swift.abs(hi0), Swift.abs(hi1))
        discEnvelope += (level > discEnvelope ? discAttack : discRelease) * (level - discEnvelope)
        let scale = Self.clamp(0.18 / Swift.max(discEnvelope, 1e-12), discHighFloor, 1)
        return ((discLow.0 + scale * hi0) * discGain, (discLow.1 + scale * hi1) * discGain)
    }

    private func transfer(_ input: (Double, Double)) -> (Double, Double) {
        let x = vinylPremaster(input)
        let aligned = (discLeft[discPosition], discRight[discPosition])
        discLeft[discPosition] = x.0
        discRight[discPosition] = x.1
        discPosition = (discPosition + 1) % discLength
        return aligned
    }

    /// One stereo sample of Live: the chain at the host's rate, the push, a limiter that holds the
    /// sample ceiling at once and lets go over its release, then the output trim and the monitor match.
    private func liveTick(_ inLeft: Double, _ inRight: Double) -> (Double, Double) {
        liveCeiling += ceilingK * (ceilingTarget - liveCeiling)
        let dry = (inLeft, inRight)
        var out = liveChain(inLeft * inGain, inRight * inGain)
        let vinyl = vinylPremaster(preClip)
        let effectiveDrive = linkedAmplitude ?? drive
        out = (out.0 * effectiveDrive, out.1 * effectiveDrive)
        let peak = Swift.max(Swift.abs(out.0), Swift.abs(out.1))
        let required = Swift.min(1, liveCeiling / Swift.max(peak, 1e-12))
        limiterGain = Swift.min(required, limiterGain + limiterRelease * (1 - limiterGain))
        liveReduction = Swift.min(0, Self.db(limiterGain))
        let level = limiterGain * outGain
        refPower += matchK * (dry.0 * dry.0 + dry.1 * dry.1 - refPower)
        wetPower += matchK * ((out.0 * out.0 + out.1 * out.1) * level * level - wetPower)
        let match = Swift.min(1, Foundation.sqrt((refPower + 1e-10) / (wetPower + 1e-10)))
        if !offline { matchGain += matchK * ((matched ? match : 1) - matchGain) }
        var result = (out.0 * (level * matchGain), out.1 * (level * matchGain))
        route += Self.clamp(routeTarget - route, -routeStep, routeStep)
        if route > 0 { result = (Self.lerp(result.0, vinyl.0, route), Self.lerp(result.1, vinyl.1, route)) }
        return result
    }

    /// One stereo sample, in double precision: the step the C++ original takes per sample.
    public func tick(_ inLeft: Double, _ inRight: Double) -> (Double, Double) {
        hasRendered = true
        if linkedDrive.moving {
            let gainDB = linkedDrive.tickDB()
            linkedAmplitude = linkedDrive.active || linkedDrive.moving ? Self.gain(gainDB) : nil
        }
        if isLive { return liveTick(inLeft, inRight) }
        let factor = Self.factor
        push(inLeft * inGain, 0)
        push(inRight * inGain, 1)
        for p in 0..<factor {
            let x = oversampled((dot(0, p), dot(1, p)))
            phases[p] = x.0
            phases[factor + p] = x.1
            phases[2 * factor + p] = preClip.0
            phases[3 * factor + p] = preClip.1
        }
        dryLeft[write] = inLeft
        dryRight[write] = inRight
        let wet = (decimate(0, 2), decimate(factor, 2 + factor))
        let vinyl = transfer((decimate(2 * factor, 18), decimate(3 * factor, 18 + factor)))
        let limited = limiter.step(wet.0, wet.1, driveOverride: linkedAmplitude)
        let back = (write + dryLength - latency) % dryLength
        let dry = (dryLeft[back], dryRight[back])
        write = (write + 1) % dryLength
        let level = limited.gain * outGain
        refPower += matchK * (dry.0 * dry.0 + dry.1 * dry.1 - refPower)
        wetPower += matchK * ((limited.left * limited.left + limited.right * limited.right) * level * level - wetPower)
        let match = Swift.min(1, Foundation.sqrt((refPower + 1e-10) / (wetPower + 1e-10)))
        if !offline { matchGain += matchK * ((matched ? match : 1) - matchGain) }
        var out = (limited.left * (level * matchGain), limited.right * (level * matchGain))
        route += Self.clamp(routeTarget - route, -routeStep, routeStep)
        if route > 0 { out = (Self.lerp(out.0, vinyl.0, route), Self.lerp(out.1, vinyl.1, route)) }
        return out
    }
}

extension Deepmaster {
    /// One of the desktop plug-in's factory voicings: its name and its settings.
    public struct Preset: Equatable, Sendable {
        public let name: String
        public let settings: Settings
    }

    /// The desktop plug-in's factory presets (`Suggestions.h` `voicing`, `Editor.mm`'s preset list)
    /// in its order, in this port's units (% and ms, as `Settings`): Neutral, the defaults; the four
    /// genre voicings; and two finishing settings. Each is the defaults plus what it sets, as the
    /// desktop loads it (which also sets its suggestion profile: no part of the sound, and nothing
    /// this port has). Three of the desktop's names are products of other makers and are named
    /// anew here (Basalt, Fjord, Cairn); the two presets that only add to another (an overlay, not
    /// a whole sound) are left out. `DeepmasterTests` holds each one's desktop output as reference.
    public static let presets: [Preset] = {
        let names = ["Neutral", "Basalt", "Fjord", "Caldera", "Cairn", "Tessera", "Vela"]
        return names.enumerated().map { Preset(name: $0.element, settings: voicing($0.offset)) }
    }()

    /// The settings of preset `index`; the defaults for Neutral and for a number past the list.
    private static func voicing(_ index: Int) -> Settings {
        var s = Settings()
        switch index {
        case 1:
            s.monoBelow = 120; s.mud = -1.25; s.glueAttack = 32
            s.bass.shape = 3; s.bass.threshold = -8; s.bass.mix = 12
            s.glueThreshold = -15; s.glueMix = 25; s.console = 3; s.consoleDrive = 0.4
        case 2:
            s.glueFeedback = true; s.tapeMix = 12; s.tapeSpeed = 1; s.console = 1; s.consoleDrive = 1
            s.eqDomain = 2; s.air = 0.6; s.body.shape = 1; s.body.mix = 15
            s.glueThreshold = -16; s.glueAutoRelease = true; s.glueRatio = 1.5; s.glueMix = 40
        case 3:
            s.tapeMix = 30; s.tapeSpeed = 0; s.lowBoost = 1.5; s.lowAttenuation = 0.6; s.highAttenuation = 0.5
            s.console = 2; s.consoleDrive = 1.6
            s.sub.shape = 0; s.sub.drive = 1.5; s.sub.mix = 25
            s.airBand.shape = 1; s.bass.shape = 1; s.bass.drive = 1.2; s.bass.mix = 18
            s.airBand.drive = 1; s.airBand.mix = 20; s.air = -0.7
        case 4:
            s.presence = 1
            s.lowMids.shape = 3; s.lowMids.drive = 2.5; s.lowMids.mix = 45
            s.airBand.shape = 3; s.airBand.drive = 1.5; s.airBand.mix = 25
            s.limiterStyle = 1
            s.bass.shape = 3; s.bass.threshold = -8; s.bass.mix = 28
            s.body.shape = 4; s.body.threshold = -12; s.body.mix = 20
            s.presenceBand.shape = 3; s.presenceBand.threshold = -14; s.presenceBand.mix = 25
        case 5:
            s.monoBelow = 95; s.mud = -0.6; s.glueAttack = 38; s.glueMix = 16; s.bass.threshold = -6; s.bass.mix = 20
        case 6:
            s.monoBelow = 65; s.glueAttack = 45; s.glueMix = 12; s.presence = 0.5
            s.lowMids.threshold = -7; s.lowMids.mix = 12
        default:
            break
        }
        return s
    }
}
