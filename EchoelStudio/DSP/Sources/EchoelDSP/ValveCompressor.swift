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
/// **The times** are programs (`timeNames`), not two knobs: four fixed pairs of onset and
/// recovery, and two automatic ones that add slower envelopes underneath, so a single peak is let
/// go quickly while a dense passage is held for seconds.
///
/// **The valve.** The held sound goes through the valve's curve, `tanh` around a bias that moves
/// with the reduction: the more it compresses, the further from the middle it idles and the more
/// 2nd harmonic it adds. The curve runs at four times the sample rate (`Oversampler4`), so its
/// overtones above half the sample rate are filtered away instead of folding back. That costs
/// `latencySamples`; the dry sound waits as long, so `mix` blends the two in step. The detector
/// does not wait, which lets the gain move that little bit ahead of the sound it holds.
///
/// With `midSide` the two gain cells hold the middle and the sides instead of left and right.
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
                            time: Swift.min(Swift.max(time, 0), ValveCompressor.timeNames.count - 1), midSide: midSide,
                            link: clamp(link, 0...1, base.link), mix: clamp(mix, 0...1, base.mix),
                            makeup: clamp(makeup, -12...12, base.makeup))
        }
    }

    /// The names of `Settings.time`, index 0 first.
    public static let timeNames = ["Fast", "Smooth", "Medium", "Slow", "Auto", "Auto Long"]
    /// Onset and recovery of each program, in seconds. Computed: nothing here is made on first use.
    static func onsetSeconds(_ program: Int) -> Double {
        switch program {
        case 2, 5: 0.0004
        case 3: 0.0008
        default: 0.0002
        }
    }

    static func recoverySeconds(_ program: Int) -> Double {
        switch program {
        case 0, 5: 0.3
        case 1: 0.8
        case 2, 4: 2
        default: 5
        }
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

    /// One gain cell: its reduction in dB, the gain that is, the two slow envelopes of the
    /// automatic programs, and the DC blocker after the valve.
    private struct Cell {
        var reduction = 0.0, gain = 1.0, medium = 0.0, long = 0.0
        var blockerIn = 0.0, blockerOut = 0.0
    }

    private let cells: UnsafeMutablePointer<Cell>
    private let overLeft = Oversampler4()
    private let overRight = Oversampler4()
    private let dryLine: UnsafeMutablePointer<Float>
    private let dryLength: Int
    private var dryPosition = 0

    private var program = 2, midSide = false, link = 1.0
    private var onset = 0.0, recovery = 0.0
    private let mediumOnset: Double, mediumRecovery: Double, longOnset: Double, longRecovery: Double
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
        mediumOnset = step(0.35)
        mediumRecovery = step(10)
        longOnset = step(2)
        longRecovery = step(25)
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
        program = s.time
        midSide = s.midSide
        link = s.link
        onset = -Foundation.expm1(-1 / (sampleRate * Self.onsetSeconds(program)))
        recovery = -Foundation.expm1(-1 / (sampleRate * Self.recoverySeconds(program)))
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
        var demand = wanted
        if program >= 4 {
            var medium = cell.pointee.medium
            medium += (wanted > medium ? mediumOnset : mediumRecovery) * (wanted - medium)
            cell.pointee.medium = medium < 1e-9 ? 0 : medium
            demand = Swift.max(demand, medium)
            if program == 5 {
                var long = cell.pointee.long
                long += (wanted > long ? longOnset : longRecovery) * (wanted - long)
                cell.pointee.long = long < 1e-9 ? 0 : long
                demand = Swift.max(demand, long)
            }
        }
        var held = cell.pointee.reduction
        held += (demand > held ? onset : recovery) * (demand - held)
        if held < 1e-9 { held = 0 }
        cell.pointee.reduction = held
        cell.pointee.gain = Deepmaster.gain(-held)
    }

    /// One sample of one side through its valve: the wet sound, `latencySamples` late. `before`
    /// is the gain the cell had a sample ago: the gain moves there in the four steps.
    @inline(__always)
    private func valve(_ input: Double, _ before: Double, _ over: Oversampler4, _ cell: UnsafeMutablePointer<Cell>) -> Double {
        let up = over.up(Float(input))
        let gain = cell.pointee.gain
        let bias = Self.idleBias * (2 - gain)
        let idle = Foundation.tanh(bias)
        let scale = 0.65 * driveNow
        let back = 1 / (scale * (1 - idle * idle))
        var z0: Float = 0, z1: Float = 0, z2: Float = 0, z3: Float = 0
        for step in 0..<4 {
            let sample = step == 0 ? up.0 : (step == 1 ? up.1 : (step == 2 ? up.2 : up.3))
            let cellGain = before + (gain - before) * 0.25 * Double(step + 1)
            let out = Float((Foundation.tanh(Double(sample) * cellGain * scale + bias) - idle) * back)
            if step == 0 { z0 = out } else if step == 1 { z1 = out } else if step == 2 { z2 = out } else { z3 = out }
        }
        let shaped = Double(over.down(z0, z1, z2, z3))
        var out = shaped - cell.pointee.blockerIn + blockerPole * cell.pointee.blockerOut
        if Swift.abs(out) < 1e-30 { out = 0 }
        cell.pointee.blockerIn = shaped
        cell.pointee.blockerOut = out
        return out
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
            var wetA = valve(a, beforeA, overLeft, cells) * makeupNow
            var wetB = valve(b, beforeB, overRight, second) * makeupNow
            if midSide { (wetA, wetB) = (wetA + wetB, wetA - wetB) }
            let outLeft = Float(dryLeft + mixNow * (wetA - dryLeft))
            let outRight = Float(dryRight + mixNow * (wetB - dryRight))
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
        reduction = Float(-Swift.max(cells.pointee.reduction, second.pointee.reduction))
    }
}
