import Foundation

/// Two sightings use one continuous neutral frame. The musician measures the horizontal
/// baseline to the right of the listener, keeping the phone at the same height for both.
public struct RoomBearing: Sendable {
    public let reference: UUID
    let vector: SIMD3<Double>

    public struct Target: Equatable, Sendable {
        public let position: SpatialPosition
        public let rangeMetres: Double
    }

    public enum Failure: Error, LocalizedError {
        case newReference, invalidScale, poorAngle, behindPhone, missedTarget, outsideRadius

        public var errorDescription: String? {
            switch self {
            case .newReference: "The neutral reference changed. Capture both sightings again."
            case .invalidScale: "Enter a positive baseline and speaker radius."
            case .poorAngle: "The sightlines have too little separation. Use a wider baseline or another target."
            case .behindPhone: "The sightlines meet behind a phone. Check the second mark is to the right."
            case .missedTarget: "The sightlines missed. Aim at the same spot from both marks at the same height."
            case .outsideRadius: "The target lies outside the speaker radius. Check the measurements or increase the radius."
            }
        }
    }

    public func target(sightedFromRight other: RoomBearing, baselineMetres: Double, radiusMetres: Double) throws -> Target {
        guard reference == other.reference else { throw Failure.newReference }
        guard baselineMetres.isFinite, baselineMetres > 0, radiusMetres.isFinite, radiusMetres > 0 else {
            throw Failure.invalidScale
        }
        func dot(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double { a.x * b.x + a.y * b.y + a.z * b.z }

        // Closest points on the two sightlines, with origins (0,0,0) and (baseline,0,0).
        let baseline = SIMD3(baselineMetres, 0, 0)
        let cosine = dot(vector, other.vector)
        let determinant = 1 - cosine * cosine
        let minimumSine = sin(5 * Double.pi / 180)
        guard determinant >= minimumSine * minimumSine else { throw Failure.poorAngle }
        let a = dot(vector, baseline), b = dot(other.vector, baseline)
        let firstRange = (a - cosine * b) / determinant
        let secondRange = (cosine * a - b) / determinant
        guard firstRange > 0, secondRange > 0 else { throw Failure.behindPhone }
        let first = firstRange * vector
        let second = baseline + secondRange * other.vector
        let miss = first - second
        let tolerance = min(0.1, max(0.02, baselineMetres * 0.1))
        guard dot(miss, miss) <= tolerance * tolerance else { throw Failure.missedTarget }
        let point = (first + second) / 2
        let range = hypot(hypot(point.x, point.y), point.z)
        guard range.isFinite, range > 0, range <= radiusMetres * (1 + 1e-10) else { throw Failure.outsideRadius }
        let horizontal = hypot(point.x, point.y)
        let position = SpatialPosition(azimuth: horizontal > 1e-8 * range ? -atan2(point.x, point.y) * 180 / .pi : 0,
                                       elevation: atan2(point.z, horizontal) * 180 / .pi,
                                       distance: min(1, range / radiusMetres))
        return Target(position: position, rangeMetres: range)
    }
}
