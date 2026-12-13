import Foundation

/// A six-register approximation. Pitch selects the closest open string at or below it.
/// No tablature, string assignment or inferred performance. The bounds and bridge loss
/// are sound design choices. See docs/ACOUSTIC_MORPH.md for the source of B and eta.
struct AcousticDetail {
    let b: Float
    let floor: Float
    let bend: Float
    let air: Float

    init(pitch: UInt8, steel: Bool) {
        let v: (Float, Float, Float, Float)
        switch pitch {
        case ..<45: v = steel ? (106, 5, 0.3, 1.7) : (19, 2, 2, 1.2)
        case ..<50: v = steel ? (45, 11, 0.4, 1.2) : (13, 7, 2.5, 0.9)
        case ..<55: v = steel ? (32, 9, 1.1, 1.3) : (17, 5, 2, 1.2)
        case ..<59: v = steel ? (30, 11, 1.8, 1.2) : (124, 14, 2, 1.7)
        case ..<64: v = steel ? (58, 6, 1.1, 1) : (70, 40, 2, 1.2)
        default:    v = steel ? (21, 7, 0.7, 2.5) : (43, 40, 2.4, 1.5)
        }
        b = v.0 * 1e-6
        floor = v.1 * 1e-5
        bend = v.2 * 1e-2
        air = v.3
    }

    /// Positive exponential loss per sample, evaluated once per strike. The bridge
    /// term approximates a radiation loss. No feedback from an external audio stream.
    func loss(partial n: Float, step: Float, rate: Float) -> Float {
        let angular = 2 * Float.pi * min(0.5, step) * rate
        let flex = b * n * n
        let damping = 0.5 * (air + angular * (floor + flex * bend)) / (1 + flex)
        let bridge = 0.75 + 0.16 * n
        return 1 - expf(-(damping + bridge) / rate)
    }
}
