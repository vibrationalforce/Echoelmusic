import Foundation

/// Original one-shots for the sampler. Bake off the audio thread, then concatenate the
/// eight takes in key order. All synthesis state belongs to this call. The sampler still
/// applies the played velocity and pad tuning to the resulting slices.
public enum WorldPercussion {
    public static let sampleRate = 48_000

    /// A modal component in Hz, relative amplitude and seconds to decay to 1/e.
    private typealias Mode = (hz: Double, level: Double, decay: Double)

    private struct Strike {
        let milliseconds: Int
        let peak: Float
        let bend: Double
        let contact: HitSound
        let modes: [Mode]
    }

    /// MIDI keys 60...67 are high, mid, slap, tek, dum, shaker, bell and frame.
    /// Bake strength changes how the upper modes and the contact noise are excited.
    /// Tone is an independent spectral tilt from warm (−1) to bright (+1), neutral at 0.
    /// Values outside the range are clamped and a non-finite value gives the neutral sound.
    /// Velocity zero means note-off. An unmapped key has no sample.
    /// Allocates a complete PCM take on the offline worker. Never call from an audio callback.
    public static func bakeSample(note: Int, velocity: Int = 110, tone: Double = 0) -> [Float] {
        guard velocity > 0, let model = strike(note) else { return [] }
        let force = Double(Swift.min(127, velocity)) / 127
        let count = model.milliseconds * (sampleRate / 1_000)
        var samples = [Float](repeating: 0, count: count)

        // The finger, mallet or beads. The filter opens as the stroke gets harder.
        var noise = HitVoice(sampleRate: Float(sampleRate))
        var contact = model.contact
        contact.band *= Float(0.58 + 0.42 * force)
        contact.air *= Float(force)
        contact.level *= Float(0.32 + 0.68 * force)
        noise.trigger(contact, velocity: 127)
        samples.withUnsafeMutableBufferPointer { noise.render(into: $0) }

        for (index, mode) in model.modes.enumerated() {
            let colour = index == 0 ? 1 : 0.28 + 0.72 * force
            add(mode, colour: colour, bend: model.bend * force, to: &samples)
        }

        // A 1.6 kHz low shelf and its complementary residual sum to the original at
        // centre. Tilt the residual by up to 12 dB while leaving modal tuning intact.
        if tone.isFinite, tone != 0 {
            let tilt = Float(exp2(2 * Swift.min(1, Swift.max(-1, tone))))
            let amount = 1 - expf(-2 * Float.pi * 1_600 / Float(sampleRate))
            var low: Float = 0
            for frame in samples.indices {
                low += amount * (samples[frame] - low)
                samples[frame] = low + tilt * (samples[frame] - low)
            }
        }

        // Ease to zero on both boundaries before joining slices. The gain is fixed for
        // the entire take, preserving the natural decay and headroom for overlapping hits.
        var maximum: Float = 0
        for frame in samples.indices {
            let edge = Swift.min(Float(frame) / 18, Float(count - frame - 1) / 960)
            let x = Swift.min(edge, 1)
            samples[frame] *= x * x * (3 - 2 * x)
            maximum = Swift.max(maximum, Swift.abs(samples[frame]))
        }
        guard maximum > 0 else { return [] }
        let scale = model.peak * Float(force) / maximum
        for frame in samples.indices { samples[frame] *= scale }
        return samples
    }

    /// The skin starts under extra tension and relaxes in the first few milliseconds.
    /// The bell's modes are rigid (zero bend). Integrating the instantaneous frequency
    /// keeps every partial phase continuous through that change of tension.
    private static func add(_ mode: Mode, colour: Double, bend: Double, to samples: inout [Float]) {
        let rate = Double(sampleRate)
        let step = (2 * Double.pi * mode.hz) / rate
        let decay = exp(-1 / (mode.decay * rate))
        let relax = exp(-1 / (0.008 * rate))
        var extra = step * bend
        var gain = mode.level * colour
        var phase = 0.0
        for frame in samples.indices {
            samples[frame] += Float(gain * sin(phase))
            phase += step + extra
            extra *= relax
            gain *= decay
            if gain < 1e-7 { break }
        }
    }

