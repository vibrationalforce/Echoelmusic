import Foundation

/// One value per local preview. The input is a monotonic draw timestamp in seconds.
/// This can soften rendered content. It cannot measure a panel's light output or control PWM.
public struct DisplayFlickerCompensation: Sendable {
    public static let storageKey = "field.lowFlicker"
    public static let maximumStep = 1.0 / 30
    public static let lowPeak = 0.08
    static let shoulder = 1 / lowPeak - 1
    static let automaticLimit = 0.65
    static let quietSeconds = 1.0
    static let releaseRate = 0.15

    /// A positive system preference always wins without changing the saved choice.
    public static func lowFlicker(requested: Bool, system: Bool) -> Bool { requested || system }

    public struct Frame: Sendable, Equatable {
        /// For the generated picture only. Never advance media, flash detection or audio by this.
        public let motionSeconds: Double
        /// Blend with a lower-contrast rendering in linear light. Zero preserves the original.
        public let strength: Double

        /// The plain video card uses a black-backed layer. Keep its existing decision as a
        /// ceiling, even while the local preference is being released.
        public func opacity(approvedGain: Double) -> Double {
            min(VideoFlashLimit.displayGain(approvedGain), 1 - strength * (1 - lowPeak))
        }

        /// Reference for FieldShader's final pixel, after blending and touch light. Compress
        /// highlights smoothly. Move strong reds towards equal-luminance grey, and neutralise
        /// values near black where rounding could otherwise leave a single red code.
        public func colour(_ input: ToneLight.RGB) -> ToneLight.RGB {
            guard strength > 0 else { return input }
            let peak = input.peak
            let red = input.red / max(1e-8, input.red + input.green + input.blue)
            let neutral = max(min(1, max(0, (0.008 - peak) / 0.005)),
                              0.70 * min(1, max(0, (red - 0.50) * 5)))
            let gain = 1 / (1 + shoulder * peak)
            let grey = input.luminance
            func channel(_ c: Double) -> Double {
                let compressed = (c + (grey - c) * neutral) * gain
                return c + (compressed - c) * strength
            }
            return .init(red: channel(input.red), green: channel(input.green), blue: channel(input.blue))
        }
    }

    private var previous: Double?
    private var period: Double?
    private var hold = 0.0
    private var strength = 0.0

    public init() {}

    /// Learn the callback interval locally, including stable 30 Hz previews. A missed draw
    /// spends at most 1.25 normal intervals. Repeated irregular or very slow draws ease the
    /// contrast down. Only uninterrupted good draws can release it. Never replay skipped time.
    public mutating func advance(at now: Double, lowFlicker: Bool) -> Frame {
        if lowFlicker {
            strength = 1
            hold = Self.quietSeconds
        }
        let held = Frame(motionSeconds: 0, strength: strength)
        guard now.isFinite else { return held }
        guard let last = previous else {
            previous = now
            return held
        }
        guard now > last else { return held }
        previous = now
        let elapsed = now - last
        let sample = min(1.0 / 24, max(1.0 / 120, elapsed))
        let expected = period ?? sample
        let step = min(elapsed, Self.maximumStep, expected * 1.25)
        let unstable = elapsed > 1.0 / 22 || abs(elapsed - expected) > 0.35 * expected
        // A suspension must not teach the filter a new refresh rate.
        if elapsed <= 0.1 { period = expected + (sample - expected) * 0.125 }

        if unstable {
            hold = Self.quietSeconds
            if strength < Self.automaticLimit {
                strength = min(Self.automaticLimit, strength + FlashLimit.maximumRate * step)
            }
        } else if !lowFlicker {
            let release = max(0, step - hold)
            hold = max(0, hold - step)
            strength = max(0, strength - Self.releaseRate * release)
        }
        return Frame(motionSeconds: step * (1 - 0.5 * strength), strength: strength)
    }
}
