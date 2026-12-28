import Foundation

/// An equaliser whose core waits for nothing: six bands and two cuts, every one a filter with no
/// look-ahead and no block, so a sample goes in and its equalised self comes out in the same
/// call. Own arithmetic from the published state-variable form (trapezoidal integration, in
/// the textbook shelf and bell recipes); it models no particular device.
///
/// **Every stage is a delta.** A stage never replaces the sound, it adds to it: `y = x + δ`, where
/// `δ` comes from the filter's own band and low outputs. A band at 0 dB has no delta, so a band
/// at 0 dB — and a cut that is off — returns what it was given bit for bit (both zeros and
/// subnormals included), and the filters' state keeps running behind it, so a band turned up
/// from 0 starts without a click.
///
/// **The bands** are a bell, a low shelf or a high shelf (`Shape`), each with its own frequency,
/// gain, Q and `Place`: on both sides, or only on the mid, or only on the side. A mid band adds
/// its delta to both sides alike and a side band to the two with opposite signs, so the other
/// half of the sound is not touched. Bands sit in series, each hearing the one before it.
///
/// **The cuts** are a high-pass and a low-pass of 12, 24 or 48 dB per octave, Butterworth
/// sections in series, ahead of the bands.
///
/// The arithmetic is `Double`. A sample that is not a number comes out as silence and empties the
/// equaliser. Coefficients are worked out when a band changes, never per sample; a host or a
/// kernel that wants a glide sets the band in small steps. Owned by the render thread: set bands
/// and call `process` from that thread. Nothing allocates after `init`.
public final class LiveEQ: @unchecked Sendable {
    public enum Shape: Int, CaseIterable, Sendable { case bell, lowShelf, highShelf }
    public enum Place: Int, CaseIterable, Sendable { case stereo, mid, side }
    public enum Slope: Int, CaseIterable, Sendable {
        case off, db12, db24, db48

        /// How many second-order sections the slope is made of: 0, 1, 2 or 4.
        var sections: Int { self == .off ? 0 : 1 << (rawValue - 1) }
    }

    public struct Band: Equatable, Sendable {
        public var shape: Shape
        /// Hz, 20 … 20 000 (held below 0.45 of the sample rate where the rate is low).
        public var frequency: Double
        /// dB, −18 … 18; 0 leaves the sound alone, bit for bit.
        public var gain: Double
        /// 0.1 … 10: the bell's sharpness, a shelf's steepness.
        public var q: Double
        public var place: Place
        /// Balance of the EQ delta in Stereo placement. Negative favours Mid, positive Side,
        /// zero leaves both at full strength. Does not pan or attenuate the dry signal.
        public var midSideFocus: Double

        public init(shape: Shape = .bell, frequency: Double = 1_000, gain: Double = 0, q: Double = 0.7071,
                    place: Place = .stereo, midSideFocus: Double = 0) {
            self.shape = shape
            self.frequency = frequency
            self.gain = gain
            self.q = q
            self.place = place
            self.midSideFocus = midSideFocus
        }

        /// Every value inside its range; a value that is not a number takes the default.
        public var clamped: Band {
            let base = Band()
            func clamp(_ value: Double, _ range: ClosedRange<Double>, _ fallback: Double) -> Double {
                value.isFinite ? Swift.min(Swift.max(value, range.lowerBound), range.upperBound) : fallback
            }
            return Band(shape: shape, frequency: clamp(frequency, 20...20_000, base.frequency),
                        gain: clamp(gain, -18...18, base.gain), q: clamp(q, 0.1...10, base.q), place: place,
                        midSideFocus: clamp(midSideFocus, -1...1, 0))
        }
    }

    public struct Cut: Equatable, Sendable {
        /// Hz, 20 … 20 000: where the sound is 3 dB down.
        public var frequency: Double
        public var slope: Slope

        public init(frequency: Double = 1_000, slope: Slope = .off) {
            self.frequency = frequency
            self.slope = slope
        }

        public var clamped: Cut {
            Cut(frequency: frequency.isFinite ? Swift.min(Swift.max(frequency, 20), 20_000) : Cut().frequency, slope: slope)
        }
    }

    public static let bandCount = 6
    public static let shapeNames = ["Bell", "Low Shelf", "High Shelf"]
    public static let placeNames = ["Stereo", "Mid", "Side"]
    public static let slopeNames = ["Off", "12 dB", "24 dB", "48 dB"]

    /// How far the output sits behind the input: never, at every rate and every setting.
    public static var latencySamples: Int { 0 }
    public var latencySamples: Int { Self.latencySamples }
    /// How long the equaliser still sounds after its input has ended: the ring of a sharp band at the
    /// bottom of the range. Measured at the hardest band (`LiveEQTests`: +18 dB, Q 10, 20 Hz rings 2.9 s to
    /// 60 dB down).
    public static var tailSeconds: Double { 4 }

