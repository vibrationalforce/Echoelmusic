import Foundation

/// A console channel: the colour of an input stage that is driven, and the few broad bands a
/// channel strip offers. Own arithmetic; it models no particular device.
///
/// **The stage.** `circuit` picks what the sound is driven into (`circuitNames`): nothing (clean),
/// a symmetric curve that adds odd harmonics the way iron does when it fills (transformer), the
/// same curve around a bias far from its middle, which adds the 2nd as well (valve: more of it
/// than of the 3rd up to some 8 dB of drive, above that the 3rd leads), or around a small bias
/// (class A). `even` and `odd` add a 2nd and a 3rd of their own to what the circuit gives, the
/// clean one too, and the way round the circuit's own go: more Even is more of the 2nd in every
/// circuit, never less of what the valve gives. The whole curve stays one that never turns back,
/// so however hard it is driven, a louder sample never comes out lower. `drive` pushes the sound into the stage; the result is
/// brought back to the level a sine at −6 dBFS came in at, so the drive changes the colour more
/// than the loudness. That level belongs to the drive that plays: while Drive, Even or Odd are
/// turned it is measured again every 16 samples, and a change of circuit takes its level along
/// at once.
///
/// The curve runs at four times the sample rate (`Oversampler4`), so the overtones it makes
/// between half the sample rate and three and a half times the rate are filtered away instead of
/// folding back; higher ones still fold under a hard drive (`ConsoleChannelTests` pins how much).
/// That costs `latencySamples`, in every circuit, the clean one too: the latency never changes.
/// A bent sound carries an offset, and the blocker behind the stage gives it back after the sound
/// has ended: `tailSeconds`.
///
/// **Around it.** `crosstalk` lets a little of each side into the other before the stage, as
/// neighbouring channels of a desk do. A 12 dB/octave low cut before the stage (`lowCut`; at 20 Hz
/// it is out of the path, and it fades in and out of it over some ten milliseconds, keeping its
/// corner while it goes; between two corners it moves at once, and the kernel that sets it
/// glides it there), and after it a low shelf at
/// 100 Hz, a broad bell at `midFrequency` and a high shelf at 10 kHz. A band at 0 dB returns what
/// it was given bit for bit.
///
/// A sample that is not a number comes out as silence and empties the channel. Owned by the
/// render thread: set `settings` and call `process` from that thread. Nothing allocates after
/// `init`.
public final class ConsoleChannel: @unchecked Sendable {
    public struct Settings: Equatable, Codable, Sendable {
        /// What the sound is driven into (`circuitNames`).
        public var circuit: Int
        /// How hard, in dB (0 … 24).
        public var drive: Double
        /// A 2nd harmonic of its own: 0 none … 1.
        public var even: Double
        /// A 3rd harmonic of its own: 0 none … 1.
        public var odd: Double
        /// How much of each side reaches the other, in dB (−100, none … −30).
        public var crosstalk: Double
        /// The low cut's corner in Hz (20, out of the path … 400).
        public var lowCut: Double
        /// The low shelf at 100 Hz, in dB (−12 … 12).
        public var low: Double
        /// The bell's gain in dB (−12 … 12) and its centre in Hz (200 … 8 000).
        public var mid: Double
        public var midFrequency: Double
        /// The high shelf at 10 kHz, in dB (−12 … 12).
        public var high: Double
        /// The output level in dB (−24 … 12).
        public var output: Double

        public init(circuit: Int = 1, drive: Double = 6, even: Double = 0, odd: Double = 0, crosstalk: Double = -100,
                    lowCut: Double = 20, low: Double = 0, mid: Double = 0, midFrequency: Double = 1_000, high: Double = 0,
                    output: Double = 0) {
            self.circuit = circuit
            self.drive = drive
            self.even = even
            self.odd = odd
            self.crosstalk = crosstalk
            self.lowCut = lowCut
            self.low = low
            self.mid = mid
            self.midFrequency = midFrequency
            self.high = high
            self.output = output
        }

        /// Every value inside its range; non-finite values take the default.
        public var clamped: Settings {
            let base = Settings()
            func clamp(_ value: Double, _ range: ClosedRange<Double>, _ fallback: Double) -> Double {
                value.isFinite ? Swift.min(Swift.max(value, range.lowerBound), range.upperBound) : fallback
            }
            return Settings(circuit: Swift.min(Swift.max(circuit, 0), ConsoleChannel.circuitCount - 1),
                            drive: clamp(drive, 0...24, base.drive), even: clamp(even, 0...1, base.even),
                            odd: clamp(odd, 0...1, base.odd), crosstalk: clamp(crosstalk, -100...(-30), base.crosstalk),
                            lowCut: clamp(lowCut, 20...400, base.lowCut), low: clamp(low, -12...12, base.low),
                            mid: clamp(mid, -12...12, base.mid), midFrequency: clamp(midFrequency, 200...8_000, base.midFrequency),
                            high: clamp(high, -12...12, base.high), output: clamp(output, -24...12, base.output))
        }
    }