    private static func strike(_ note: Int) -> Strike? {
        func tap(_ band: Float, _ level: Float, _ snap: Float, air: Float = 0.18) -> HitSound {
            HitSound(bursts: 1, gap: 0.01, attack: 0.0004, snap: snap,
                     tail: snap * 2.8, tailLevel: 0.16, dark: 0.6,
                     band: band, focus: 0.47, air: air, airTime: 0.004, level: level)
        }

        switch note {
        case 60: // High open stroke
            return Strike(milliseconds: 350, peak: 0.58, bend: 0.07, contact: tap(3_200, 0.37, 0.006),
                          modes: [(382, 0.88, 0.047), (613, 0.49, 0.035), (811, 0.27, 0.029),
                                  (885, 0.16, 0.023), (1_345, 0.22, 0.009)])
        case 61: // Mid open stroke
            return Strike(milliseconds: 475, peak: 0.63, bend: 0.11, contact: tap(1_850, 0.36, 0.009),
                          modes: [(244, 0.95, 0.068), (386, 0.50, 0.045), (529, 0.22, 0.032),
                                  (565, 0.18, 0.027), (922, 0.15, 0.016)])
        case 62: // Slap, immediately damped by the hand
            return Strike(milliseconds: 175, peak: 0.59, bend: 0.18, contact: tap(2_900, 0.95, 0.013, air: 0.81),
                          modes: [(267, 0.31, 0.014), (587, 0.45, 0.016), (959, 0.22, 0.011),
                                  (1_714, 0.27, 0.009), (2_332, 0.25, 0.006)])
        case 63: // Tek, rim resonance over a light touch on the head
            return Strike(milliseconds: 310, peak: 0.61, bend: 0.04, contact: tap(4_600, 0.69, 0.006, air: 0.62),
                          modes: [(541, 0.71, 0.043), (847, 0.39, 0.032), (1_248, 0.31, 0.028),
                                  (1_515, 0.19, 0.020), (2_027, 0.28, 0.013), (3_007, 0.22, 0.007)])
        case 64: // Dum, cup resonance under the centre stroke
            return Strike(milliseconds: 650, peak: 0.76, bend: 0.20, contact: tap(1_230, 0.32, 0.010),
                          modes: [(142, 1, 0.088), (217, 0.35, 0.052), (309, 0.25, 0.031),
                                  (466, 0.19, 0.028), (731, 0.16, 0.011), (1_150, 0.12, 0.006)])
        case 65: // Beads hitting in a short train
            let beads = HitSound(bursts: 3, gap: 0.008, attack: 0.003, snap: 0.022,
                                 tail: 0.036, tailLevel: 0.25, dark: 0.2,
                                 band: 7_850, focus: 0.27, air: 0.84, airTime: 0.019)
            return Strike(milliseconds: 260, peak: 0.48, bend: 0, contact: beads, modes: [])
        case 66: // Metal, with a split mode producing a beating tail
            return Strike(milliseconds: 930, peak: 0.52, bend: 0, contact: tap(4_088, 0.41, 0.004),
                          modes: [(728, 0.72, 0.145), (733, 0.24, 0.127), (1_109, 0.59, 0.088),
                                  (1_968, 0.33, 0.061), (2_742, 0.24, 0.032), (4_361, 0.14, 0.017)])
        case 67: // Large frame, broad low modes and a looser skin
            return Strike(milliseconds: 810, peak: 0.70, bend: 0.15, contact: tap(956, 0.44, 0.013),
                          modes: [(93, 0.84, 0.117), (149, 0.64, 0.098), (201, 0.35, 0.071),
                                  (215, 0.27, 0.061), (254, 0.17, 0.047), (340, 0.11, 0.038)])
        default:
            return nil
        }
    }
}
