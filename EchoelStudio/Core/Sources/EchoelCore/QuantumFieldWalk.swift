import Foundation

/// Classical simulation of a coined quantum walk on an odd periodic ring.
/// This is not quantum hardware, a gravity model or proof of quantum advantage.
/// Intended for bounded musical proposals at control rate, never in the render callback.
public struct QuantumFieldWalk: Equatable, Sendable {
    private struct Amplitude: Equatable, Sendable {
        var real: Double = 0
        var imaginary: Double = 0
        var norm: Double { real * real + imaginary * imaginary }
        static func + (a: Self, b: Self) -> Self { .init(real: a.real + b.real, imaginary: a.imaginary + b.imaginary) }
        static func * (a: Self, b: Self) -> Self {
            .init(real: a.real * b.real - a.imaginary * b.imaginary,
                  imaginary: a.real * b.imaginary + a.imaginary * b.real)
        }
    }
    public let sites: Int
    private var left: [Amplitude]
    private var right: [Amplitude]
    private var nextLeft: [Amplitude]
    private var nextRight: [Amplitude]
    public init?(sites: Int = 33) {
        guard (3...129).contains(sites), sites % 2 == 1 else { return nil }
        self.sites = sites
        left = .init(repeating: .init(), count: sites); right = left
        nextLeft = left; nextRight = left
        left[sites / 2] = .init(real: sqrt(0.5))
        right[sites / 2] = .init(imaginary: sqrt(0.5))
    }
    /// U = [[cos(theta), exp(i*phase)*sin(theta)],
    ///      [-exp(-i*phase)*sin(theta), cos(theta)]] then conditional shift.
    @discardableResult public mutating func step(angle: Double, phase: Double) -> Bool {
        guard angle.isFinite, phase.isFinite, (0...Double.pi / 2).contains(angle),
              (-Double.pi...Double.pi).contains(phase) else { return false }
        let c = Amplitude(real: cos(angle)), s = sin(angle)
        let b = Amplitude(real: s * cos(phase), imaginary: s * sin(phase))
        let d = Amplitude(real: -b.real, imaginary: b.imaginary)
        for i in 0..<sites {
            nextLeft[(i + sites - 1) % sites] = c * left[i] + b * right[i]
            nextRight[(i + 1) % sites] = d * left[i] + c * right[i]
        }
        swap(&left, &nextLeft); swap(&right, &nextRight)
        return true
    }
    public var probabilities: [Double] { zip(left, right).map { $0.norm + $1.norm } }
    /// A seeded read-only draw, not physical measurement/state collapse. The caller maps
    /// it onto scale degrees, accents, or positions and commits only explicit proposals.
    public func draw(seed: UInt64) -> Int {
        var z = seed &+ 0x9E37_79B9_7F4A_7C15
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z ^= z >> 31
        let p = probabilities
        let sum = p.reduce(0, +)
        guard sum.isFinite, sum > 0 else { return sites / 2 }
        let target = Double(z >> 11) / 9_007_199_254_740_992 * sum
        var cumulative = 0.0
        var lastPositive = sites / 2
        for i in p.indices where p[i] > 0 {
            cumulative += p[i]; lastPositive = i
            if target < cumulative { return i }
        }
        return lastPositive
    }
}
