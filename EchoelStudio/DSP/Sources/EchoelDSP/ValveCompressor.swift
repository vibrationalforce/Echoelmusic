import Foundation

/// A valve compressor of the variable-gain kind: there is no ratio. The gain is a valve whose
/// bias the sound's own level pushes down, so the harder the sound, the more it is held, softly
/// at first and firmly at the top. Own arithmetic; it models no particular device.
///
/// **The gain cell.** Each side's detector hears that side after its own gain (a feedback loop,
/// so the compression eases in), driven by `drive` against `threshold`. What it asks for grows
/// with the cube of the level above the knee: `10·log10(1 + excess³)` dB. `link` lets the louder
/// side speak for both.
///
/// **The times** are programs (`timeNames`), not two knobs. Four fixed ones form a series of
/// their own: the first takes hold in a quarter of a millisecond and lets go in 0.12 s, and each
/// one after it is three times as slow in both (`onsetSeconds`, `recoverySeconds`). The loop
/// closes in faster than the onset says, the more so the harder the sound. Two automatic ones let
/// go by how long the sound has been asking to be held: a slow envelope follows what it asked for
/// a moment ago (up in a second, down with the program's slow recovery), and the nearer that
/// envelope is to the most the sound asked for, the further the recovery has moved from the first
/// program's to the slowest's ("Auto"), or from the second's to three times the slowest's
/// ("Auto Long"). A single peak is let go quickly; a dense passage is held.
///
/// **The valve.** The held sound goes through the valve's curve, `tanh` around a bias that moves
/// with the reduction: the more it compresses, the further from the middle it idles and the more
/// 2nd harmonic it adds. The curve runs at four times the sample rate (`Oversampler4`), so the
/// overtones it makes between half the sample rate and three and a half times the rate are
/// filtered away instead of folding back; higher ones still fold under the hardest drive
/// (`ValveCompressorTests` pins how much). That costs `latencySamples`; the dry sound waits as
/// long, so `mix` blends the two in step. The detector does not wait, which lets the gain move
/// that little bit ahead of the sound it holds.
///
/// With `midSide` the two gain cells hold the middle and the sides instead of left and right. They
/// are made and taken apart again at the same instant, at the valve's own rate, so the switch
/// leaves no moment in which one is read as the other; where the two cells hold differently, the
/// sound steps by that difference.
///
/// A sample that is not a number comes out as silence and empties the compressor. Owned by the
/// render thread: set `settings` and call `process` from that thread. Nothing allocates after
/// `init`.
public final class ValveCompressor: @unchecked Sendable {
    public struct Settings: Equatable, Codable, Sendable {
        /// How hard the sound drives the valve, in dB (0 … 18).
        public var drive: Double
        /// dBFS, −32 … 0.
        public var threshold: Double
        /// The time program (`timeNames`).
        public var time: Int
        /// The two gain cells hold middle and sides instead of left and right.
        public var midSide: Bool
        /// How much the louder side speaks for both: 0 each for itself … 1 one gain.
        public var link: Double
        /// Dry 0 … 1 compressed.
        public var mix: Double
        /// dB, −12 … 12.
        public var makeup: Double

        public init(drive: Double = 6, threshold: Double = -12, time: Int = 2, midSide: Bool = false, link: Double = 1,
                    mix: Double = 1, makeup: Double = 0) {
            self.drive = drive
            self.threshold = threshold
            self.time = time
            self.midSide = midSide
            self.link = link
            self.mix = mix
            self.makeup = makeup
        }

        /// Every value inside its range; non-finite values take the default.
        public var clamped: Settings {
            let base = Settings()
            func clamp(_ value: Double, _ range: ClosedRange<Double>, _ fallback: Double) -> Double {
                value.isFinite ? Swift.min(Swift.max(value, range.lowerBound), range.upperBound) : fallback
            }
            return Settings(drive: clamp(drive, 0...18, base.drive), threshold: clamp(threshold, -32...0, base.threshold),
                            time: Swift.min(Swift.max(time, 0), ValveCompressor.programCount - 1), midSide: midSide,
                            link: clamp(link, 0...1, base.link), mix: clamp(mix, 0...1, base.mix),
                            makeup: clamp(makeup, -12...12, base.makeup))
        }
    }