    /// The names of `Settings.circuit`, index 0 first.
    public static let circuitNames = ["Clean", "Transformer", "Valve", "Class A"]
    /// How many circuits there are. Computed: the render thread reads it when it holds a setting
    /// in its range, and a stored list would be made on first use.
    public static var circuitCount: Int { 4 }
    /// The bias each circuit's curve sits around.
    static func bias(_ circuit: Int) -> Double {
        switch circuit {
        case 2: 0.23
        case 3: 0.09
        default: 0
        }
    }

    /// The share of the squared and the cubed sound that `even` and `odd` at 1 add.
    static var harmonicShare: Double { 0.3 }
    /// The level the result is brought back to: a sine at this amplitude keeps its level.
    static var referenceAmplitude: Double { 0.5 }
    /// The points of the cycle the level is measured over, and how many samples lie between two
    /// measurements while Drive, Even or Odd are on their way.
    static var levelPoints: Int { 64 }
    static var levelSpan: Int { 16 }
    /// The corners of the two shelves, in Hz.
    static var lowShelfHertz: Double { 100 }
    static var highShelfHertz: Double { 10_000 }

    /// How far the output sits behind the input, in samples, at every rate and in every circuit.
    /// Computed: the render thread may read it.
    public static var latencySamples: Int { Oversampler4.latencySamples }
    public var latencySamples: Int { Self.latencySamples }
    /// How long the channel still sounds after its input has ended, beyond the latency: the 4 Hz
    /// blocker giving back the offset of a bent sound, and the bands ringing down. Measured at the
    /// hardest drive (`ConsoleChannelTests`). Computed, like the latency.
    public static var tailSeconds: Double { 0.5 }

    public var settings: Settings {
        didSet {
            settings = settings.clamped
            if settings != oldValue { update() }
        }
    }

    public let sampleRate: Double

    /// One side: the low cut, the three bands and the DC blocker after the stage.
    private struct Side {
        var cut = Deepmaster.Section()
        var low = Deepmaster.Section(), mid = Deepmaster.Section(), high = Deepmaster.Section()
        var blocker = Deepmaster.DCBlock()
    }

    private let sides: UnsafeMutablePointer<Side>
    private let overLeft = Oversampler4()
    private let overRight = Oversampler4()
    private var cut = Deepmaster.Coefficients(), low = Deepmaster.Coefficients()
    private var mid = Deepmaster.Coefficients(), high = Deepmaster.Coefficients()
    private var circuit = 1, curved = true
    private var bias = 0.0, idle = 0.0, slope = 1.0
    /// A curve around a bias above its middle bends downwards: its own 2nd has the other sign,
    /// and Even follows it.
    private var evenWay = 1.0
    private let blockerPole: Double
    private let glide: Double
    /// One cycle of a sine, `levelPoints` long, and how much of a glide's way is left after
    /// `levelSpan` samples.
    private let cycle: UnsafeMutablePointer<Double>
    private let ahead: Double
    /// The level on its way: the step a sample, the samples the step still holds for, and whether
    /// it has arrived where the targets are.
    private var normStep = 0.0, normSteps = 0, levelSettled = true
    private var driveTarget = 1.0, driveNow = 1.0
    private var normTarget = 1.0, normNow = 1.0
    private var evenTarget = 0.0, evenNow = 0.0
    private var oddTarget = 0.0, oddNow = 0.0
    private var crossTarget = 0.0, crossNow = 0.0
    private var outTarget = 1.0, outNow = 1.0
    /// How much of the low cut is in the path, 0 … 1.
    private var cutTarget = 0.0, cutNow = 0.0
    private var hasRun = false

    public init(sampleRate: Double, settings: Settings = Settings()) {
        let rate = sampleRate > 0 && sampleRate.isFinite ? sampleRate : 48_000
        self.sampleRate = rate
        sides = .allocate(capacity: 2)
        sides.initialize(repeating: Side(), count: 2)
        blockerPole = 1 - Deepmaster.pole(4, rate)
        let step = 1 - Foundation.exp(-1 / (Compressor.gainGlideSeconds * rate))
        glide = step
        ahead = Foundation.pow(1 - step, Double(Self.levelSpan))
        cycle = .allocate(capacity: Self.levelPoints)
        for k in 0..<Self.levelPoints {
            (cycle + k).initialize(to: Foundation.sin(2 * Double.pi * (Double(k) + 0.5) / Double(Self.levelPoints)))
        }
        self.settings = settings.clamped
        update()
    }