    /// One section's work: the filter's two coefficients and the weights of the delta.
    private struct Stage {
        var a1 = 0.0, a2 = 0.0, a3 = 0.0
        var c0 = 0.0, c1 = 0.0, c2 = 0.0
    }

    public let sampleRate: Double
    public var lowCut = Cut(frequency: 80) {
        didSet {
            lowCut = lowCut.clamped
            if lowCut != oldValue { updateCut(0, lowCut) }
        }
    }
    public var highCut = Cut(frequency: 12_000) {
        didSet {
            highCut = highCut.clamped
            if highCut != oldValue { updateCut(1, highCut) }
        }
    }
    /// The output level in dB, −24 … 12; 0 leaves the sound alone.
    public var output = 0.0 {
        didSet {
            output = output.isFinite ? Swift.min(Swift.max(output, -24), 12) : 0
            scale = output == 0 ? 1 : pow(10, output / 20)
        }
    }

    private var scale = 1.0
    private let bands: UnsafeMutablePointer<Band>
    private let bandStages: UnsafeMutablePointer<Stage>
    /// Per band, four numbers: the two integrators of the left (or mid) and of the right (or side).
    private let bandStates: UnsafeMutablePointer<Double>
    private static var cutStagesPerCut: Int { 4 }
    private let cutStages: UnsafeMutablePointer<Stage>
    private let cutStates: UnsafeMutablePointer<Double>
    private let cutSections: UnsafeMutablePointer<Int>

    public init(sampleRate: Double) {
        let rate = sampleRate > 0 && sampleRate.isFinite ? sampleRate : 48_000
        self.sampleRate = rate
        bands = .allocate(capacity: Self.bandCount)
        bands.initialize(repeating: Band(), count: Self.bandCount)
        bandStages = .allocate(capacity: Self.bandCount)
        bandStages.initialize(repeating: Stage(), count: Self.bandCount)
        bandStates = .allocate(capacity: Self.bandCount * 4)
        bandStates.initialize(repeating: 0, count: Self.bandCount * 4)
        cutStages = .allocate(capacity: 2 * Self.cutStagesPerCut)
        cutStages.initialize(repeating: Stage(), count: 2 * Self.cutStagesPerCut)
        cutStates = .allocate(capacity: 2 * Self.cutStagesPerCut * 2 * 2)
        cutStates.initialize(repeating: 0, count: 2 * Self.cutStagesPerCut * 2 * 2)
        cutSections = .allocate(capacity: 2)
        cutSections.initialize(repeating: 0, count: 2)
        for index in 0..<Self.bandCount { bandStages[index] = Self.stage(for: bands[index], rate: rate) }
        updateCut(0, lowCut)
        updateCut(1, highCut)
    }

    deinit {
        bands.deallocate()
        bandStages.deallocate()
        bandStates.deallocate()
        cutStages.deallocate()
        cutStates.deallocate()
        cutSections.deallocate()
    }

    public func band(_ index: Int) -> Band { index >= 0 && index < Self.bandCount ? bands[index] : Band() }

    /// Sets band `index` (0 … 5); an index outside is ignored.
    public func setBand(_ index: Int, _ band: Band) {
        guard index >= 0, index < Self.bandCount else { return }
        let clean = band.clamped
        guard clean != bands[index] else { return }
        let previous = bands[index]
        bands[index] = clean
        if clean.shape != previous.shape || clean.frequency != previous.frequency ||
            clean.gain != previous.gain || clean.q != previous.q {
            bandStages[index] = Self.stage(for: clean, rate: sampleRate)
        }
    }

    /// Empties every filter.
    public func reset() {
        bandStates.update(repeating: 0, count: Self.bandCount * 4)
        cutStates.update(repeating: 0, count: 2 * Self.cutStagesPerCut * 2 * 2)
    }

    // MARK: - Coefficients

    private static func stage(for band: Band, rate: Double) -> Stage {
        let frequency = Swift.min(band.frequency, 0.45 * rate)
        let g0 = tan(Double.pi * frequency / rate)
        let amp = band.gain == 0 ? 1 : pow(10, band.gain / 40)
        let g: Double, k: Double
        var stage = Stage()
        switch band.shape {
        case .bell:
            g = g0
            k = 1 / (band.q * amp)
            stage.c1 = k * (amp * amp - 1)
        case .lowShelf:
            g = g0 / amp.squareRoot()
            k = 1 / band.q
            stage.c1 = k * (amp - 1)
            stage.c2 = amp * amp - 1
        case .highShelf:
            g = g0 * amp.squareRoot()
            k = 1 / band.q
            stage.c0 = amp * amp - 1
            stage.c1 = k * (1 - amp) * amp
            stage.c2 = 1 - amp * amp
        }
        stage.a1 = 1 / (1 + g * (g + k))
        stage.a2 = g * stage.a1
        stage.a3 = g * stage.a2
        return stage
    }