    /// The names of `Settings.time`, index 0 first.
    public static let timeNames = ["Fast", "Smooth", "Medium", "Slow", "Auto", "Auto Long"]
    /// How many programs there are. Computed: the render thread reads it when it holds a setting
    /// in its range, and a stored list would be made on first use.
    public static var programCount: Int { 6 }
    /// The first fixed program's onset and recovery in seconds, and how much slower each next is.
    static var firstOnsetSeconds: Double { 0.000_25 }
    static var firstRecoverySeconds: Double { 0.12 }
    static var programRatio: Double { 3 }
    /// The slow envelope of the automatic programs: how long it takes to follow up what the sound
    /// asks for. Down it takes the program's slow recovery (in a fixed program the slowest one's).
    static var sustainOnsetSeconds: Double { 1 }
    /// How long what the sound asked for counts as asked "a moment ago", in seconds: longer than
    /// the gap between two peaks of the lowest tone.
    static var recentSeconds: Double { 0.05 }

    /// The `step`th value of the series that starts at `first`.
    private static func series(_ first: Double, _ step: Int) -> Double {
        var value = first
        for _ in 0..<Swift.max(0, step) { value *= programRatio }
        return value
    }

    /// The onset of each program, in seconds: "Auto" takes hold as "Smooth" does, "Auto Long" as
    /// "Medium". Computed: nothing here is made on first use.
    static func onsetSeconds(_ program: Int) -> Double {
        series(firstOnsetSeconds, program < 4 ? program : program - 3)
    }

    /// The recovery of each program, in seconds. For an automatic one it is where the recovery
    /// starts, after a single peak; `slowRecoverySeconds` is where it ends.
    static func recoverySeconds(_ program: Int) -> Double {
        series(firstRecoverySeconds, program < 4 ? program : program - 4)
    }

    /// Where an automatic program's recovery ends once the compression has lasted, in seconds.
    static func slowRecoverySeconds(_ program: Int) -> Double {
        series(firstRecoverySeconds, program - 1)
    }

    /// The level at the detector above which the valve starts to hold, and the idle bias.
    static var kneeLevel: Double { 0.55 }
    static var idleBias: Double { 0.075 }

    /// How far the output sits behind the input, in samples, at every rate: the oversampling's
    /// filters. Computed: the render thread may read it.
    public static var latencySamples: Int { Oversampler4.latencySamples }
    public var latencySamples: Int { Self.latencySamples }
    /// How long the compressor still sounds after its input has ended, beyond the latency: the
    /// 3 Hz blocker giving back the offset the valve's curve made. Measured at the hardest drive
    /// (`ValveCompressorTests`). Computed, like the latency.
    public static var tailSeconds: Double { 0.6 }

    public var settings: Settings {
        didSet {
            settings = settings.clamped
            update()
        }
    }

    public let sampleRate: Double
    /// The gain reduction right now, in dB (0 or less): the harder-held side's, for a meter.
    public private(set) var reduction: Float = 0

    /// One gain cell: its reduction in dB, the gain that is, what the sound asked for a moment
    /// ago, the most it asked for, and the slow envelope that says how long it has been asking.
    private struct Cell {
        var reduction = 0.0, gain = 1.0, recent = 0.0, most = 0.0, sustained = 0.0
    }

    /// What one cell's valve does for one sample: the gain it had and has, where it idles, and
    /// what brings a quiet sound back to its level behind the curve.
    private struct Curve {
        var before = 1.0, gain = 1.0, bias = 0.0, idle = 0.0, back = 1.0
    }

    private let cells: UnsafeMutablePointer<Cell>
    private let overLeft = Oversampler4()
    private let overRight = Oversampler4()
    private let dryLine: UnsafeMutablePointer<Float>
    private let dryLength: Int
    private var dryPosition = 0

    private var midSide = false, link = 1.0
    private var onset = 0.0, recovery = 0.0
    /// An automatic program's recovery, as times: where it starts and how far it moves.
    private var automatic = false, quickSeconds = 0.0, slowerSeconds = 0.0
    private let sustainOnset: Double, recentRelease: Double
    private var sustainRecovery = 0.0
    /// The DC blockers behind the valves, one a side: what went in and came out a sample ago.
    private var blockedInLeft = 0.0, blockedOutLeft = 0.0, blockedInRight = 0.0, blockedOutRight = 0.0
    private let blockerPole: Double
    private let glide: Double
    private var driveTarget = 1.0, driveNow = 1.0
    private var thresholdTarget = 1.0, thresholdNow = 1.0
    private var mixTarget = 1.0, mixNow = 1.0
    private var makeupTarget = 1.0, makeupNow = 1.0
    private var hasRun = false

