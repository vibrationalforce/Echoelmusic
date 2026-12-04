import Foundation

/// A passive equaliser with a valve behind it: four broad bands that only ever bend the sound
/// gently, and the stage that makes up for what a passive network loses. Own arithmetic from the
/// textbook shelf and bell sections and the valve equations of `TubeStage`; it models no
/// particular device.
///
/// **The low end** has a boost and an attenuation at once, the way such a network does: the boost
/// is a shelf at `lowFrequency`, the attenuation a shelf two and a half times higher. Turned up
/// together they do not cancel: the boost stays below, and a dip opens above it that clears the
/// low mids.
///
/// **The top** has a bell to boost (`highFrequency`, `highQ` from broad to sharp) and a shelf to
/// attenuate (`highCutFrequency`), each with its own frequency.
///
/// **The valve** is a triode stage (`TubeStage`) after the network: `drive` sets how hard the
/// equalised sound hits its grid, `valve` how much of that stage is heard. It runs at four times
/// the sample rate, which costs `latencySamples`; the equalised sound without the valve waits as
/// long, so `valve` blends the two in step and the latency never changes.
///
/// A band at 0 dB returns what it was given bit for bit. A sample that is not a number comes out
/// as silence and empties the equaliser. Owned by the render thread: set `settings` and call
/// `process` from that thread. Nothing allocates after `init`.
public final class TubeEQ: @unchecked Sendable {
    public struct Settings: Equatable, Codable, Sendable {
        /// The corner of the low boost in Hz, 20 … 120; the attenuation sits 2.5 times higher.
        public var lowFrequency: Double
        /// dB, 0 … 12.
        public var lowBoost: Double
        /// dB, 0 … 12.
        public var lowAttenuation: Double
        /// The centre of the high boost in Hz, 3 000 … 16 000.
        public var highFrequency: Double
        /// dB, 0 … 12.
        public var highBoost: Double
        /// How sharp the high boost is, 0.35 (broad) … 2.
        public var highQ: Double
        /// The corner of the high attenuation in Hz, 5 000 … 20 000.
        public var highCutFrequency: Double
        /// dB, 0 … 12.
        public var highAttenuation: Double
        /// How hard the sound drives the valve, in dB (−12 … 24).
        public var drive: Double
        /// How much of the valve is heard: 0 none … 1 all of it.
        public var valve: Double
        /// The output level in dB (−24 … 12).
        public var output: Double

        public init(lowFrequency: Double = 60, lowBoost: Double = 0, lowAttenuation: Double = 0,
                    highFrequency: Double = 10_000, highBoost: Double = 0, highQ: Double = 0.7,
                    highCutFrequency: Double = 12_000, highAttenuation: Double = 0, drive: Double = 0,
                    valve: Double = 1, output: Double = 0) {
            self.lowFrequency = lowFrequency
            self.lowBoost = lowBoost
            self.lowAttenuation = lowAttenuation
            self.highFrequency = highFrequency
            self.highBoost = highBoost
            self.highQ = highQ
            self.highCutFrequency = highCutFrequency
            self.highAttenuation = highAttenuation
            self.drive = drive
            self.valve = valve
            self.output = output
        }

        /// Every value inside its range; non-finite values take the default.
        public var clamped: Settings {
            let base = Settings()
            func clamp(_ value: Double, _ range: ClosedRange<Double>, _ fallback: Double) -> Double {
                value.isFinite ? Swift.min(Swift.max(value, range.lowerBound), range.upperBound) : fallback
            }
            return Settings(lowFrequency: clamp(lowFrequency, 20...120, base.lowFrequency),
                            lowBoost: clamp(lowBoost, 0...12, base.lowBoost),
                            lowAttenuation: clamp(lowAttenuation, 0...12, base.lowAttenuation),
                            highFrequency: clamp(highFrequency, 3_000...16_000, base.highFrequency),
                            highBoost: clamp(highBoost, 0...12, base.highBoost), highQ: clamp(highQ, 0.35...2, base.highQ),
                            highCutFrequency: clamp(highCutFrequency, 5_000...20_000, base.highCutFrequency),
                            highAttenuation: clamp(highAttenuation, 0...12, base.highAttenuation),
                            drive: clamp(drive, -12...24, base.drive), valve: clamp(valve, 0...1, base.valve),
                            output: clamp(output, -24...12, base.output))
        }
    }

