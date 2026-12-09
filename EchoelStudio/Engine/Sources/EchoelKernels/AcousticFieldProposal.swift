import EchoelDSP
import Foundation

/// A deterministic, bounded acoustic search for a future Idea/EchoelAI tool. No model,
/// project mutation, sensor access, or I/O. Runs outside the callback. Candidates solve
/// the exact homogeneous static-medium model, not the general moving-medium wave equation.
public enum AcousticFieldProposal {
    public struct Candidate: Equatable, Sendable {
        public let mach: Double
        public let flow: SIMD3<Double>
        public let left: AcousticPropagation.Arrival
        public let right: AcousticPropagation.Arrival
        public let errorSeconds: Double
        public var differenceSeconds: Double { left.seconds - right.seconds }
    }

    /// Fixed 65-point grid, including zero and both extrema. Return at most eight feasible
    /// proposals; signed target is left minus right arrival. Do not silently clamp targets.
    /// A large nonzero error means the requested spread is not attained by this search.
    public static func candidates(source: SIMD3<Double>, left: SIMD3<Double>, right: SIMD3<Double>,
                                  axis: SIMD3<Double>, speed: Double = 343,
                                  targetDifferenceSeconds: Double, maximumMach: Double = 0.8,
                                  maximumDelaySeconds: Double = 2) -> [Candidate] {
        guard speed.isFinite, (100...2_000).contains(speed), maximumMach.isFinite,
              (0...AcousticPropagation.maximumMach).contains(maximumMach),
              maximumDelaySeconds.isFinite, (0.001...2).contains(maximumDelaySeconds),
              targetDifferenceSeconds.isFinite, abs(targetDifferenceSeconds) <= maximumDelaySeconds else { return [] }
        let length2 = axis.x*axis.x + axis.y*axis.y + axis.z*axis.z
        guard length2.isFinite, length2 > 0 else { return [] }
        let direction = axis / sqrt(length2)
        // A zero limit produces only one distinct configuration.
        let indices = maximumMach == 0 ? [0] : Array(-32...32)
        let plans = indices.compactMap { i -> Candidate? in
            let mach = maximumMach * Double(i)/32
            let flow = direction * (speed * mach)
            guard let a = AcousticPropagation.arrival(source: source, receiver: left, flow: flow, speed: speed),
                  let b = AcousticPropagation.arrival(source: source, receiver: right, flow: flow, speed: speed),
                  a.seconds <= maximumDelaySeconds, b.seconds <= maximumDelaySeconds else { return nil }
            return Candidate(mach: mach, flow: flow, left: a, right: b,
                             errorSeconds: abs(a.seconds - b.seconds - targetDifferenceSeconds))
        }
        return Array(plans.sorted { a,b in
            if a.errorSeconds != b.errorSeconds { return a.errorSeconds < b.errorSeconds }
            if abs(a.mach) != abs(b.mach) { return abs(a.mach) < abs(b.mach) }
            return a.mach < b.mach
        }.prefix(8))
    }
}