    deinit {
        sides.deinitialize(count: 2)
        sides.deallocate()
        cycle.deinitialize(count: Self.levelPoints)
        cycle.deallocate()
    }

    /// Empties the channel; every gliding value at its target.
    public func reset() {
        sides[0] = Side()
        sides[1] = Side()
        overLeft.reset()
        overRight.reset()
        hasRun = false
        arrive()
    }

    private func arrive() {
        driveNow = driveTarget
        normNow = normTarget
        evenNow = evenTarget
        oddNow = oddTarget
        crossNow = crossTarget
        outNow = outTarget
        cutNow = cutTarget
        normStep = 0
        normSteps = 0
        levelSettled = true
    }

    private func update() {
        let s = settings, rate = sampleRate
        // The cut comes into the path with empty sections and fades in; turned to 20 Hz it fades
        // out while it still runs.
        if s.lowCut > 20, cutNow == 0, cutTarget == 0 {
            sides[0].cut = Deepmaster.Section()
            sides[1].cut = Deepmaster.Section()
        }
        cutTarget = s.lowCut > 20 ? 1 : 0
        // Going out of the path the cut keeps its corner and only fades: a corner thrown down to
        // 20 Hz under a sound would step by what the two filters differ in.
        if s.lowCut > 20 { cut = Deepmaster.filter(.highPass, rate, s.lowCut, 0.7071) }
        low = Deepmaster.filter(.lowShelf, rate, Self.lowShelfHertz, 0.7071, s.low)
        mid = Deepmaster.filter(.bell, rate, s.midFrequency, 0.7, s.mid)
        high = Deepmaster.filter(.highShelf, rate, Self.highShelfHertz, 0.7071, s.high)
        let switched = s.circuit != circuit
        circuit = s.circuit
        curved = s.circuit != 0
        bias = Self.bias(s.circuit)
        evenWay = bias > 0 ? -1 : 1
        idle = Foundation.tanh(bias)
        // What the curve does to a sound too quiet to bend: taken off behind it.
        slope = 1 - idle * idle
        driveTarget = Deepmaster.gain(s.drive)
        evenTarget = Self.harmonicShare * s.even
        oddTarget = Self.harmonicShare * s.odd
        crossTarget = s.crosstalk <= -100 ? 0 : Deepmaster.gain(s.crosstalk)
        outTarget = Deepmaster.gain(s.output)
        normTarget = level(drive: driveTarget, even: evenTarget, odd: oddTarget)
        guard hasRun else {
            arrive()
            return
        }
        // Another circuit is another curve at once, and its level with it: the level of what plays.
        if switched {
            normNow = level(drive: driveNow, even: evenNow, odd: oddNow)
            normStep = 0
            normSteps = 0
        }
        levelSettled = false
    }

    /// What brings a sine at the reference amplitude back to its level behind the curve, driven
    /// by `drive` with `even` and `odd`: one cycle through the curve.
    private func level(drive: Double, even: Double, odd: Double) -> Double {
        let swing = Self.referenceAmplitude * drive
        var sum = 0.0, squares = 0.0
        for k in 0..<Self.levelPoints {
            let z = curve(swing * cycle[k], even, odd)
            sum += z
            squares += z * z
        }
        let mean = sum / Double(Self.levelPoints)
        let power = Swift.max(squares / Double(Self.levelPoints) - mean * mean, 0)
        return power > 1e-18 ? Self.referenceAmplitude / (2 * power).squareRoot() : 1 / Swift.max(drive, 1e-9)
    }

    /// The stage's curve at the driven sample `y`: the circuit's own, and on what that gives,
    /// `even` and `odd` of the harmonics of their own. With shares of 0.3 at most its slope
    /// never falls under a half of the circuit's, so the whole curve never turns back.
    @inline(__always)
    private func curve(_ y: Double, _ even: Double, _ odd: Double) -> Double {
        let base = curved ? (Foundation.tanh(y + bias) - idle) / slope : y
        guard even != 0 || odd != 0 else { return base }
        let square = base * base
        return base + (evenWay * even * square - odd * square * base) / (1 + square)
    }

