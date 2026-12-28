import Foundation

/// Squish, the drum processor from Echoelmusic's desktop line, ported to the app (founder
/// 2026-12-03: "fang richtig an zu integrieren"). One unit for a drum bus or a single drum:
///
/// - **Shape.** A hit detector — a fast and a slow follower of the signal above Focus — sets
///   how much of a sound is its strike: Strike turns the strike up or down, Body the rest.
///   A gate (Gate threshold, off at −90 dB) closes between hits.
/// - **Squash.** A compressor keyed from the input above Detector HP, at Threshold, Ratio,
///   Attack and Release, mixed in parallel by Comp Mix. A key, another track's sound, can take
///   the input's place in its detector (`process(left:right:keyLeft:keyRight:frames:)`).
/// - **Foundation.** A resonator at Fundamental, ringing for Ring, adds a tuned low body.
/// - **Drive.** Antiderivative soft clipping, so it adds little aliasing.
/// - **Wash.** A four-line room fed above Wash Low Cut, with Decay and Damping, ducked on each
///   hit by Hit Duck. Echo Grid adds a ping-pong echo on the song's beat (`tempo`) with Echo
///   Feedback.
/// - Mix blends the dry input; Output sets the level.
///
/// The arithmetic is the desktop plug-in's (`Squish/Dsp.h`, MIT, Michael Terbuyken), in double
/// precision, so the two sound the same; `SquishTests` holds the C++ output as reference. Where
/// the result is the input by construction — Mix 0, or every stage neutral with the gate open —
/// the input passes untouched. The desktop bypass ramp is not here: an insert's bypass skips it.
///
/// A sample that is not a number empties the processor and comes out as silence. Owned by the
/// render thread: set `settings` and `tempo` and call `process` from that thread. The lines are
/// allocated in `init`; nothing allocates after that.
public final class Squish: @unchecked Sendable {
    public struct Settings: Equatable, Sendable {
        /// Compressor threshold, dBFS, −48 … 0.
        public var threshold: Double = -18
        /// Compressor ratio, 1 … 16.
        public var ratio: Double = 2
        /// Compressor attack, seconds, 0.0001 … 0.08.
        public var attack: Double = 0.014
        /// Compressor release, seconds, 0.012 … 0.9.
        public var release: Double = 0.11
        /// The compressor's detector hears above this, Hz, 20 … 300.
        public var detectorHighpass: Double = 75
        /// How much of the compressed sound is mixed in, 0 … 1.
        public var compMix: Double = 0
        /// The strike's level, dB, −18 … 18.
        public var strike: Double = 0
        /// The body's level, dB, −24 … 12.
        public var body: Double = 0
        /// The hit detector hears above this, Hz, 30 … 4000.
        public var focus: Double = 180
        /// The gate opens above this, dBFS, −90 (off) … −15.
        public var gate: Double = -90
        /// The resonator's pitch, Hz, 32 … 118.
        public var fundamental: Double = 52
        /// How long the resonator rings, seconds, 0.035 … 0.65.
        public var ring: Double = 0.155
        /// How much resonator is added, 0 … 1.
        public var foundation: Double = 0
        /// Soft drive, dB, 0 … 30.
        public var drive: Double = 0
        /// How much room and echo is added, 0 … 1.
        public var wash: Double = 0
        /// The room's decay, seconds, 0.12 … 8.
        public var decay: Double = 1.3
        /// Above this the room's tail darkens, Hz, 500 … 14000.
        public var damping: Double = 4_900
        /// How far each hit ducks the room and echo, 0 … 1.
        public var hitDuck: Double = 0.7
        /// The room and echo hear above this, Hz, 50 … 800.
        public var washLowCut: Double = 180
        /// The echo's note value: 0 off, 1 a sixteenth, 2 an eighth, 3 a dotted eighth, 4 a quarter.
        public var echoGrid: Int = 0
        /// The echo's feedback, 0 … 0.85.
        public var echoFeedback: Double = 0.32
        /// The processed sound against the dry input, 0 … 1.
        public var mix: Double = 1
        /// Output level, dB, −24 … 12.
        public var output: Double = 0

        public init() {}

