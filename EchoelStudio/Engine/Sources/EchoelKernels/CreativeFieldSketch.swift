import EchoelCore
import Foundation

/// Product adapter for the pure search. Uses the same standard effect state as the actual AU;
/// the ordinary project command path validates and owns the entire edit. No new target or format.
public enum CreativeFieldSketch {
    @MainActor public static func preview(in store: ProjectStore, bars: Int, seed: UInt64,
                                          feel: CreativePhrase.Feel, fallback: CreativeSketch.KeyChoice,
                                          interferencePulse: Bool, distance: Double, targetSeconds: Double,
                                          targetInterval: Double) throws -> CreativeSketch.Proposal {
        guard let result = CreativeFieldSearch.search(distance: distance, targetSeconds: targetSeconds) else {
            throw CreativeSketch.Failure.field
        }
        let settings = CreativeSketch.FieldSettings(leftSeconds: result.leftSeconds, rightSeconds: result.rightSeconds,
                                                    targetSeconds: result.targetSeconds, targetInterval: targetInterval)
        return try CreativeSketch.preview(in: store, bars: bars, seed: seed, feel: feel, fallback: fallback,
                                          interferencePulse: interferencePulse, field: settings, encodeDelay: delayState)
    }

    /// No feedback, no dry path, no hidden compensation, no randomized levels. Same persisted
    /// native state the normal Studio delay loads. Delays below 1 ms are rejected, not clamped.
    static func delayState(_ seconds: Double) -> Data? {
        guard seconds.isFinite, (0.001...2).contains(seconds) else { return nil }
        return StandardEffectSettings.state(["time": Float(seconds), "feedback": 0, "mix": 1,
                                              "damping": 20_000, "pingPong": 0], for: .delay)
    }
}
