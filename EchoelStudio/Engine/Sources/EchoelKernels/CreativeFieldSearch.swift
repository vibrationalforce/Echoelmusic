import EchoelCore
import EchoelDSP
import Foundation

/// An inverse problem on two virtual receiver paths. Uses the existing uniform-flow solver,
/// then recursively narrows a bounded neighborhood. Not an HRTF or a gravity model.
public enum CreativeFieldSearch {
    public struct Result: Equatable, Sendable {
        public let mach: Double
        public let leftSeconds: Double
        public let rightSeconds: Double
        public let targetSeconds: Double
        public let errors: [Double]
        public let evaluations: Int
        public var differenceSeconds: Double { leftSeconds - rightSeconds }
    }
    public static let maximumDistance = 60.0
    public static let minimumDistance = 1.0
    public static let maximumMach = 0.6
    public static let maximumSpread = 0.25
    public static let refinementRounds = 4

    /// Optional local, consented control contribution. The caller must enforce source-specific
    /// age and confidence/provenance; the default is no contribution. No raw reading is retained.
    public static func search(distance: Double, targetSeconds: Double, contribution: Double = 0) -> Result? {
        guard distance.isFinite, (minimumDistance...maximumDistance).contains(distance),
              targetSeconds.isFinite, abs(targetSeconds) <= maximumSpread,
              contribution.isFinite, (-1...1).contains(contribution) else { return nil }
        // A creative depth can shift the requested spread by up to 25 ms. Disclose the effective target.
        let target = min(maximumSpread, max(-maximumSpread, targetSeconds + 0.025 * contribution))
        let left = SIMD3<Double>(-distance, 0, 0), right = SIMD3<Double>(distance, 0, 0)
        let coarse = AcousticFieldProposal.candidates(source: .zero, left: left, right: right, axis: SIMD3(1,0,0),
                                                      targetDifferenceSeconds: target, maximumMach: maximumMach)
        // Product delay insert supports 1 ms...2 s. Never silently clamp a predicted arrival.
        guard let first = coarse.first(where: { $0.left.seconds >= 0.001 && $0.right.seconds >= 0.001 }) else { return nil }
        var mach = first.mach, l = first.left.seconds, r = first.right.seconds
        var error = abs(l-r-target), errors = [error], evaluations = 65
        var radius = maximumMach / 32
        for _ in 0..<refinementRounds {
            let center = mach
            for offset in [-1.0, -0.5, 0.5, 1.0] {
                let next = min(maximumMach, max(-maximumMach, center + radius * offset))
                let flow = SIMD3<Double>(next * 343, 0, 0)
                evaluations += 1
                guard let a = AcousticPropagation.arrival(source: .zero, receiver: left, flow: flow),
                      let b = AcousticPropagation.arrival(source: .zero, receiver: right, flow: flow),
                      (0.001...2).contains(a.seconds), (0.001...2).contains(b.seconds) else { continue }
                let cost = abs(a.seconds-b.seconds-target)
                if cost < error { error = cost; mach = next; l = a.seconds; r = b.seconds }
            }
            errors.append(error)
            radius /= 2
        }
        return Result(mach: mach, leftSeconds: l, rightSeconds: r, targetSeconds: target,
                      errors: errors, evaluations: evaluations)
    }
}