        /// Every value inside its range; non-finite values take the default.
        public var clamped: Settings {
            let base = Settings()
            func clamp(_ value: Double, _ limits: ClosedRange<Double>, _ fallback: Double) -> Double {
                value.isFinite ? Swift.min(Swift.max(value, limits.lowerBound), limits.upperBound) : fallback
            }
            var s = Settings()
            s.threshold = clamp(threshold, -48...0, base.threshold)
            s.ratio = clamp(ratio, 1...16, base.ratio)
            s.attack = clamp(attack, 0.0001...0.08, base.attack)
            s.release = clamp(release, 0.012...0.9, base.release)
            s.detectorHighpass = clamp(detectorHighpass, 20...300, base.detectorHighpass)
            s.compMix = clamp(compMix, 0...1, base.compMix)
            s.strike = clamp(strike, -18...18, base.strike)
            s.body = clamp(body, -24...12, base.body)
            s.focus = clamp(focus, 30...4_000, base.focus)
            s.gate = clamp(gate, -90 ... -15, base.gate)
            s.fundamental = clamp(fundamental, 32...118, base.fundamental)
            s.ring = clamp(ring, 0.035...0.65, base.ring)
            s.foundation = clamp(foundation, 0...1, base.foundation)
            s.drive = clamp(drive, 0...30, base.drive)
            s.wash = clamp(wash, 0...1, base.wash)
            s.decay = clamp(decay, 0.12...8, base.decay)
            s.damping = clamp(damping, 500...14_000, base.damping)
            s.hitDuck = clamp(hitDuck, 0...1, base.hitDuck)
            s.washLowCut = clamp(washLowCut, 50...800, base.washLowCut)
            s.echoGrid = Swift.min(Swift.max(echoGrid, 0), Self.echoGridNames.count - 1)
            s.echoFeedback = clamp(echoFeedback, 0...0.85, base.echoFeedback)
            s.mix = clamp(mix, 0...1, base.mix)
            s.output = clamp(output, -24...12, base.output)
            return s
        }

        /// The names of `echoGrid`'s values, index 0 first. Stored by index: never reorder.
        public static let echoGridNames = ["Off", "1/16", "1/8", "Dotted 1/8", "1/4"]
    }

    /// A delay line of doubles, read between samples.
    private struct Line {
        let data: UnsafeMutablePointer<Double>
        let size: Int
        var position = 0

        init(length: Int) {
            size = Swift.max(2, length + 2)
            data = .allocate(capacity: size)
            data.initialize(repeating: 0, count: size)
        }

        func read(_ lag: Double) -> Double {
            let top = Double(size - 1)
            // NaN goes to the shortest lag: an index is never made from it.
            let held = lag >= 1 ? (lag <= top ? lag : top) : 1
            var q = Double(position) - held
            if q < 0 {
                q += Double(size)
                if q >= Double(size) { q = 0 }
            }
            let index = Swift.min(Int(q), size - 1)
            return Squish.lerp(data[index], data[(index + 1) % size], q - Double(index))
        }

        mutating func push(_ value: Double) {
            data[position] = value
            position += 1
            if position == size { position = 0 }
        }

        mutating func clear() {
            data.update(repeating: 0, count: size)
            position = 0
        }
    }

    public let sampleRate: Double
    public var settings: Settings {
        didSet {
            let held = settings.clamped
            if held != settings { settings = held }
            if held != oldValue { coefficients() }
        }
    }
    /// The song's tempo in BPM, which the echo grid counts in; 20 … 500 is used.
    public var tempo: Double = 120
    /// The compressor's gain reduction in dB as mixed in (0 or less), for a meter.
    public private(set) var reduction: Double = 0

    private static let driveOff = 0.0001
    private let fastA: Double, fastR: Double, slowK: Double, gateK: Double, smoothK: Double
    private var focusK = 0.0, keyK = 0.0, sendK = 0.0, dampK = 0.0, attackK = 0.0, releaseK = 0.0
    private var radius = 0.0, ringCos = 0.0, ringFeed = 0.0, grSlope = 0.0, gateLevel = 0.0
    private var driveAmount = 0.0, outGain = 1.0
    private var dryMix = false, neutral = true
    private var fast = 0.0, slow = 0.0, key = 0.0, comp = 0.0, gateGain = 1.0, ring1 = 0.0, ring2 = 0.0
    private var echoLag = 1.0
    private var focusLow = SIMD2<Double>.zero, keyLow = SIMD2<Double>.zero
    private var sendLow = SIMD2<Double>.zero, previous = SIMD2<Double>.zero
    private var tank: [Line]
    private var echo: [Line]
    private var lags = SIMD4<Double>.zero, dampState = SIMD4<Double>.zero, loopGain = SIMD4<Double>.zero

