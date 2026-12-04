import Foundation

/// A valve stage: the sound drives the grid of one valve in a common-cathode circuit, and what
/// comes off its plate is the result. Own synthesis from the published valve equations and the
/// circuit's arithmetic; it models no particular device, and the constants of both valves are its
/// own.
///
/// **The valve.** The plate current follows Koren's equations (N. Koren, "Improved vacuum tube
/// models for SPICE simulations", 1996). A triode's is `2·E₁ˣ / k_G1` with
/// `E₁ = (V_p / k_P)·ln(1 + exp(k_P·(1/μ + V_g / √(k_VB + V_p²))))`; a pentode's has the screen in
/// the plate's place inside `E₁` and the factor `atan(V_p / k_VB)`, the knee where its plate
/// bottoms out. The triode colours mostly with the 2nd harmonic until its grid clips; the pentode
/// adds more of the 3rd at every level and clips harder, at that knee.
///
/// **The circuit.** A plate resistor from the supply: the plate voltage is where the valve's
/// current meets that load line, solved once per grid voltage when the curves are made. A cathode
/// resistor with a capacitor across it: the cathode's voltage follows the average current in
/// `cathodeSeconds`, so a loud passage moves the idle point and the colour with it. `bias` is that
/// resistor: cold (−1, four times the resistance) idles near cut-off, hot (1, a quarter of it)
/// near the grid's limit. A coupling capacitor, a grid leak and a series resistor at the grid:
/// once the grid goes positive it draws current, which holds it near the cathode (the clip on
/// that side) and slowly charges the capacitor, so under a sustained hard drive the valve idles
/// colder and comes back over `couplingSeconds` — the way a driven stage answers to how it is
/// played. The leak is small against the series resistor on purpose: the idle point moves by about
/// a tenth of the overdrive, enough to shift the colour. A quiet sound right after a loud one is
/// held down for those milliseconds: hardly at a moderate drive, by more than half at the top of
/// `input`, and to near silence when the bias is cold as well.
///
/// **Little fold-back.** The curve runs at four times the sample rate (`Oversampler4`), so the
/// overtones it makes between half the sample rate and three and a half times the rate are
/// filtered away instead of folding back. Overtones higher than that still fold, and the higher
/// the tone the more: under a hard drive at full level a tone at 4 kHz leaves them some 45 dB
/// down and one at 15 kHz some 30 dB down (`TubeStageTests` pins both), at a moderate drive far
/// lower. That costs `latencySamples`; the dry sound waits as long, so `mix` blends the two in
/// step.
///
/// **Level.** `input` drives the grid harder; the result is brought back to the level a sine at
/// −6 dBFS came in at, so the drive changes the colour more than the loudness. A turned `input`
/// glides in dB, and the level is read for the drive that plays at that sample, so the way from
/// one drive to another is no louder than a sound that starts at the louder of the two. After
/// the valve a
/// first-order roll-off (`tone`; open at the top of its range) and a 10 Hz DC blocker. A stage
/// driven hard clips more on one side, and the blocker gives that offset back after the sound has
/// ended: `tailSeconds` is how long it takes.
///
/// A sample that is not a number comes out as silence and empties the stage. Owned by the render
/// thread: set `settings` and call `process` from that thread. Nothing allocates after `init`.
public final class TubeStage: @unchecked Sendable {
    public struct Settings: Equatable, Codable, Sendable {
        /// The valve: 0 a triode, 1 a pentode (`typeNames`).
        public var type: Int
        /// How hard the sound drives the grid, in dB (−12 … 36).
        public var input: Double
        /// Where the valve idles: −1 cold, near cut-off … 1 hot, near the grid's limit.
        public var bias: Double
        /// The corner of the roll-off after the valve, in Hz (1 000 … 20 000; at 20 000 it is open).
        public var tone: Double
        /// Dry 0 … 1 the stage.
        public var mix: Double
        /// The output level in dB (−24 … 12).
        public var output: Double

        public init(type: Int = 0, input: Double = 6, bias: Double = 0, tone: Double = 20_000, mix: Double = 1,
                    output: Double = 0) {
            self.type = type
            self.input = input
            self.bias = bias
            self.tone = tone
            self.mix = mix
            self.output = output
        }

