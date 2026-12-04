import EchoelCore
import EchoelDSP

/// A starting sound one of Echoel's effects offers as a factory preset, in the preset menu of its
/// page in the app and of a host (AUM, GarageBand): its name and a value for every address of the
/// effect's kernel, so choosing it sounds the same in both.
public struct EffectKernelPreset: Sendable, Equatable {
    public let name: String
    /// By address: `values[i]` is the value of the kernel's `parameters[i]`.
    public let values: [Float]

    public init(name: String, values: [Float]) {
        self.name = name
        self.values = values
    }

    /// The effect's starting sounds, in their order; none for an effect that offers none yet.
    /// Squish offers the desktop plug-in's twelve programs (`Squish.presets`). Every address has a
    /// value, and one a program leaves alone holds the effect's default: choosing a preset replaces
    /// the whole sound, as the desktop plug-in's programs do. A host stores a preset's place in its
    /// session, so a list only ever grows at the end. Builds arrays.
    public static func factory(for effect: StandardEffect) -> [EffectKernelPreset] {
        switch effect {
        case .squish:
            let rows = EffectKernel.parameters(for: .squish)
            return Squish.presets.map { preset in
                let named = values(of: preset.settings)
                return EffectKernelPreset(name: preset.name, values: rows.map { named[$0.identifier] ?? $0.defaultValue })
            }
        default:
            return []
        }
    }

    /// Squish's settings by the identifiers of its kernel's parameters: the inverse of the kernel's
    /// `case .squish` in `applySettings`.
    static func values(of s: Squish.Settings) -> [String: Float] {
        ["threshold": Float(s.threshold), "ratio": Float(s.ratio), "attack": Float(s.attack), "release": Float(s.release),
         "detectorHighpass": Float(s.detectorHighpass), "compMix": Float(s.compMix), "strike": Float(s.strike),
         "body": Float(s.body), "focus": Float(s.focus), "gate": Float(s.gate), "fundamental": Float(s.fundamental),
         "ring": Float(s.ring), "foundation": Float(s.foundation), "drive": Float(s.drive), "wash": Float(s.wash),
         "decay": Float(s.decay), "damping": Float(s.damping), "hitDuck": Float(s.hitDuck),
         "washLowCut": Float(s.washLowCut), "echoGrid": Float(s.echoGrid), "echoFeedback": Float(s.echoFeedback),
         "mix": Float(s.mix), "output": Float(s.output)]
    }
}
