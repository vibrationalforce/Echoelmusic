import Foundation

/// A short pulse charges a leaky control capacitor. It opens the filter independently of
/// the main ADSR, including on legato notes. Repeated accents build toward a fixed ceiling.
/// Two time constants in seconds keep the gesture independent of tempo and buffer size.
struct AcidSweep: Sendable {
    private let rise: Float
    private let fall: Float
    private var drive: Float = 0
    private var charge: Float = 0

    init(sampleRate: Float) {
        let rate = sampleRate.isFinite && sampleRate > 0 ? sampleRate : 48_000
        rise = 1 - expf(-1 / (0.004 * rate))
        fall = expf(-1 / (0.072 * rate))
    }

    mutating func strike(depth: Float) {
        guard depth.isFinite && depth > 0 else { return }
        drive += (1 - drive) * min(depth, 1)
    }

    @inline(__always)
    mutating func next() -> Float {
        charge += rise * (drive - charge)
        drive *= fall
        if drive < 1e-12 && charge < 1e-12 { reset() }
        return charge
    }

    mutating func reset() {
        drive = 0
        charge = 0
    }
}