    /// The Butterworth sections of cut `index`: for an order of `2 × sections`, section `j` has
    /// Q = 1 / (2 cos((2j − 1)π / (2 × order))).
    private func updateCut(_ index: Int, _ cut: Cut) {
        let sections = cut.slope.sections
        cutSections[index] = sections
        let g = tan(Double.pi * Swift.min(cut.frequency, 0.45 * sampleRate) / sampleRate)
        let order = Double(2 * sections)
        for section in 0..<Self.cutStagesPerCut {
            var stage = Stage()
            if section < sections {
                let q = 1 / (2 * cos(Double(2 * section + 1) * Double.pi / (2 * order)))
                let k = 1 / q
                if index == 0 {
                    stage.c1 = -k
                    stage.c2 = -1
                } else {
                    stage.c0 = -1
                    stage.c2 = 1
                }
                stage.a1 = 1 / (1 + g * (g + k))
                stage.a2 = g * stage.a1
                stage.a3 = g * stage.a2
            }
            cutStages[index * Self.cutStagesPerCut + section] = stage
        }
    }

    // MARK: - Render

    /// One sample through one stage: the delta, with the stage's two integrators at `state`.
    @inline(__always)
    private static func delta(_ stage: UnsafeMutablePointer<Stage>, _ state: UnsafeMutablePointer<Double>, _ x: Double) -> Double {
        let s = stage.pointee
        let ic1 = state[0], ic2 = state[1]
        let v3 = x - ic2
        let v1 = s.a1 * ic1 + s.a2 * v3
        let v2 = ic2 + s.a2 * ic1 + s.a3 * v3
        state[0] = 2 * v1 - ic1
        state[1] = 2 * v2 - ic2
        return s.c0 * x + s.c1 * v1 + s.c2 * v2
    }

    /// Processes `frames` samples in place.
    public func process(left l: UnsafeMutablePointer<Float>, right r: UnsafeMutablePointer<Float>, frames: Int) {
        guard frames > 0 else { return }
        for frame in 0..<frames {
            var xl = Double(l[frame]), xr = Double(r[frame])
            guard xl.isFinite, xr.isFinite else {
                reset()
                l[frame] = 0
                r[frame] = 0
                continue
            }
            for cut in 0..<2 {
                for section in 0..<cutSections[cut] {
                    let at = cut * Self.cutStagesPerCut + section
                    let stage = cutStages + at
                    xl += Self.delta(stage, cutStates + at * 4, xl)
                    xr += Self.delta(stage, cutStates + at * 4 + 2, xr)
                }
            }
            for index in 0..<Self.bandCount {
                let stage = bandStages + index
                let state = bandStates + index * 4
                let live = bands[index].gain != 0
                switch bands[index].place {
                case .stereo:
                    let dl = Self.delta(stage, state, xl)
                    let dr = Self.delta(stage, state + 2, xr)
                    if live {
                        let focus = bands[index].midSideFocus
                        // Reweight only the linear correction, not the dry signal; both
                        // existing L/R filter histories keep running through automation.
                        if focus == 0 {
                            if dl != 0 { xl += dl }
                            if dr != 0 { xr += dr }
                        } else {
                            let mid = (dl + dr) * 0.5 * (1 - Swift.max(focus, 0))
                            let side = (dl - dr) * 0.5 * (1 + Swift.min(focus, 0))
                            let left = mid + side, right = mid - side
                            if left != 0 { xl += left }
                            if right != 0 { xr += right }
                        }
                    }
                case .mid:
                    let d = Self.delta(stage, state, (xl + xr) * 0.5)
                    if live, d != 0 {
                        xl += d
                        xr += d
                    }
                case .side:
                    let d = Self.delta(stage, state + 2, (xl - xr) * 0.5)
                    if live, d != 0 {
                        xl += d
                        xr -= d
                    }
                }
            }
            if scale != 1 {
                xl *= scale
                xr *= scale
            }
            let outLeft = Float(xl), outRight = Float(xr)
            guard outLeft.isFinite, outRight.isFinite else {
                reset()
                l[frame] = 0
                r[frame] = 0
                continue
            }
            l[frame] = outLeft
            r[frame] = outRight
        }
    }
}