    /// One sample of one side through the stage and the bands.
    @inline(__always)
    private func channel(_ input: Double, _ over: Oversampler4, _ side: UnsafeMutablePointer<Side>) -> Double {
        var cutSound = input
        if cutNow > 0 { cutSound += cutNow * (side.pointee.cut.tick(input, cut) - input) }
        let up = over.up(Float(cutSound))
        // The level is taken at the curve's own rate, in front of the filter back down: what that
        // filter still holds of another drive or circuit then has that one's level.
        let drive = driveNow, even = evenNow, odd = oddNow, norm = normNow
        let z0 = Float(curve(Double(up.0) * drive, even, odd) * norm), z1 = Float(curve(Double(up.1) * drive, even, odd) * norm)
        let z2 = Float(curve(Double(up.2) * drive, even, odd) * norm), z3 = Float(curve(Double(up.3) * drive, even, odd) * norm)
        // A bent sound carries an offset: a blocker at 4 Hz takes it off.
        var x = side.pointee.blocker.tick(Double(over.down(z0, z1, z2, z3)), blockerPole)
        x = side.pointee.low.tick(x, low)
        x = side.pointee.mid.tick(x, mid)
        return side.pointee.high.tick(x, high)
    }

    /// Processes `frames` samples in place.
    public func process(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int) {
        guard frames > 0 else { return }
        hasRun = true
        let second = sides + 1
        for index in 0..<frames {
            let inLeft = left[index], inRight = right[index]
            guard inLeft.isFinite, inRight.isFinite else {
                reset()
                hasRun = true
                left[index] = 0
                right[index] = 0
                continue
            }
            if !levelSettled { moveLevel() }
            crossNow += glide * (crossTarget - crossNow)
            outNow += glide * (outTarget - outNow)
            if crossNow < 1e-9, crossTarget == 0 { crossNow = 0 }
            cutNow += glide * (cutTarget - cutNow)
            if cutNow < 1e-9, cutTarget == 0 { cutNow = 0 }
            // Held to a thousand times full scale: the filters stay finite whatever arrives.
            var l = Double(Swift.min(Swift.max(-1_000, inLeft), 1_000))
            var r = Double(Swift.min(Swift.max(-1_000, inRight), 1_000))
            if crossNow != 0 {
                let cross = crossNow
                (l, r) = ((l + cross * r) / (1 + cross), (r + cross * l) / (1 + cross))
            }
            let outLeft = Float(channel(l, overLeft, sides) * outNow)
            let outRight = Float(channel(r, overRight, second) * outNow)
            guard outLeft.isFinite, outRight.isFinite else {
                reset()
                hasRun = true
                left[index] = 0
                right[index] = 0
                continue
            }
            left[index] = outLeft
            right[index] = outRight
        }
        for index in 0..<2 {
            flush(&sides[index].cut)
            flush(&sides[index].low)
            flush(&sides[index].mid)
            flush(&sides[index].high)
            if Swift.abs(sides[index].blocker.previousOutput) < 1e-30 { sides[index].blocker.previousOutput = 0 }
        }
    }

    /// One sample of Drive, Even and Odd on their way, and of the level that goes with them. The
    /// level is not a glide of its own: every `levelSpan` samples it is measured for where the
    /// three will be that many samples on, and it moves there in a straight line.
    @inline(__always)
    private func moveLevel() {
        driveNow += glide * (driveTarget - driveNow)
        evenNow += glide * (evenTarget - evenNow)
        oddNow += glide * (oddTarget - oddNow)
        if Swift.abs(driveTarget - driveNow) < 1e-7 * driveTarget { driveNow = driveTarget }
        if Swift.abs(evenTarget - evenNow) < 1e-9 { evenNow = evenTarget }
        if Swift.abs(oddTarget - oddNow) < 1e-9 { oddNow = oddTarget }
        if normSteps > 0 {
            normNow += normStep
            normSteps -= 1
        }
        guard normSteps == 0 else { return }
        if driveNow == driveTarget, evenNow == evenTarget, oddNow == oddTarget {
            normNow = normTarget
            normStep = 0
            levelSettled = true
        } else {
            let next = level(drive: driveTarget + (driveNow - driveTarget) * ahead,
                             even: evenTarget + (evenNow - evenTarget) * ahead,
                             odd: oddTarget + (oddNow - oddTarget) * ahead)
            normStep = (next - normNow) / Double(Self.levelSpan)
            normSteps = Self.levelSpan
        }
    }

    /// A band that has rung down to nothing holds nothing: values that small only cost time.
    private func flush(_ section: inout Deepmaster.Section) {
        if Swift.abs(section.z1) < 1e-30 { section.z1 = 0 }
        if Swift.abs(section.z2) < 1e-30 { section.z2 = 0 }
    }
}