        /// Every value inside its range; non-finite values take the default.
        public var clamped: Settings {
            let base = Settings()
            func clamp(_ value: Double, _ range: ClosedRange<Double>, _ fallback: Double) -> Double {
                value.isFinite ? Swift.min(Swift.max(value, range.lowerBound), range.upperBound) : fallback
            }
            return Settings(type: Swift.min(Swift.max(type, 0), 1), input: clamp(input, -12...36, base.input),
                            bias: clamp(bias, -1...1, base.bias), tone: clamp(tone, 1_000...20_000, base.tone),
                            mix: clamp(mix, 0...1, base.mix), output: clamp(output, -24...12, base.output))
        }
    }

    /// The names of `Settings.type`, index 0 first.
    public static let typeNames = ["Triode", "Pentode"]
    /// How far the output sits behind the input, in samples, at every rate: the oversampling's
    /// filters. Computed: the render thread may read it.
    public static var latencySamples: Int { Oversampler4.latencySamples }
    public var latencySamples: Int { Self.latencySamples }
    /// How long the stage still sounds after its input has ended, beyond the latency: the DC
    /// blocker giving back the offset of a clipped sound. Measured at the hardest drive
    /// (`TubeStageTests`): 100 dB down within this time. Computed, like the latency.
    public static var tailSeconds: Double { 0.2 }

    /// Volts at the grid for a full-scale sample at `input` 0 dB.
    static var gridVolts: Double { 1 }
    /// The level the result is brought back to: a sine at this amplitude keeps its level.
    static var referenceAmplitude: Double { 0.5 }
    /// How long the cathode's voltage takes to follow the average current.
    static var cathodeSeconds: Double { 0.025 }
    /// How long the coupling capacitor takes to lose what the grid's current charged it with.
    static var couplingSeconds: Double { 0.03 }
    /// The level that answers a drive is kept at this many drives, `levelSpacing` dB apart from
    /// `lowestInput`: the whole range of `input`. Computed: the render thread reads them.
    static var levelPoints: Int { 25 }
    static var levelSpacing: Double { 2 }
    static var lowestInput: Double { -12 }
    /// Natural logarithm per dB.
    static var neperPerDecibel: Double { 0.115_129_254_649_702_28 }

    public var settings: Settings {
        didSet {
            settings = settings.clamped
            update(typeChanged: settings.type != oldValue.type)
        }
    }

    public let sampleRate: Double

    /// One side's state.
    private struct Side {
        /// The coupling capacitor's voltage and the cathode's, in volts.
        var coupling = 0.0, cathode = 0.0
        var low = 0.0, blockerIn = 0.0, blockerOut = 0.0
    }

    private let sides: UnsafeMutablePointer<Side>
    private let overLeft = Oversampler4()
    private let overRight = Oversampler4()
    private let dryLine: UnsafeMutablePointer<Float>
    private let dryLength: Int
    private var dryPosition = 0
    /// The curves of both valves (made once per process, in `init`'s thread) and the one playing.
    private let curves: (ValveCurves, ValveCurves)
    private var fine: UnsafePointer<Double>
    private var coarse: UnsafePointer<Double>

    private let glide: Double
    private let capStep: Double
    private let cathodeStep: Double
    private let blockerPole: Double
    /// Cathode resistor over plate resistor: the cathode's voltage per volt across the plate load.
    private var cathodeRatio = 0.0
    private var idleCathode = 0.0
    /// The values the sound plays with: where they are set to, and where their glide has got to.
    /// The roll-off's coefficient glides too, so a thrown tone bends the sound instead of kinking it.
    private var toneTarget = 1.0, toneNow = 1.0
    /// `input` glides in dB. The drive (`gainNow`) and the level that answers it (`normNow`) are
    /// both read from where that glide has got to, so the two never part: gliding apart as two
    /// factors, the drive ran ahead of its level and an input turned up played many times too
    /// loud on the way.
    private var inputTarget = 0.0, inputNow = 0.0
    private var gainNow = 1.0, normNow = 1.0
    /// The natural logarithm of the level factor at `levelPoints` drives, for the valve and the
    /// bias that play; between two of them the level is read off the straight line.
    private let levels: UnsafeMutablePointer<Double>
    /// What a changed bias moved the level by at the drive that plays, as a logarithm: taken off
    /// at once and given back over the glide, so the level bends instead of stepping.
    private var levelTrim = 0.0
    private var levelsBias = Double.nan
    private var mixTarget = 1.0, mixNow = 1.0
    private var outTarget = 1.0, outNow = 1.0
    /// Whether a block has run since the start or the last `reset`: until one has, a setting is
    /// where the sound starts, not somewhere it glides to.
    private var hasRun = false