    public init(sampleRate: Double, settings: Settings = Settings()) {
        let rate = sampleRate > 0 && sampleRate.isFinite ? sampleRate : 48_000
        self.sampleRate = rate
        self.settings = settings.clamped
        func ms(_ t: Double) -> Double { -Foundation.expm1(-1_000 / (rate * t)) }
        fastA = ms(0.35)
        fastR = ms(12)
        slowK = ms(28)
        gateK = ms(36)
        smoothK = ms(4)
        let seconds: [Double] = [0.0191, 0.0297, 0.0371, 0.0437]
        var lines: [Line] = []
        for (index, time) in seconds.enumerated() {
            let lag = (rate * time).rounded()
            lags[index] = lag
            lines.append(Line(length: Int(lag)))
        }
        tank = lines
        echo = [Line(length: Int(rate * 3.01)), Line(length: Int(rate * 3.01))]
        coefficients()
    }

    deinit {
        // Two loops rather than `tank + echo`: concatenating would allocate, and a deinit may run
        // wherever the last reference drops.
        for line in tank { line.data.deallocate() }
        for line in echo { line.data.deallocate() }
    }

    /// Empties every line and follower; the settings stay.
    public func reset() {
        fast = 0; slow = 0; key = 0; comp = 0; gateGain = 1; ring1 = 0; ring2 = 0
        echoLag = 1
        focusLow = .zero; keyLow = .zero; sendLow = .zero; previous = .zero; dampState = .zero
        reduction = 0
        for index in tank.indices { tank[index].clear() }
        for index in echo.indices { echo[index].clear() }
    }

    /// Render thread: processes `frames` samples in place.
    public func process(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int) {
        process(left: left, right: right, keyLeft: nil, keyRight: nil, frames: frames)
    }

    /// Render thread: processes `frames` samples in place with a key, the desktop plug-in's side
    /// chain: the compressor's detector hears `keyLeft` and `keyRight` (`frames` samples each at
    /// least) in place of the sound. The hit detector, and with it the gate and the room's duck,
    /// still hears the sound. Without both sides of a key the sound keys itself, as in
    /// `process(left:right:frames:)`.
    public func process(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>,
                        keyLeft: UnsafePointer<Float>?, keyRight: UnsafePointer<Float>?, frames: Int) {
        let count = Swift.max(frames, 0)
        if let keyLeft, let keyRight {
            for frame in 0..<count {
                let out = tick(Double(left[frame]), Double(right[frame]),
                               keyLeft: Double(keyLeft[frame]), keyRight: Double(keyRight[frame]))
                left[frame] = Float(out.left)
                right[frame] = Float(out.right)
            }
        } else {
            for frame in 0..<count {
                let out = tick(Double(left[frame]), Double(right[frame]))
                left[frame] = Float(out.left)
                right[frame] = Float(out.right)
            }
        }
    }

    /// One stereo sample, in double precision (the desktop plug-in's `tick`, with the side chain
    /// fed from the input itself).
    func tick(_ inLeft: Double, _ inRight: Double) -> (left: Double, right: Double) {
        step(inLeft, inRight, inLeft, inRight)
    }

    /// One stereo sample with a key on the side chain. As in the desktop plug-in, a key sample
    /// that is not a number counts as silence and one beyond ±32 as ±32.
    func tick(_ inLeft: Double, _ inRight: Double, keyLeft: Double, keyRight: Double) -> (left: Double, right: Double) {
        step(inLeft, inRight, Self.keySample(keyLeft), Self.keySample(keyRight))
    }

    private static func keySample(_ value: Double) -> Double {
        value.isFinite ? Self.clamp(value, -32, 32) : 0
    }

