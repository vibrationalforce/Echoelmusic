import Foundation

/// Audio-in-the-loop, bounded material matching. This estimates descriptor similarity, not
/// musical quality or a physical material identity. Each candidate is actually rendered, then
/// measured. No stored sample, model training, network, or render-thread use.
public enum CreativeMaterialSearch {
    public struct Result: Equatable, Sendable {
        public let mix: Double
        public let decay: Double
        public let errors: [Double]
        public let evaluations: Int
    }
    public static let maximumEvaluations = 18
    public static func match(excitation: [Float], sampleRate: Double, frequencies: [Double],
                             reference: SoundFingerprint, initialMix: Double = 0.25, initialDecay: Double = 0.2,
                             cancelled: () -> Bool = { false }) -> Result? {
        guard sampleRate.isFinite, (8_000...96_000).contains(sampleRate),
              !excitation.isEmpty, excitation.count <= Int(sampleRate * 0.5),
              (0...1).contains(initialMix), (0.02...0.75).contains(initialDecay),
              HarmonicResonator.prepare(frequencies: frequencies, sampleRate: sampleRate, decay: initialDecay) != nil,
              !cancelled() else { return nil }
        func cost(_ mix: Double, _ decay: Double) -> Double? {
            guard let output = CreativeFieldPrint.render(excitation: excitation, sampleRate: sampleRate,
                leftSeconds: 0, rightSeconds: 0, materialFrequencies: frequencies, decay: decay,
                mix: mix, cancelled: cancelled), let fingerprint = output.fingerprint else { return nil }
            return fingerprint.distance(to: reference)
        }
        var mix = initialMix, decay = initialDecay
        guard var error = cost(mix, decay) else { return nil }
        var errors = [error], evaluations = 1
        // Coarse coverage prevents the local search from confusing a quieter wet/dry mix with
        // a genuinely closer spectrum. These are candidate settings, not inferred materials.
        for candidateMix in [0.25, 0.5, 0.75] {
            for candidateDecay in [0.1, 0.2, 0.4] {
                evaluations += 1
                guard let next = cost(candidateMix, candidateDecay) else { return nil }
                if next < error { error = next; mix = candidateMix; decay = candidateDecay }
            }
        }
        errors.append(error)
        for round in 0..<2 {
            let m = mix, d = decay, step = 0.25 / pow(2, Double(round))
            for (dm, dd) in [(-step, 0), (step, 0), (0, -step), (0, step)] {
                let a = min(1, max(0, m + dm)), b = min(0.75, max(0.02, d + dd))
                evaluations += 1
                guard let next = cost(a, b) else { return nil }
                if next < error { error = next; mix = a; decay = b }
            }
            errors.append(error)
        }
        return cancelled() ? nil : Result(mix: mix, decay: decay, errors: errors, evaluations: evaluations)
    }
}