    public init(sampleRate: Double, settings: Settings = Settings()) {
        let rate = sampleRate > 0 && sampleRate.isFinite ? sampleRate : 48_000
        self.sampleRate = rate
        curves = (ValveCurves.triode, ValveCurves.pentode)
        fine = UnsafePointer(curves.0.fine)
        coarse = UnsafePointer(curves.0.coarse)
        sides = .allocate(capacity: 2)
        sides.initialize(repeating: Side(), count: 2)
        dryLength = Self.latencySamples
        dryLine = .allocate(capacity: 2 * dryLength)
        dryLine.initialize(repeating: 0, count: 2 * dryLength)
        levels = .allocate(capacity: Self.levelPoints)
        levels.initialize(repeating: 0, count: Self.levelPoints)
        glide = 1 - Foundation.exp(-1 / (Compressor.gainGlideSeconds * rate))
        capStep = 1 / (4 * rate * Self.couplingSeconds)
        cathodeStep = 1 / (4 * rate * Self.cathodeSeconds)
        blockerPole = 1 - 2 * Double.pi * 10 / rate
        self.settings = settings.clamped
        update(typeChanged: true)
    }

    deinit {
        sides.deinitialize(count: 2)
        sides.deallocate()
        dryLine.deallocate()
        levels.deallocate()
    }

    /// Empties the stage: the valve back at its idle point, the filters and the dry sound's wait
    /// cleared, every gliding value at its target.
    public func reset() {
        for side in 0..<2 { sides[side] = Side(cathode: idleCathode) }
        overLeft.reset()
        overRight.reset()
        dryLine.update(repeating: 0, count: 2 * dryLength)
        dryPosition = 0
        hasRun = false
        arrive()
    }

    /// Every gliding value at its target.
    private func arrive() {
        toneNow = toneTarget
        inputNow = inputTarget
        levelTrim = 0
        gainNow = Self.gridVolts * Foundation.exp(inputNow * Self.neperPerDecibel)
        normNow = Foundation.exp(level(at: inputNow))
        mixNow = mixTarget
        outNow = outTarget
    }

    /// The settings as the values the sound plays with.
    private func update(typeChanged: Bool) {
        let s = settings
        let valve = s.type == 1 ? curves.1 : curves.0
        fine = UnsafePointer(valve.fine)
        coarse = UnsafePointer(valve.coarse)
        cathodeRatio = valve.cathodeRatio * Foundation.pow(4, -s.bias)
        // The idle point: the cathode voltage at which the current through its resistor is the
        // current the valve passes at that bias. The difference rises with the voltage: bisect.
        var low = 0.0, high = ValveCurves.fineSpan
        for _ in 0..<40 {
            let middle = 0.5 * (low + high)
            if middle - cathodeRatio * plateDrop(-middle) < 0 { low = middle } else { high = middle }
        }
        idleCathode = 0.5 * (low + high)
        inputTarget = s.input
        if typeChanged || s.bias != levelsBias {
            // Another idle point has another level for every drive. What that moves at the drive
            // that plays is held back and let go over the glide.
            let before = level(at: inputNow)
            measureLevels()
            levelsBias = s.bias
            levelTrim += before - level(at: inputNow)
        }
        toneTarget = s.tone >= 20_000 ? 1 : 1 - Foundation.exp(-2 * Double.pi * Swift.min(s.tone, 0.45 * sampleRate) / sampleRate)
        mixTarget = s.mix
        outTarget = Foundation.pow(10, s.output / 20)
        if typeChanged || !hasRun {
            // Another valve idles elsewhere, and so does a stage that has not played yet: start
            // it there instead of letting it travel.
            for side in 0..<2 {
                sides[side].cathode = idleCathode
                sides[side].coupling = 0
            }
            // The other valve's level belongs to its curve: both change in the same sample.
            levelTrim = 0
            normNow = Foundation.exp(level(at: inputNow))
        }
        if !hasRun { arrive() }
    }