    /// The desktop plug-in's `tick(x, side, tempo)`; `sideLeft` and `sideRight` are finite.
    @inline(__always)
    private func step(_ inLeft: Double, _ inRight: Double, _ sideLeft: Double, _ sideRight: Double)
        -> (left: Double, right: Double) {
        // Non-finite input enters as silence and touches no state, also where the neutral path
        // below would hand the input straight back.
        guard inLeft.isFinite, inRight.isFinite else { return (0, 0) }
        let s = settings
        let x = SIMD2(inLeft, inRight)
        let side = SIMD2(sideLeft, sideRight)
        var level = 0.0, keyLevel = 0.0
        for i in 0..<2 {
            focusLow[i] += focusK * (x[i] - focusLow[i])
            keyLow[i] += keyK * (side[i] - keyLow[i])
            level = Self.larger(level, Swift.abs(x[i] - 0.85 * focusLow[i]))
            keyLevel = Self.larger(keyLevel, Swift.abs(side[i] - keyLow[i]))
        }
        fast += (level > fast ? fastA : fastR) * (level - fast)
        slow += slowK * (level - slow)
        let hit = Self.clamp((fast - slow) / (0.78 * fast + 0.00008), 0, 1)
        key += (keyLevel > key ? fastA : fastR) * (keyLevel - key)
        let over = 20 * Foundation.log10(Self.larger(1e-10, key)) - s.threshold
        let wanted = grSlope * (over <= -3 ? 0 : over >= 3 ? over : (over + 3) * (over + 3) / 12)
        comp += (wanted > comp ? attackK : releaseK) * (wanted - comp)
        reduction = -comp * s.compMix
        let gateTarget = s.gate < -89.99 || fast >= gateLevel ? 1.0 : 0.0
        gateGain += (gateTarget > gateGain ? fastA : gateK) * (gateTarget - gateGain)
        if Swift.abs(gateTarget - gateGain) < 1e-12 { gateGain = gateTarget }
        let shape = Self.gain(Self.lerp(s.body, s.strike, hit)) * gateGain
        let crush = Self.lerp(1, Self.gain(-comp), s.compMix)
        let reson = ringFeed * (x[0] + x[1]) * 0.5 + ringCos * ring1 - radius * radius * ring2
        ring2 = ring1
        ring1 = reson
        let grid = Self.beats(s.echoGrid)
        let lag = sampleRate * 60 / Self.clamp(tempo, 20, 500) * grid
        echoLag += smoothK * (Self.larger(1, lag) - echoLag)
        let duck = 1 - hit * s.hitDuck
        var core = SIMD2<Double>.zero, send = SIMD2<Double>.zero, returns = SIMD2<Double>.zero
        for i in 0..<2 {
            let a = (x[i] * shape + reson * s.foundation * 2) * crush
            core[i] = Self.saturate(a, previous[i], driveAmount)
            previous[i] = a
            sendLow[i] += sendK * (core[i] - sendLow[i])
            send[i] = (core[i] - sendLow[i]) * duck
            returns[i] = echo[i].read(echoLag)
        }
        for i in 0..<2 {
            echo[i].push(grid > 0 ? send[i] + returns[1 - i] * s.echoFeedback : 0)
        }
        var tap = SIMD4<Double>.zero
        var sum = 0.0
        for i in 0..<4 {
            let t = tank[i].read(lags[i])
            dampState[i] += dampK * (t - dampState[i])
            tap[i] = dampState[i]
            sum += tap[i]
        }
        for i in 0..<4 {
            tank[i].push((i < 2 ? 1.0 : -1.0) * 0.4 * send[i % 2] + loopGain[i] * (tap[i] - 0.5 * sum))
        }
        var y = SIMD2<Double>.zero
        for i in 0..<2 {
            let wet = (tap[i] - tap[i + 2]) + (grid > 0 ? 0.6 * returns[i] : 0)
            let tail = wet * s.wash * duck
            y[i] = Self.fade(x[i], core[i] + tail, s.mix) * outGain
        }
        // Where the result is the input by construction, the input itself is returned.
        if dryMix || (neutral && gateGain == 1) { return (inLeft, inRight) }
        guard y[0].isFinite, y[1].isFinite else {
            reset()
            return (0, 0)
        }
        return (y[0], y[1])
    }

    private func coefficients() {
        let s = settings
        let fs = sampleRate
        func pole(_ hz: Double) -> Double { -Foundation.expm1(-2 * Double.pi * Swift.min(hz, 0.44 * fs) / fs) }
        func time(_ seconds: Double) -> Double { -Foundation.expm1(-1 / (fs * seconds)) }
        focusK = pole(s.focus)
        keyK = pole(s.detectorHighpass)
        sendK = pole(s.washLowCut)
        dampK = pole(s.damping)
        attackK = time(s.attack)
        releaseK = time(s.release)
        radius = Foundation.exp(-6.907755 / (s.ring * fs))
        let omega = 2 * Double.pi * s.fundamental / fs
        ringCos = 2 * radius * Foundation.cos(omega)
        ringFeed = 2 * (1 - radius) * Foundation.sin(omega)
        grSlope = 1 - 1 / s.ratio
        gateLevel = Self.gain(s.gate)
        driveAmount = Self.gain(s.drive) - 1
        outGain = Self.gain(s.output)
        dryMix = outGain == 1 && s.mix == 0
        neutral = outGain == 1 && s.body == 0 && s.strike == 0 && s.foundation == 0 && s.compMix == 0
            && driveAmount < Self.driveOff && s.wash == 0
        for i in 0..<4 { loopGain[i] = Foundation.exp(-6.907755 * lags[i] / (fs * s.decay)) }
    }

