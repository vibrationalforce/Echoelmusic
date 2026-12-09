import Foundation

/// Reference ray in a uniform stationary subsonic moving medium. Not a general
/// solution for a spatially varying flow, moving source, or gravitational field.
/// Cartesian x = right, y = forward, z = up; metres and seconds throughout.
public enum AcousticPropagation {
    public struct Arrival: Equatable, Sendable {
        public let seconds: Double
        /// Direction FROM which sound arrives, not the group velocity direction.
        public let bearing: SIMD3<Double>
    }
    public static let maximumMach = 0.8
    public static let maximumDistance = 100.0
    private static func dot(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double {
        a.x * b.x + a.y * b.y + a.z * b.z
    }
    private static func finite(_ v: SIMD3<Double>) -> Bool {
        v.x.isFinite && v.y.isFinite && v.z.isFinite
    }
    public static func arrival(source: SIMD3<Double>, receiver: SIMD3<Double>,
                               flow: SIMD3<Double> = .zero, speed: Double = 343) -> Arrival? {
        guard finite(source), finite(receiver), finite(flow), speed.isFinite,
              (100...2_000).contains(speed) else { return nil }
        let r = receiver - source
        let distance2 = dot(r, r), flow2 = dot(flow, flow)
        guard distance2.isFinite, distance2 <= maximumDistance * maximumDistance,
              flow2.isFinite, flow2 <= pow(maximumMach * speed, 2) else { return nil }
        guard distance2 > 0 else { return Arrival(seconds: 0, bearing: .zero) }
        let projection = dot(r, flow)
        let discriminant = sqrt(projection * projection + (speed * speed - flow2) * distance2)
        // Solve |r - flow*t| = speed*t; rationalized positive root.
        let t = distance2 / (discriminant + projection)
        let direction = (flow * t - r) / (speed * t)
        guard t.isFinite, t > 0, finite(direction) else { return nil }
        return Arrival(seconds: t, bearing: direction)
    }
}