    /// The level for every drive: at each, one cycle of a sine at the reference amplitude through
    /// the idle curve, and the factor that brings its fundamental's power back to the reference.
    private func measureLevels() {
        let points = 32
        for index in 0..<Self.levelPoints {
            let input = Self.lowestInput + Double(index) * Self.levelSpacing
            let swing = Self.referenceAmplitude * Self.gridVolts * Foundation.exp(input * Self.neperPerDecibel)
            var sum = 0.0, squares = 0.0
            for k in 0..<points {
                let drop = plateDrop(-idleCathode + swing * Foundation.sin(2 * Double.pi * (Double(k) + 0.5) / Double(points)))
                sum += drop
                squares += drop * drop
            }
            let mean = sum / Double(points)
            let power = Swift.max(squares / Double(points) - mean * mean, 0)
            // A valve that passes nothing at this drive gets a level too small to hear, not none:
            // a logarithm has no zero.
            levels[index] = power > 1e-18 ? Foundation.log(Self.referenceAmplitude / (2 * power).squareRoot()) : -60
        }
    }

    /// The logarithm of the level factor for `input` dB of drive, off the line between the two
    /// measured drives around it.
    @inline(__always)
    private func level(at input: Double) -> Double {
        let last = Double(Self.levelPoints - 1)
        let position = Swift.min(Swift.max(0, (input - Self.lowestInput) / Self.levelSpacing), last)
        let index = Swift.min(Int(position), Self.levelPoints - 2)
        let between = position - Double(index)
        return levels[index] + between * (levels[index + 1] - levels[index])
    }

    /// Where `drive` lies in the playing valve's curves: the first of the four points around it and
    /// how far it is between the middle two. `drive` is finite.
    @inline(__always)
    private func place(_ drive: Double) -> (UnsafePointer<Double>, Double) {
        if drive >= -8, drive < 8 {
            // Held to the last point: a drive a rounding step under 8 lands on 2 048 exactly.
            let position = (drive + 8) * 128
            let index = Swift.min(Int(position), ValveCurves.fineCount - 1)
            return (fine + 2 * index, position - Double(index))
        }
        // In this order a value that is not a number is held too (`max(x, y)` keeps `x` unless `y >= x`).
        let held = Swift.min(Swift.max(-96, drive), 96)
        let position = (held + 96) * (8.0 / 3.0)
        let index = Swift.min(Int(position), 511)
        return (coarse + 2 * index, position - Double(index))
    }

    /// The curve through four points a step apart, at `f` between the middle two (Catmull-Rom).
    @inline(__always)
    private static func curve(_ a: Double, _ b: Double, _ c: Double, _ d: Double, _ f: Double) -> Double {
        b + 0.5 * f * (c - a + f * (2 * a - 5 * b + 4 * c - d + f * (3 * (b - c) + d - a)))
    }

    /// The volts across the plate load at the grid drive `drive`.
    @inline(__always)
    private func plateDrop(_ drive: Double) -> Double {
        let (points, f) = place(drive)
        return Self.curve(points[0], points[2], points[4], points[6], f)
    }

    /// A value so small that it only costs time is none at all.
    @inline(__always)
    private static func rest(_ x: Double) -> Double { Swift.abs(x) < 1e-30 ? 0 : x }

