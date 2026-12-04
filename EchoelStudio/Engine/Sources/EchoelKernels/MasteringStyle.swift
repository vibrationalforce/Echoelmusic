import EchoelCore
import Foundation

/// Starting settings for the mastering insert. Songs store ordinary parameter values.
/// Preparing a style is a control-side operation.
public enum MasteringStyle: String, CaseIterable, Sendable {
    case warm = "Warm"
    case clear = "Clear"

    /// Values in the units published by the insert.
    var adjustments: [String: Float] {
        switch self {
        case .warm:
            ["tapeMix": 0.15, "tapeDrive": 4, "punch": 1.5, "punchFrequency": 120,
             "tilt": -1.5, "ceiling": -1]
        case .clear:
            ["mud": -1.25, "mudFrequency": 250, "presence": 0.75, "air": 2,
             "airFrequency": 8_000, "tilt": 0.75, "ceiling": -1]
        }
    }

    /// A complete insert state. Applying it over another setting also resets controls the
    /// chosen style leaves at their defaults, including solos and the alternate output.
    public var state: Data? {
        let changes = adjustments
        let rows = EffectKernel.parameters(for: .deepmaster)
        let values = Dictionary(uniqueKeysWithValues: rows.map { row in
            (row.identifier, changes[row.identifier] ?? row.defaultValue)
        })
        return StandardEffectSettings.state(values, for: .deepmaster)
    }
}