    /// The echo grid's note value in beats; 0 is off.
    private static func beats(_ index: Int) -> Double {
        switch index {
        case 1: 0.25
        case 2: 0.5
        case 3: 0.75
        case 4: 1
        default: 0
        }
    }

    /// dB to a factor.
    static func gain(_ decibels: Double) -> Double { Foundation.exp(decibels * 0.1151292546497023) }

    /// `std::max(a, b)`: `a < b ? b : a`.
    private static func larger(_ a: Double, _ b: Double) -> Double { a < b ? b : a }

    /// `std::clamp`, but NaN goes to the low end.
    private static func clamp(_ value: Double, _ low: Double, _ high: Double) -> Double {
        value < low || value.isNaN ? low : (high < value ? high : value)
    }

    /// `std::lerp` as libstdc++ writes it: exact at both ends and monotonic.
    static func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double {
        if (a <= 0 && b >= 0) || (a >= 0 && b <= 0) { return t * b + (1 - t) * a }
        if t == 1 { return b }
        let x = a + t * (b - a)
        return (t > 1) == (b > a) ? (b < x ? x : b) : (x < b ? x : b)
    }

    /// A crossfade whose ends are branches: t ≤ 0 is `a`, t ≥ 1 is `b`, exactly.
    private static func fade(_ a: Double, _ b: Double, _ t: Double) -> Double {
        t <= 0 ? a : t >= 1 ? b : lerp(a, b, t)
    }

    private static func primitive(_ x: Double) -> Double {
        let a = Swift.abs(x)
        return a - Foundation.log1p(a)
    }

    /// Antiderivative soft clipping of `x`, with `last` the previous input.
    private static func saturate(_ x: Double, _ last: Double, _ drive: Double) -> Double {
        guard drive >= driveOff else { return x }
        let a = x * drive, b = last * drive, dx = a - b
        let y = Swift.abs(dx) < 1e-5 ? (0.5 * (a + b)) / (1 + Swift.abs(0.5 * (a + b))) : (primitive(a) - primitive(b)) / dx
        return lerp(x, y * (1 + 0.16 * drive) / drive, Swift.min(drive, 1))
    }
}

extension Squish {
    /// One of the desktop plug-in's programs: its name and its settings.
    public struct Preset: Equatable, Sendable {
        public let name: String
        public let settings: Settings
    }

    /// The desktop plug-in's twelve programs (`Squish/Dsp.h`, `names` and `preset`) in its order and
    /// in this port's units (seconds, 0 … 1). Init is the default settings. `SquishTests` holds each
    /// one's desktop output as reference.
    public static let presets: [Preset] = {
        let names = ["Init", "Felt", "Rivet", "Keel", "Pocket", "Split Reed", "Carbon", "Salt Room", "Ballast",
                     "Ghost Steps", "Undertow", "Whiteout"]
        return names.enumerated().map { Preset(name: $0.element, settings: program($0.offset)) }
    }()

    /// The settings of program `index`; the defaults for Init and for a number past the list.
    private static func program(_ index: Int) -> Settings {
        var s = Settings()
        switch index {
        case 1: s.compMix = 0.52; s.ratio = 1.6; s.attack = 0.028
        case 2: s.strike = 7; s.body = -3; s.drive = 5
        case 3: s.foundation = 0.53; s.fundamental = 48; s.ring = 0.19; s.focus = 60; s.strike = 3
        case 4: s.compMix = 0.72; s.ratio = 3; s.threshold = -23; s.detectorHighpass = 135; s.body = -2
        case 5: s.strike = 10; s.body = -10; s.focus = 1_400; s.gate = -54
        case 6: s.drive = 21; s.strike = 3; s.mix = 0.63; s.output = -1
        case 7: s.wash = 0.36; s.decay = 0.47; s.hitDuck = 0.84; s.washLowCut = 300
        case 8: s.foundation = 0.38; s.fundamental = 57; s.compMix = 0.6; s.drive = 8
        case 9: s.wash = 0.56; s.echoGrid = 3; s.echoFeedback = 0.52; s.body = -3
        case 10: s.strike = -10; s.wash = 0.85; s.decay = 4.1; s.damping = 1_700; s.hitDuck = 0.25; s.echoGrid = 2
        case 11:
            s.strike = -15; s.body = 3; s.wash = 1; s.decay = 7.4; s.echoGrid = 4; s.echoFeedback = 0.71
            s.washLowCut = 240; s.hitDuck = 0.05
        default: break
        }
        return s
    }
}