    /// One sample of one side through the valve: the wet sound, `latencySamples` late.
    @inline(__always)
    private func valve(_ input: Float, _ over: Oversampler4, _ side: UnsafeMutablePointer<Side>) -> Double {
        // Held to a thousand times full scale: the filters stay finite whatever arrives, and the
        // grid below is driven no further than that anyway.
        let up = over.up(Swift.min(Swift.max(-1_000, input), 1_000))
        var coupling = side.pointee.coupling, cathode = side.pointee.cathode
        let gain = gainNow, norm = normNow
        var z0: Float = 0, z1: Float = 0, z2: Float = 0, z3: Float = 0
        for step in 0..<4 {
            let sample = step == 0 ? up.0 : (step == 1 ? up.1 : (step == 2 ? up.2 : up.3))
            // The source's volts, held to what any circuit before it could deliver.
            let source = Swift.min(Swift.max(-1_000, Double(sample) * gain), 1_000)
            let atGrid = source - coupling
            let drive = atGrid - cathode
            let (points, f) = place(drive)
            let drop = Self.curve(points[0], points[2], points[4], points[6], f)
            let gridVolts = Self.curve(points[1], points[3], points[5], points[7], f)
            // What the valve passes with no sound at this instant: the difference is the sound's.
            let idle = plateDrop(drive - source)
            coupling += capStep * (atGrid + gridVolts)
            cathode += cathodeStep * (cathodeRatio * drop - cathode)
            // More grid, more current, a lower plate: the plate's swing turned back over.
            let out = Float((drop - idle) * norm)
            if step == 0 { z0 = out } else if step == 1 { z1 = out } else if step == 2 { z2 = out } else { z3 = out }
        }
        side.pointee.coupling = coupling
        side.pointee.cathode = cathode
        var wet = Double(over.down(z0, z1, z2, z3))
        let low = Self.rest(side.pointee.low + toneNow * (wet - side.pointee.low))
        side.pointee.low = low
        wet = Self.rest(low - side.pointee.blockerIn + blockerPole * side.pointee.blockerOut)
        side.pointee.blockerIn = low
        side.pointee.blockerOut = wet
        return wet
    }

    /// Processes `frames` samples in place.
    public func process(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int) {
        guard frames > 0 else { return }
        hasRun = true
        let line = dryLine, length = dryLength
        for index in 0..<frames {
            let inLeft = left[index], inRight = right[index]
            guard inLeft.isFinite, inRight.isFinite else {
                reset()
                left[index] = 0
                right[index] = 0
                continue
            }
            toneNow += glide * (toneTarget - toneNow)
            if inputNow != inputTarget || levelTrim != 0 {
                inputNow += glide * (inputTarget - inputNow)
                if Swift.abs(inputTarget - inputNow) < 1e-6 { inputNow = inputTarget }
                levelTrim -= glide * levelTrim
                if Swift.abs(levelTrim) < 1e-7 { levelTrim = 0 }
                gainNow = Self.gridVolts * Foundation.exp(inputNow * Self.neperPerDecibel)
                normNow = Foundation.exp(level(at: inputNow) + levelTrim)
            }
            mixNow += glide * (mixTarget - mixNow)
            // A mix turned to nothing arrives there, instead of falling for ever through numbers
            // too small to compute with quickly.
            if mixTarget == 0, mixNow < 1e-9 { mixNow = 0 }
            outNow += glide * (outTarget - outNow)
            let dryLeft = line[dryPosition], dryRight = line[length + dryPosition]
            line[dryPosition] = inLeft
            line[length + dryPosition] = inRight
            dryPosition = dryPosition + 1 == length ? 0 : dryPosition + 1
            let wetLeft = valve(inLeft, overLeft, sides)
            let wetRight = valve(inRight, overRight, sides + 1)
            let mix = mixNow, out = outNow
            let l = Float((Double(dryLeft) + mix * (wetLeft - Double(dryLeft))) * out)
            let r = Float((Double(dryRight) + mix * (wetRight - Double(dryRight))) * out)
            guard l.isFinite, r.isFinite else {
                reset()
                left[index] = 0
                right[index] = 0
                continue
            }
            left[index] = l
            right[index] = r
        }
    }
}

/// What one kind of valve does in its circuit, as curves over the grid's drive `e`: the volts the
/// source would put between grid and cathode if the grid drew no current. Per point two numbers,
/// side by side: the volts across the plate load, and the grid's current as volts across the grid
/// leak. A fine run of `fineCount` steps over ±`fineSpan` volts, where the curves bend, and a
/// coarse one of `coarseCount` steps over ±`coarseSpan`, each with one point more at either end
/// for the curve through four points.
///
/// Made once per process and never changed or freed: `TubeStage.init` takes the pointers, and the
/// render thread reads only those.
final class ValveCurves: @unchecked Sendable {
    static let triode = ValveCurves(pentode: false)
    static let pentode = ValveCurves(pentode: true)

    static var fineSpan: Double { 8 }
    static var fineCount: Int { 2_048 }
    static var coarseSpan: Double { 96 }
    static var coarseCount: Int { 512 }

