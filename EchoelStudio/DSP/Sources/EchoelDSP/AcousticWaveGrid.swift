import Foundation

/// Offline/visual reference for the 2-D scalar wave equation in a stationary uniform
/// medium. Pressure-release (zero-pressure) edges, NOT rigid walls or PML.
/// Do not use this as a broadband room renderer or moving-medium simulation.
/// The 5-point explicit stencil is stable for Courant <= 1/sqrt(2).
public struct AcousticWaveGrid {
    public let width: Int
    public let height: Int
    public let spacing: Double
    public let sampleRate: Double
    public let courant: Double
    private var previous: [Double]
    private var current: [Double]
    private var next: [Double]

    public init?(width: Int, height: Int, spacing: Double, sampleRate: Double, speed: Double = 343) {
        guard (3...256).contains(width), (3...256).contains(height),
              spacing.isFinite, (0.001...10).contains(spacing),
              sampleRate.isFinite, (100...384_000).contains(sampleRate),
              speed.isFinite, (100...2_000).contains(speed) else { return nil }
        let c = speed / (sampleRate * spacing)
        guard c > 0, c <= 0.7 else { return nil }
        self.width = width; self.height = height; self.spacing = spacing
        self.sampleRate = sampleRate; courant = c
        previous = .init(repeating: 0, count: width * height)
        current = previous; next = previous
    }
    public func value(x: Int, y: Int) -> Double? {
        guard (0..<width).contains(x), (0..<height).contains(y) else { return nil }
        return current[y * width + x]
    }
    /// An initial pressure displacement with approximately zero initial velocity
    /// under the discrete recurrence. Can also be used as an artistic excitation.
    @discardableResult public mutating func setDisplacement(x: Int, y: Int, value: Double) -> Bool {
        guard (1..<(width - 1)).contains(x), (1..<(height - 1)).contains(y),
              value.isFinite, (-1...1).contains(value) else { return false }
        let i = y * width + x
        current[i] = value; previous[i] = value
        return true
    }
    public mutating func step() {
        let k = courant * courant
        for y in 1..<(height - 1) {
            for x in 1..<(width - 1) {
                let i = y * width + x
                let laplacian = current[i - 1] + current[i + 1] + current[i - width] + current[i + width] - 4 * current[i]
                next[i] = 2 * current[i] - previous[i] + k * laplacian
            }
        }
        swap(&previous, &current)
        swap(&current, &next)
    }
    public var maximumAbsolutePressure: Double { current.reduce(0) { max($0, abs($1)) } }
}
