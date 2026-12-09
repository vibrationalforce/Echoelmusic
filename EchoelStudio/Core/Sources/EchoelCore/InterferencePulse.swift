import Foundation

/// Four MIDI accents from a simulated two-qubit circuit. The Idea editor evaluates it once
/// per proposed bar. Playback and export use the resulting ordinary note velocities.
enum InterferencePulse {
    /// From |00⟩ apply Ry(first) on q0, Ry(second) on q1, CNOT(q0 → q1), Rz(phase)
    /// on q0, then H on q0. Basis order is |q1 q0⟩: 00, 01, 10, 11.
    static func probabilities(first: Double, second: Double, phase: Double) -> SIMD4<Double> {
        let c0 = cos(first / 2), s0 = sin(first / 2)
        let c1 = cos(second / 2), s1 = sin(second / 2)
        let phaseCosine = cos(phase)
        // H combines the two paths leading to each outcome. Their squared amplitudes are
        // |a ± exp(i·phase)b|² / 2. CNOT exchanges the second qubit's paths when q0 is 1.
        func pair(_ a: Double, _ b: Double) -> (Double, Double) {
            let mean = (a * a + b * b) / 2
            let cross = a * b * phaseCosine
            return (mean + cross, mean - cross)
        }
        let low = pair(c0 * c1, s0 * s1)
        let high = pair(c0 * s1, s0 * c1)
        return SIMD4(low.0, low.1, high.0, high.1)
    }

    static func velocities(seed: UInt64, bar: Int) -> [Int] {
        // The seed starts a 64-position phrase. Seven positions per bar move the accents
        // through it without repeating within the longest (16-bar) Idea.
        let position = (Int(seed % 64) + 7 * bar) % 64
        let angle = Double(position) * (.pi / 16)
        let weights = probabilities(first: 1.25 + 0.92 * sin(angle),
                                    second: 0.78 + 0.51 * cos(angle / 2), phase: angle)
        // Use amplitude for touch strength. A cancelled path is a ghost note and the
        // strongest possible accent stays below MIDI maximum (velocities 48...108).
        return (0..<4).map { Int((48 + 60 * sqrt(max(0, weights[$0]))).rounded()) }
    }
}
