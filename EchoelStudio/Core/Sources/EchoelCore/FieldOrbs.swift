import Foundation

/// Three planes of falling glass. The only clock is the Field's drift. The lattice
/// repeats after a whole number of rows, including the identity of every droplet.
public struct FieldOrbs: Sendable, Equatable {
    public private(set) var bass = 0.0
    public private(set) var wind = 0.0
    public private(set) var breath = 0.5

    private var low = 0.0
    private var steering = 0.0
    private var expansion = 0.5

    public init() {}

    /// Power in the low partials the master tap actually reported. No inferred fundamental.
    static func lowBand(_ input: FieldColourClouds.Input) -> Double {
        var power = 0.0
        for index in 0..<input.count {
            let hz = input.frequencies[index], peak = input.amplitudes[index]
            guard hz.isFinite, (20...150).contains(hz), peak.isFinite, peak > 0 else { continue }
            let amplitude = min(1, peak)
            power += amplitude * amplitude
        }
        guard power > 0.000001 else { return 0 }
        return min(1, (10 * log10(power) + 60) / 54)
    }

    mutating func step(_ input: FieldColourClouds.Input, wind target: Double, breath air: Double,
                       after seconds: Double, still: Bool) {
        guard !still, seconds.isFinite, seconds > 0 else { return }
        let dt = min(0.1, seconds)
        let desiredWind = target.isFinite ? min(1, max(-1, target)) : 0
        let desiredBreath = air.isFinite ? min(1, max(0, air)) : 0.5
        low = FieldMotion.approach(low, Self.lowBand(input), by: 0.8 * dt)
        steering = FieldMotion.approach(steering, desiredWind, by: 0.85 * dt)
        expansion = FieldMotion.approach(expansion, desiredBreath, by: 0.5 * dt)
        // Damp rapid reversals too. A speed limit alone can leave a moving rim
        // oscillating across the same pixel while the song is stopped.
        bass = FieldMotion.ease(bass, low, tau: 0.36, seconds: dt)
        wind = FieldMotion.ease(wind, steering, tau: 0.36, seconds: dt)
        breath = FieldMotion.ease(breath, expansion, tau: 0.36, seconds: dt)
    }

    private static func wrap(_ x: Double, _ period: Double) -> Double {
        x - period * floor(x / period)
    }

    /// CPU mirror of the Metal fragment, including the Rec. 709 luminance of the tints.
    /// One candidate per plane and point. Its outermost edge always fits inside its cell.
    func light(u: Double, v: Double, aspect: Double, field: FieldMotion.Shown, turns: Double) -> Double {
        guard aspect.isFinite, aspect > 0, u.isFinite, v.isFinite, turns.isFinite else { return 0 }
        let side = min(aspect, 1)
        let x = (u - 0.5) * aspect / side, y = (v - 0.5) / side
        let time = Self.wrap(turns, FieldLookMotion.driftPeriod) / FieldLookMotion.driftPeriod
        let push = 0.31 * wind + 0.17 * (breath - 0.5)
        var energy = 0.0
        for layer in 0..<3 {
            let z = Double(layer)
            let rows = layer == 0 ? 13.0 : (layer == 1 ? 17.0 : 23.0)
            let scale = layer == 0 ? 10.0 : (layer == 1 ? 5.6 : 3.2)
            let gx = x * scale - push - 0.11 * sin(2 * .pi * time * (z + 1) + z) + 0.41 * z
            let gy = y * scale + time * rows + 0.37 * z
            let key = Self.wrap(floor(gx), 31) * 29 + Self.wrap(floor(gy), rows) * 53 + z * 89 + 7
            let seed = Self.wrap(key * (key + 17) + 19, 251) / 251
            let radius = (0.075 + 0.093 * seed) * (1 + 0.22 * bass)
            let dx = (Self.wrap(gx, 1) - 0.29 - 0.42 * Self.wrap(seed * 13, 1)) / radius
            let dy = (Self.wrap(gy, 1) - 0.29 - 0.42 * Self.wrap(seed * 37, 1)) / radius
            let r = sqrt(dx * dx + dy * dy)
            if r >= 1.36 { continue }
            let softness = layer == 0 ? 0.24 : (layer == 1 ? 0.12 : 0.18)
            let body = 1 - Self.ramp(1 - softness, 1 + softness, r)
            let rim = Self.ramp(0.54, 0.96, r) * body
            let spot = hypot(dx + 0.32, dy - 0.42)
            let glint = 1 - Self.ramp(0.04, 0.34 + softness, spot)
            let glow = 1 - Self.ramp(0.58, 1.36, r)
            let glass = 0.44 * body + 0.13 * rim + 0.12 * glow
            let weight = layer == 0 ? 0.047 : (layer == 1 ? 0.11 : 0.78)
            let pearl = 0.2126 * 0.48 + 0.7152 * 0.87 + 0.0722
            energy += weight * (glass * pearl + 0.20 * glint)
        }
        let pulse = field.hasPulse ? 0.02 * (1 - cos(2 * .pi * field.pulsePhase)) : 0
        let gain = 0.79 + 0.17 * min(1, max(0, field.levelLight)) + pulse
        return 0.2126 * 0.004 + 0.7152 * 0.011 + 0.0722 * 0.020 + energy * gain
    }

    private static func ramp(_ lo: Double, _ hi: Double, _ value: Double) -> Double {
        let t = min(1, max(0, (value - lo) / (hi - lo)))
        return t * t * (3 - 2 * t)
    }
}