    public init(sampleRate: Double, settings: Settings = Settings()) {
        let rate = sampleRate > 0 && sampleRate.isFinite ? sampleRate : 48_000
        self.sampleRate = rate
        cells = .allocate(capacity: 2)
        cells.initialize(repeating: Cell(), count: 2)
        dryLength = Self.latencySamples
        dryLine = .allocate(capacity: 2 * dryLength)
        dryLine.initialize(repeating: 0, count: 2 * dryLength)
        func step(_ seconds: Double) -> Double { -Foundation.expm1(-1 / (rate * seconds)) }
        sustainOnset = step(Self.sustainOnsetSeconds)
        recentRelease = step(Self.recentSeconds)
        blockerPole = 1 - Deepmaster.pole(3, rate)
        glide = 1 - Foundation.exp(-1 / (Compressor.gainGlideSeconds * rate))
        self.settings = settings.clamped
        update()
    }

    deinit {
        cells.deinitialize(count: 2)
        cells.deallocate()
        dryLine.deallocate()
    }

    /// Lets go of everything it holds.
    public func reset() {
        cells[0] = Cell()
        cells[1] = Cell()
        overLeft.reset()
        overRight.reset()
        dryLine.update(repeating: 0, count: 2 * dryLength)
        dryPosition = 0
        blockedInLeft = 0
        blockedOutLeft = 0
        blockedInRight = 0
        blockedOutRight = 0
        reduction = 0
        hasRun = false
        arrive()
    }

    private func arrive() {
        driveNow = driveTarget
        thresholdNow = thresholdTarget
        mixNow = mixTarget
        makeupNow = makeupTarget
    }

    private func update() {
        let s = settings
        midSide = s.midSide
        link = s.link
        onset = -Foundation.expm1(-1 / (sampleRate * Self.onsetSeconds(s.time)))
        recovery = -Foundation.expm1(-1 / (sampleRate * Self.recoverySeconds(s.time)))
        automatic = s.time >= 4
        quickSeconds = Self.recoverySeconds(s.time)
        let slowest = automatic ? Self.slowRecoverySeconds(s.time) : Self.recoverySeconds(3)
        slowerSeconds = automatic ? slowest - quickSeconds : 0
        sustainRecovery = -Foundation.expm1(-1 / (sampleRate * slowest))
        driveTarget = Deepmaster.gain(s.drive)
        thresholdTarget = Deepmaster.gain(s.threshold)
        mixTarget = s.mix
        makeupTarget = Deepmaster.gain(s.makeup)
        if !hasRun { arrive() }
    }

    /// What `cell` asks for at the detector level `level`, taken into its envelopes: its new gain.
    @inline(__always)
    private func hold(_ cell: UnsafeMutablePointer<Cell>, _ level: Double) {
        let excess = Swift.max(0, level - Self.kneeLevel)
        let wanted = 10 * Foundation.log10(1 + excess * excess * excess)
        // What the sound asked for a moment ago: up at once, down in a twentieth of a second, so
        // it bridges a wave's own gaps and is gone soon after the sound. How long it has been
        // asking follows that slowly, in every program: a change to an automatic one finds it.
        var recent = cell.pointee.recent
        recent = wanted > recent ? wanted : recent - recentRelease * recent
        if recent < 1e-9 { recent = 0 }
        var sustained = cell.pointee.sustained
        sustained += (recent > sustained ? sustainOnset : sustainRecovery) * (recent - sustained)
        if sustained < 1e-9 { sustained = 0 }
        // The most it asked for goes down as slowly as that envelope, so in silence the share of
        // the two stays what the sound left it at.
        var most = cell.pointee.most
        most = recent > most ? recent : most - sustainRecovery * most
        if most < 1e-9 { most = 0 }
        var held = cell.pointee.reduction
        var letGo = recovery
        if automatic, most > 1e-6 {
            // The share that has lasted: next to none after a single peak, all of it in a dense
            // passage. A time constant of a tenth of a second and more is, as a step per sample,
            // its reciprocal to within a part in ten thousand.
            let lasted = Swift.min(sustained / most, 1)
            letGo = 1 / (sampleRate * (quickSeconds + slowerSeconds * lasted))
        }
        held += (wanted > held ? onset : letGo) * (wanted - held)
        if held < 1e-9 { held = 0 }
        cell.pointee.reduction = held
        cell.pointee.recent = recent
        cell.pointee.most = most
        cell.pointee.sustained = sustained
        cell.pointee.gain = Deepmaster.gain(-held)
    }

    /// The valve of `cell` for this sample, which had the gain `before` a sample ago.
    @inline(__always)
    private func curve(_ cell: UnsafeMutablePointer<Cell>, before: Double, scale: Double) -> Curve {
        let gain = cell.pointee.gain
        let bias = Self.idleBias * (2 - gain)
        let idle = Foundation.tanh(bias)
        return Curve(before: before, gain: gain, bias: bias, idle: idle, back: 1 / (scale * (1 - idle * idle)))
    }