    /// How far the output sits behind the input, in samples, at every rate and every setting.
    /// Computed: the render thread may read it.
    public static var latencySamples: Int { TubeStage.latencySamples }
    public var latencySamples: Int { Self.latencySamples }
    /// How long the equaliser still sounds after its input has ended, beyond the latency: the low
    /// bands ringing down and the valve's blocker giving back the offset of a driven sound.
    /// Measured at the hardest settings (`TubeEQTests`). Computed, like the latency.
    public static var tailSeconds: Double { 0.3 }
    /// How much higher than the boost's corner the low attenuation's sits.
    static var lowAttenuationRatio: Double { 2.5 }
    private static var bands: Int { 4 }

    public var settings: Settings {
        didSet {
            settings = settings.clamped
            if settings != oldValue { update() }
        }
    }

    public let sampleRate: Double
    private let stage: TubeStage
    /// The four bands' coefficients, and their state per side (left's four, then right's).
    private let coefficients: UnsafeMutablePointer<Deepmaster.Coefficients>
    private let sections: UnsafeMutablePointer<Deepmaster.Section>

    public init(sampleRate: Double, settings: Settings = Settings()) {
        let rate = sampleRate > 0 && sampleRate.isFinite ? sampleRate : 48_000
        self.sampleRate = rate
        stage = TubeStage(sampleRate: rate)
        coefficients = .allocate(capacity: Self.bands)
        coefficients.initialize(repeating: Deepmaster.Coefficients(), count: Self.bands)
        sections = .allocate(capacity: 2 * Self.bands)
        sections.initialize(repeating: Deepmaster.Section(), count: 2 * Self.bands)
        self.settings = settings.clamped
        update()
    }

    deinit {
        coefficients.deinitialize(count: Self.bands)
        coefficients.deallocate()
        sections.deinitialize(count: 2 * Self.bands)
        sections.deallocate()
    }

    /// Empties the bands and the valve.
    public func reset() {
        for index in 0..<(2 * Self.bands) { sections[index] = Deepmaster.Section() }
        stage.reset()
    }

    private func update() {
        let s = settings, rate = sampleRate
        coefficients[0] = Deepmaster.filter(.lowShelf, rate, s.lowFrequency, 0.7071, s.lowBoost)
        coefficients[1] = Deepmaster.filter(.lowShelf, rate, s.lowFrequency * Self.lowAttenuationRatio, 0.7071,
                                            -s.lowAttenuation)
        coefficients[2] = Deepmaster.filter(.bell, rate, s.highFrequency, s.highQ, s.highBoost)
        coefficients[3] = Deepmaster.filter(.highShelf, rate, s.highCutFrequency, 0.7071, -s.highAttenuation)
        let valve = TubeStage.Settings(type: 0, input: s.drive, bias: 0, tone: 20_000, mix: s.valve, output: s.output)
        if valve != stage.settings { stage.settings = valve }
    }

    /// One sample of one side through the four bands.
    @inline(__always)
    private func bands(_ input: Double, _ side: UnsafeMutablePointer<Deepmaster.Section>) -> Double {
        var x = input
        for band in 0..<4 { x = side[band].tick(x, coefficients[band]) }
        return x
    }

    /// Processes `frames` samples in place.
    public func process(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int) {
        guard frames > 0 else { return }
        let rightSide = sections + Self.bands
        var start = 0
        for index in 0..<frames {
            let inLeft = left[index], inRight = right[index]
            guard inLeft.isFinite, inRight.isFinite else {
                // What came before the bad sample goes through the valve first: emptied before
                // that, the valve would lose the sound it still holds from the last block.
                if index > start { stage.process(left: left + start, right: right + start, frames: index - start) }
                reset()
                left[index] = 0
                right[index] = 0
                start = index + 1
                continue
            }
            // Held to a thousand times full scale, as the valve holds it: 12 dB of boost on top
            // still fits a Float.
            let l = Float(bands(Double(Swift.min(Swift.max(-1_000, inLeft), 1_000)), sections))
            let r = Float(bands(Double(Swift.min(Swift.max(-1_000, inRight), 1_000)), rightSide))
            left[index] = l
            right[index] = r
        }
        // A band that has rung down to nothing holds nothing: values that small only cost time.
        for index in 0..<(2 * Self.bands) {
            if Swift.abs(sections[index].z1) < 1e-30 { sections[index].z1 = 0 }
            if Swift.abs(sections[index].z2) < 1e-30 { sections[index].z2 = 0 }
        }
        if frames > start { stage.process(left: left + start, right: right + start, frames: frames - start) }
    }
}
