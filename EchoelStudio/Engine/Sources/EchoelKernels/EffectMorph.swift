import EchoelCore
import Foundation

/// The effect page's XY pad: four sounds at the pad's four corners, and the sound at any point
/// between them. The bottom left is the sound the effect played when the pad was set up, and the
/// other three are variations of it (`EffectVariation`). A point blends the four by how near it
/// is to each, so the pad's centre is an even mix and a corner is that corner's sound.
///
/// Only numbers move. A named choice, a switch and every value Vary keeps (a level, a solo, the
/// song's frame) stay as the bottom-left sound has them. So a drag never switches a circuit or a
/// mode under the finger, where a change happens at once rather than over a glide, and never
/// raises a trim.
public enum EffectMorph {
    /// How far the three other corners lie from the sound: half of each value's travel at most.
    public static let cornerAmount: Float = 0.5

    /// The pad's four corners for `sound`, in the order bottom left, bottom right, top left, top
    /// right: the sound itself, then three variations of it from `seed`, `seed + 1` and `seed + 2`.
    /// Builds arrays.
    public static func corners(_ parameters: [EffectParameter], sound: [Float], seed: UInt64) -> [[Float]] {
        let own = EffectVariation.sanitized(parameters, values: sound)
        return [own] + (UInt64(0)..<3).map {
            EffectVariation.vary(parameters, values: own, amount: cornerAmount, seed: seed &+ $0)
        }
    }

    /// The sound at the point `x`, `y` (each 0 … 1, left to right and bottom to top) between the
    /// four `corners`. Each number is the blend of the corners' numbers along its travel, weighted
    /// by how near the point is to each corner: (1 − x)(1 − y) for the bottom left, x(1 − y) for
    /// the bottom right, (1 − x)y for the top left and xy for the top right. A frequency, a time or
    /// a ratio blends along its logarithmic travel. A point outside the pad is read at its edge,
    /// and a coordinate that is not a number as 0. A corner that is missing or of another length
    /// reads as the bottom-left sound. At a corner, and wherever the four agree, a number is exactly
    /// theirs. Builds an array: not for the render thread.
    public static func blend(_ parameters: [EffectParameter], corners: [[Float]], x: Float, y: Float) -> [Float] {
        let x = x.isFinite ? Swift.min(Swift.max(x, 0), 1) : 0
        let y = y.isFinite ? Swift.min(Swift.max(y, 0), 1) : 0
        let base = EffectVariation.sanitized(parameters, values: corners.first ?? [])
        let sounds = (0..<4).map { corner in
            corner < corners.count && corners[corner].count == parameters.count
                ? EffectVariation.sanitized(parameters, values: corners[corner]) : base
        }
        let weights = [(1 - x) * (1 - y), x * (1 - y), (1 - x) * y, x * y]
        return parameters.indices.map { index in
            let parameter = parameters[index]
            guard EffectVariation.role(of: parameter) == .sound else { return base[index] }
            switch parameter.unit {
            case .boolean, .choice:
                return base[index]
            case .seconds, .hertz, .decibels, .ratio, .amount:
                // Exactly the corner's number at a corner, and where the corners agree: a value
                // taken through the travel and back would differ in its last bits and be set again.
                if let corner = weights.firstIndex(of: 1) { return sounds[corner][index] }
                if sounds.allSatisfy({ $0[index] == base[index] }) { return base[index] }
                var position: Float = 0
                for corner in 0..<4 {
                    position += weights[corner] * EffectVariation.curve(of: sounds[corner][index], parameter)
                }
                return EffectVariation.value(atCurve: Swift.min(Swift.max(position, 0), 1), parameter)
            }
        }
    }
}