    /// One of the four steps of a sample through the two valves, `part` of the way from the gain
    /// the cells had to the gain they have. With `midSide` the two sides become middle and sides
    /// in front of the valves and left and right again behind them, here, at the valves' rate.
    @inline(__always)
    private func shape(_ left: Float, _ right: Float, _ part: Double, _ a: Curve, _ b: Curve, _ scale: Double)
        -> (left: Float, right: Float) {
        let l = Double(left), r = Double(right)
        let inA = midSide ? 0.5 * (l + r) : l, inB = midSide ? 0.5 * (l - r) : r
        let outA = (Foundation.tanh(inA * (a.before + (a.gain - a.before) * part) * scale + a.bias) - a.idle) * a.back
        let outB = (Foundation.tanh(inB * (b.before + (b.gain - b.before) * part) * scale + b.bias) - b.idle) * b.back
        return midSide ? (Float(outA + outB), Float(outA - outB)) : (Float(outA), Float(outB))
    }

    /// Processes `frames` samples in place.
    public func process(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int) {
        guard frames > 0 else { return }
        hasRun = true
        let line = dryLine, length = dryLength
        let second = cells + 1
        for index in 0..<frames {
            let inLeft = left[index], inRight = right[index]
            guard inLeft.isFinite, inRight.isFinite else {
                reset()
                hasRun = true
                left[index] = 0
                right[index] = 0
                continue
            }
            driveNow += glide * (driveTarget - driveNow)
            thresholdNow += glide * (thresholdTarget - thresholdNow)
            mixNow += glide * (mixTarget - mixNow)
            if mixTarget == 0, mixNow < 1e-9 { mixNow = 0 }
            makeupNow += glide * (makeupTarget - makeupNow)
            let dryLeft = Double(line[dryPosition]), dryRight = Double(line[length + dryPosition])
            line[dryPosition] = inLeft
            line[length + dryPosition] = inRight
            dryPosition = dryPosition + 1 == length ? 0 : dryPosition + 1
            // Held to a thousand times full scale: the filters stay finite whatever arrives.
            let l = Double(Swift.min(Swift.max(-1_000, inLeft), 1_000))
            let r = Double(Swift.min(Swift.max(-1_000, inRight), 1_000))
            let a = midSide ? 0.5 * (l + r) : l
            let b = midSide ? 0.5 * (l - r) : r
            let beforeA = cells.pointee.gain, beforeB = second.pointee.gain
            let heard = driveNow / thresholdNow
            let levelA = Swift.abs(a) * heard * beforeA, levelB = Swift.abs(b) * heard * beforeB
            let loudest = Swift.max(levelA, levelB)
            hold(cells, levelA + link * (loudest - levelA))
            hold(second, levelB + link * (loudest - levelB))
            // The valves, at four times the rate; the gains move to where they are in the four steps.
            let scale = 0.65 * driveNow
            let curveA = curve(cells, before: beforeA, scale: scale), curveB = curve(second, before: beforeB, scale: scale)
            let upLeft = overLeft.up(Float(l)), upRight = overRight.up(Float(r))
            let z0 = shape(upLeft.0, upRight.0, 0.25, curveA, curveB, scale)
            let z1 = shape(upLeft.1, upRight.1, 0.5, curveA, curveB, scale)
            let z2 = shape(upLeft.2, upRight.2, 0.75, curveA, curveB, scale)
            let z3 = shape(upLeft.3, upRight.3, 1, curveA, curveB, scale)
            let shapedLeft = Double(overLeft.down(z0.left, z1.left, z2.left, z3.left))
            let shapedRight = Double(overRight.down(z0.right, z1.right, z2.right, z3.right))
            // A bent sound carries an offset: a blocker at 3 Hz takes it off each side.
            var blockedLeft = shapedLeft - blockedInLeft + blockerPole * blockedOutLeft
            var blockedRight = shapedRight - blockedInRight + blockerPole * blockedOutRight
            if Swift.abs(blockedLeft) < 1e-30 { blockedLeft = 0 }
            if Swift.abs(blockedRight) < 1e-30 { blockedRight = 0 }
            blockedInLeft = shapedLeft
            blockedOutLeft = blockedLeft
            blockedInRight = shapedRight
            blockedOutRight = blockedRight
            let wetLeft = blockedLeft * makeupNow, wetRight = blockedRight * makeupNow
            let outLeft = Float(dryLeft + mixNow * (wetLeft - dryLeft))
            let outRight = Float(dryRight + mixNow * (wetRight - dryRight))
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
        let deepest = Swift.max(cells.pointee.reduction, second.pointee.reduction)
        reduction = deepest > 0 ? Float(-deepest) : 0
    }
}
