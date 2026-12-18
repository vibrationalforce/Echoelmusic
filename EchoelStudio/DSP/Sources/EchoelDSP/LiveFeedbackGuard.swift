import Foundation

/// One optional cut on a live microphone. A sustained note and a feedback loop can sound
/// identical to one microphone. Require a *growing*, dominant, stationary tone before cutting.
/// This can still miss a howl or catch a musical crescendo. Keep a physical mute in reach.
///
/// No lookahead, FFT bursts or storage proportional to the block size. Analyze the dry input
/// even while cutting. The filter belongs to the render thread, never the input callback.
public struct LiveFeedbackGuard: Sendable {
    private let rate: Double
    private let window: Int
    private let attackStep: Float
    private let releaseStep: Float
    private var filter = Biquad()
    private var wet: Float = 0
    private var hold = 0
    public private(set) var frequency: Double = 0

    // A positive-going crossing spanning several periods estimates a candidate cheaply.
    // In the following window a quadrature projection tests how much energy it explains.
    private var count = 0
    private var previous = 0.0
    private var crossedLow = false
    private var threshold = 0.001
    private var first = 0.0, last = 0.0
    private var crossings = 0
    private var energy = 0.0, before = 0.0
    private var candidate = 0.0
    private var rises = 0
    private var real = 0.0, imaginary = 0.0
    private var cosine = 1.0, sine = 0.0
    private var stepCosine = 1.0, stepSine = 0.0

    public init(sampleRate: Double) {
        let hz = (8_000...192_000).contains(sampleRate) ? sampleRate : 0
        rate = hz
        window = Int((hz * 0.020).rounded())
        attackStep = 1 / Float(Swift.max(1, hz * 0.005))
        releaseStep = 1 / Float(Swift.max(1, hz * 0.150))
    }

    /// Hard reset for a disconnected or reassigned input. Never carries delay state to
    /// another microphone.
    public mutating func reset() { self = LiveFeedbackGuard(sampleRate: rate) }

    /// A manual bypass can run down the old cut over 5 ms while this input remains connected.
    public mutating func bypass(_ input: Float) -> Float {
        let dry = input.isFinite ? input : 0
        guard wet > 0 else { return dry }
        wet = Swift.max(0, wet - attackStep)
        if wet == 0 { reset(); return dry }
        let blended = (1 - wet) * dry + wet * filter.process(dry)
        return blended.isFinite ? blended : 0
    }

    public mutating func process(_ input: Float) -> Float {
        let dry = input.isFinite ? input : 0
        guard window > 0 else { return dry }
        let x = Double(dry)
        if x < -threshold { crossedLow = true }
        if crossedLow, previous < 0, x >= 0 {
            let time = Double(count) - x / (x - previous)
            if crossings == 0 { first = time }
            last = time
            crossings += 1
            crossedLow = false
        }
        previous = x
        energy += x * x
        real += cosine * x
        imaginary += sine * x
        let rotated = cosine * stepCosine - sine * stepSine
        sine = sine * stepCosine + cosine * stepSine
        cosine = rotated
        count += 1
        if count == window { decide() }

        guard frequency > 0 else { return dry }
        if hold > 0 {
            wet = Swift.min(1, wet + attackStep)
        } else {
            wet = Swift.max(0, wet - releaseStep)
            if wet == 0 { reset(); return dry }
        }
        let blended = (1 - wet) * dry + wet * filter.process(dry)
        return blended.isFinite ? blended : 0
    }

    private mutating func decide() {
        let size = Double(window)
        let power = energy / size
        let projected = 2 * (real * real + imaginary * imaginary) / (size * size)
        let measured = crossings >= 4 && last > first ? rate * Double(crossings - 1) / (last - first) : 0
        let audible = power >= 0.000064
        let inBand = audible && measured >= 250 && measured <= Swift.min(8_000, rate * 0.4)
        if frequency > 0 {
            // Hold for two seconds after the tone disappears. Do not stack cuts or change
            // coefficients in flight. A continuing tone renews the hold.
            hold = projected > Swift.max(0.000016, 0.30 * power) ? 100 : Swift.max(0, hold - 1)
        } else {
            let stationary = candidate > 0 && abs(measured - candidate) <= Swift.max(1, candidate * 0.003)
            let growing = energy > 1.30 * before && energy < 16 * before
            rises = inBand && stationary && growing && projected > 0.8 * power ? rises + 1 : 0
            if rises >= 2 {
                frequency = (candidate + measured) * 0.5
                filter = Biquad.make(.bell, hz: frequency, gain: -9, q: 24, sampleRate: rate)
                hold = 100
            }
            candidate = inBand ? measured : 0
        }

        let angle = 2 * Double.pi * (frequency > 0 ? frequency : candidate) / rate
        stepCosine = cos(angle)
        stepSine = sin(angle)
        threshold = Swift.max(0.001, 0.35 * power.squareRoot())
        before = energy
        energy = 0
        count = 0
        crossings = 0
        real = 0
        imaginary = 0
        cosine = 1
        sine = 0
    }
}