    /// The supply and the plate resistor, the same around both valves.
    static var supply: Double { 300 }
    static var plateLoad: Double { 100_000 }
    /// The grid's network: source and series resistor, the conducting grid, the knee of its
    /// conduction in volts, and the grid leak.
    static var gridSeries: Double { 68_000 }
    static var gridOn: Double { 2_700 }
    static var gridKnee: Double { 0.1 }
    static var gridLeak: Double { 15_000 }

    let fine: UnsafeMutablePointer<Double>
    let coarse: UnsafeMutablePointer<Double>
    /// Cathode resistor over plate resistor at `bias` 0.
    let cathodeRatio: Double
    private let pentode: Bool

    private init(pentode: Bool) {
        self.pentode = pentode
        cathodeRatio = (pentode ? 1_300 : 1_500) / Self.plateLoad
        let finePoints = Self.fineCount + 3, coarsePoints = Self.coarseCount + 3
        fine = .allocate(capacity: 2 * finePoints)
        coarse = .allocate(capacity: 2 * coarsePoints)
        let fineStep = 2 * Self.fineSpan / Double(Self.fineCount)
        for index in 0..<finePoints {
            let (drop, grid) = point(-Self.fineSpan + Double(index - 1) * fineStep)
            fine[2 * index] = drop
            fine[2 * index + 1] = grid
        }
        let coarseStep = 2 * Self.coarseSpan / Double(Self.coarseCount)
        for index in 0..<coarsePoints {
            let (drop, grid) = point(-Self.coarseSpan + Double(index - 1) * coarseStep)
            coarse[2 * index] = drop
            coarse[2 * index + 1] = grid
        }
    }

    /// ln(1 + eˣ), without the overflow.
    private static func softplus(_ x: Double) -> Double { x > 30 ? x : Foundation.log1p(Foundation.exp(x)) }

    /// The grid's current in amperes at `volts` between grid and cathode: none far below zero,
    /// then through the conducting grid's resistance.
    static func gridCurrent(_ volts: Double) -> Double {
        gridKnee / gridOn * softplus(volts / gridKnee)
    }

    /// The plate current in amperes at `grid` volts (grid to cathode) and `plate` volts.
    func plateCurrent(grid: Double, plate: Double) -> Double {
        guard plate > 0 else { return 0 }
        if pentode {
            // Own values for a small pentode stage: a gain near 130, a knee near 20 V.
            let screen = 100.0, mu = 35.0, exponent = 1.35, kG1 = 3_400.0, kP = 300.0, kVB = 20.0
            let e1 = screen / kP * Self.softplus(kP * (1 / mu + grid / screen))
            return 2 * Foundation.pow(e1, exponent) / kG1 * Foundation.atan(plate / kVB)
        }
        // Own values for a small high-gain triode stage.
        let mu = 92.0, exponent = 1.38, kG1 = 1_150.0, kP = 560.0, kVB = 320.0
        let e1 = plate / kP * Self.softplus(kP * (1 / mu + grid / (kVB + plate * plate).squareRoot()))
        return 2 * Foundation.pow(e1, exponent) / kG1
    }

    /// The two numbers of the curves at the drive `e`.
    private func point(_ e: Double) -> (drop: Double, grid: Double) {
        // The grid: `u + R_series·I_g(u) = e`. The left side rises with `u` and is never below it,
        // so the root lies between `e − R_series·I_g(e)` and `e`.
        var low = e - Self.gridSeries * Self.gridCurrent(e), high = e
        for _ in 0..<48 {
            let middle = 0.5 * (low + high)
            if middle + Self.gridSeries * Self.gridCurrent(middle) < e { low = middle } else { high = middle }
        }
        let grid = 0.5 * (low + high)
        // The plate: where the valve's current meets the load line, `V_p + R_p·I_p(V_p) = supply`.
        var down = 0.0, up = Self.supply
        for _ in 0..<32 {
            let middle = 0.5 * (down + up)
            if middle + Self.plateLoad * plateCurrent(grid: grid, plate: middle) < Self.supply { down = middle } else { up = middle }
        }
        let plate = 0.5 * (down + up)
        return (Self.supply - plate, Self.gridLeak * Self.gridCurrent(grid))
    }
}
