import Foundation

/// The level of a sound as a value from 0 to 1, to move other values with: the sound passes
/// through unchanged, and `level` follows it — rising over `attack`, falling over `release`, in
/// decibels between `floor` and full scale, after `gain`. A kick through it gives a value that
/// jumps up on each hit; routed with a negative depth to a pad's volume, the pad ducks under the
/// kick.
///
/// The detector reads the louder side's absolute value, smoothed by two one-pole followers, one
/// for the rise and one for the fall. A bad sample is read as silence and passes through as it
/// came: the follower changes no sound. Owned by the render thread: set `settings` and call
/// `process` from that thread; `level` is written there and read by the engine on the same
/// thread. Nothing allocates.
public final class EnvelopeFollower: @unchecked Sendable {
    public struct Settings: Equatable, Codable, Sendable {
        /// The rise's time constant in seconds, 0.0001 … 0.5.
        public var attack: Double
        /// The fall's time constant in seconds, 0.005 … 3.
        public var release: Double
        /// Added to the sound's level before it is read, −24 … 24 dB.
        public var gain: Double
        /// The level read as 0, −90 … −6 dBFS; full scale reads as 1.
        public var floor: Double

        public init(attack: Double = 0.005, release: Double = 0.15, gain: Double = 0, floor: Double = -48) {
            self.attack = attack
            self.release = release
            self.gain = gain
            self.floor = floor
        }

        /// Every value inside its range; non-finite values take the default.
        public var clamped: Settings {
            let base = Settings()
            func clamp(_ value: Double, _ range: ClosedRange<Double>, _ fallback: Double) -> Double {
                value.isFinite ? Swift.min(Swift.max(value, range.lowerBound), range.upperBound) : fallback
            }
            return Settings(attack: clamp(attack, 0.0001...0.5, base.attack),
                            release: clamp(release, 0.005...3, base.release), gain: clamp(gain, -24...24, base.gain),
                            floor: clamp(floor, -90...(-6), base.floor))
        }
    }

    public var settings: Settings {
        didSet {
            settings = settings.clamped
            coefficients()
        }
    }

    public let sampleRate: Double
    /// The followed level, 0 … 1, after the last sample processed.
    public private(set) var level: Double = 0
    /// The smoothed amplitude, linear.
    private var envelope: Double = 0
    private var rise: Double = 0
    private var fall: Double = 0

    public init(sampleRate: Double, settings: Settings = Settings()) {
        self.sampleRate = sampleRate > 0 && sampleRate.isFinite ? sampleRate : 48_000
        self.settings = settings.clamped
        coefficients()
    }

    private func coefficients() {
        rise = 1 - Foundation.exp(-1 / (settings.attack * sampleRate))
        fall = 1 - Foundation.exp(-1 / (settings.release * sampleRate))
    }

    /// Silence again: the level at 0.
    public func reset() {
        envelope = 0
        level = 0
    }

    /// The level `amplitude` (linear) reads as, 0 … 1, at the settings now.
    public func reading(amplitude: Double) -> Double {
        guard amplitude.isFinite, amplitude > 0 else { return 0 }
        let decibels = 20 * Foundation.log10(amplitude) + settings.gain
        let floor = settings.floor
        return Swift.min(1, Swift.max(0, (decibels - floor) / -floor))
    }

    /// Follows `frames` samples; the sound is left as it is.
    public func process(left: UnsafePointer<Float>, right: UnsafePointer<Float>, frames: Int) {
        var e = envelope
        for i in 0..<frames {
            let a = left[i], b = right[i]
            let x = Double(Swift.max(a.isFinite ? Swift.abs(a) : 0, b.isFinite ? Swift.abs(b) : 0))
            e += (x - e) * (x > e ? rise : fall)
        }
        // Below the smallest normal float the follower is silent: no denormals carried on.
        envelope = e < 1e-30 ? 0 : e
        level = reading(amplitude: envelope)
    }
}
